import { execFileSync } from 'node:child_process'
import { appendFileSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import {
  activityWindow,
  automation,
  batch,
  batchSize,
  decide,
  digest,
  external,
  priorityThreshold,
  prompt,
  reviewThreshold,
  risk,
  verdicts,
  week,
} from './screen.mjs'

const env = process.env
const replay = env.REPLAY === 'true'
const model = 'gemini-helium'
const repo = `repos/${env.GITHUB_REPOSITORY}`
const file = (name) => `${env.RUNNER_TEMP}/${name}.json`
const read = (name) => JSON.parse(readFileSync(file(name), 'utf8'))
const save = (name, data) => writeFileSync(file(name), JSON.stringify(data))
const gh = (...args) =>
  execFileSync('gh', args, { encoding: 'utf8', maxBuffer: 32 * 1024 * 1024 })
const api = (path) => JSON.parse(gh('api', `${repo}/${path}`))
const summary = (text) => appendFileSync(env.GITHUB_STEP_SUMMARY, `${text}\n`)

function previousState(now, page = 1) {
  const runs = api(
    `actions/workflows/issue-moderation.yml/runs?branch=${encodeURIComponent(env.GITHUB_REF_NAME)}&status=success&per_page=20&page=${page}`,
  )
  const last = runs.workflow_runs.find(
    (run) =>
      ['schedule', 'workflow_dispatch'].includes(run.event) &&
      run.display_title !== 'Issue moderation (Replay)' &&
      run.head_repository?.full_name === env.GITHUB_REPOSITORY,
  )
  if (!last && runs.workflow_runs.length === 20)
    return previousState(now, page + 1)
  if (!last) return { start: now, seen: {}, baseline: true }
  gh(
    'run',
    'download',
    String(last.id),
    '--repo',
    env.GITHUB_REPOSITORY,
    '--name',
    'moderation-state',
    '--dir',
    env.RUNNER_TEMP,
  )
  const state = read('state')
  if (!Number.isSafeInteger(state.start) || !state.seen)
    throw new Error('Invalid moderation state')
  return state
}

function load(ids) {
  const result = []
  for (let index = 0; index < ids.length; index += 40) {
    const query = `query { nodes(ids:${JSON.stringify(ids.slice(index, index + 40))}) {
      __typename id
      ... on Issue { url number title body author {login __typename} authorAssociation createdAt lastEditedAt closed }
      ... on IssueComment { url body author {login __typename} authorAssociation createdAt lastEditedAt isMinimized issue { number closed } }
    } }`
    const { data } = JSON.parse(gh('api', 'graphql', '-f', `query=${query}`))
    for (const node of data.nodes) {
      if (
        !node?.author?.login ||
        node.author.__typename === 'Bot' ||
        /\[bot\]$/i.test(node.author.login) ||
        !node.body ||
        !['Issue', 'IssueComment'].includes(node.__typename)
      )
        continue
      const comment = node.__typename === 'IssueComment'
      result.push({
        id: node.id,
        url: node.url,
        comment,
        issue: (node.issue ?? node).number,
        closed: (node.issue ?? node).closed,
        login: node.author.login,
        association: node.authorAssociation,
        hidden: !!node.isMinimized,
        body: comment ? node.body : `${node.title}\n${node.body}`,
        created: Date.parse(node.createdAt),
        edited: !!node.lastEditedAt,
        time: Date.parse(node.lastEditedAt ?? node.createdAt),
      })
    }
  }
  return result
}

function access(login) {
  return api(`collaborators/${encodeURIComponent(login)}/permission`).permission
}

function collectEvidence(queue) {
  const authors = new Map()
  for (const item of queue) {
    if (!item.reasons.includes('automation')) continue
    if (!authors.has(item.login)) authors.set(item.login, [])
    authors.get(item.login).push(item)
  }
  let incomplete = 0
  for (const [login, items] of authors) {
    const times = items.map((item) => item.created)
    const from = new Date(Math.min(...times) - activityWindow).toISOString()
    const to = new Date(Math.max(...times)).toISOString()
    const query = `is:issue is:public author:${login} created:${from}..${to}`
    let history = []
    try {
      const result = JSON.parse(
        gh(
          'api',
          `search/issues?q=${encodeURIComponent(query)}&per_page=100&sort=created&order=desc`,
        ),
      )
      if (!Array.isArray(result.items))
        throw new Error('Missing search results')
      history = result.items
      if (result.incomplete_results || result.total_count > history.length)
        incomplete++
    } catch {
      incomplete++
    }
    for (const item of items)
      item.scores = automation(
        item,
        history,
        `${env.GITHUB_API_URL || 'https://api.github.com'}/${repo}`,
      )
  }
  if (authors.size) {
    const message = `Public activity searches: ${authors.size}; incomplete or unavailable: ${incomplete}.`
    summary(message)
    if (replay) console.log(message)
  }
}

function prepare() {
  const now = Date.now()
  const previous = replay ? { start: now - week, seen: {} } : previousState(now)
  const since = new Date(previous.start - week).toISOString()
  const list = (path, fields) =>
    JSON.parse(
      gh(
        'api',
        '--paginate',
        '--slurp',
        `${repo}/issues${path}since=${since}&per_page=100`,
      ),
    )
      .flat()
      .map(fields)
  const issues = new Map(
    list('?state=all&', (x) => [x.url, x.pull_request ? null : x.node_id]),
  )
  const comments = list('/comments?', (x) =>
    issues.get(x.issue_url) ? x.node_id : null,
  )
  const items = load([
    ...new Set([...issues.values(), ...comments].filter(Boolean)),
  ])
  const permissions = new Map()
  for (const item of items) {
    if (item.time < previous.start || previous.seen[item.id] === digest(item))
      continue
    if (!external({ ...item, access: 'read' })) continue
    if (!permissions.has(item.login))
      permissions.set(item.login, access(item.login))
    item.access = permissions.get(item.login)
    if (!item.access) throw new Error('Unknown collaborator access')
  }
  const { queue, state, screened } = batch(
    items,
    previous,
    replay ? Infinity : batchSize,
  )
  const deferred = items.filter((x) => !state.seen[x.id])
  state.start = Math.max(
    previous.start,
    Math.min(now, ...deferred.map((x) => x.time)) - 300000,
  )
  if (!replay) save('state', state)
  collectEvidence(queue)
  save('queue', queue)
  const candidates = queue.length + deferred.length
  summary(
    replay
      ? '### Replay (last 7 days, checkpoint unchanged)'
      : `### ${previous.baseline ? 'Initial baseline' : 'Incremental scan'}`,
  )
  summary(`Indexed: ${items.length}.`)
  summary(
    screened
      ? `Candidates: ${candidates}/${screened} screened (${((100 * candidates) / screened).toFixed(1)}%); queued: ${queue.length}; deferred: ${deferred.length}.`
      : 'Screened: 0; queued: 0; deferred: 0.',
  )
  if (!queue.length)
    summary(`Copilot: ${model} skipped. AI credits: 0. No actions taken.`)
  appendFileSync(env.GITHUB_OUTPUT, `count=${queue.length}\n`)
  if (replay)
    console.log(`Replay: ${screened} screened, ${queue.length} queued.`)
}

function credits() {
  try {
    const value = read('usage').totalNanoAiu
    if (Number.isSafeInteger(value) && value >= 0) return value / 1e9
  } catch {
    return 'unavailable'
  }
  return 'unavailable'
}

function classifyBatch(input) {
  return execFileSync(
    'copilot',
    [
      '--model',
      model,
      '--usage-output-file',
      file('usage'),
      '--disable-builtin-mcps',
      '--no-custom-instructions',
      '--no-auto-update',
      '--available-tools',
      'none',
      '--silent',
      '--stream',
      'off',
    ],
    {
      input,
      encoding: 'utf8',
      timeout: 120000,
      maxBuffer: 8192,
      stdio: ['pipe', 'pipe', 'pipe'],
    },
  )
}

function classificationFailure(error) {
  if (error instanceof SyntaxError) return 'invalid JSON'
  if (error.message === 'Invalid review batch') return 'invalid verdicts'
  if (error.syscall === 'open' || error.syscall === 'write')
    return 'failed to save verdicts'
  if (error.code === 'ETIMEDOUT') return 'timeout'
  if (error.code === 'ENOBUFS') return 'response too large'
  const message = `${error.stderr ?? ''}\n${error.stdout ?? ''}`
  if (/quota|rate limit|insufficient credits|budget exceeded/i.test(message))
    return 'quota or rate limit'
  if (/model .*not available|unsupported model|model not found/i.test(message))
    return 'model unavailable'
  if (
    /authentication|unauthorized|not logged in|invalid token|forbidden|bad credentials/i.test(
      message,
    )
  )
    return 'authentication or access denied'
  return 'CLI error'
}

function classify() {
  const queue = read('queue')
  const answers = []
  try {
    for (let i = 0; i < queue.length; i += batchSize) {
      const posts = queue.slice(i, i + batchSize)
      rmSync(file('usage'), { force: true })
      const start = performance.now()
      try {
        const raw = classifyBatch(prompt(posts))
        answers.push(...verdicts(raw, posts.length))
      } finally {
        const metrics = `Copilot: ${model}, ${posts.length} posts, ${((performance.now() - start) / 1000).toFixed(1)} s. AI credits: ${credits()}.`
        summary(metrics)
        if (replay) console.log(metrics)
      }
    }
    save('answers', answers)
  } catch (error) {
    summary(
      `Classification failed: ${classificationFailure(error)}. No actions taken; checkpoint not advanced.`,
    )
    throw error
  }
}

function refresh(item) {
  const [current] = load([item.id])
  if (current) current.access = access(current.login)
  return current
}

async function apply(item, verdict, fetchCurrent, minimize) {
  const original = item.original && (await fetchCurrent(item.original))
  const current = await fetchCurrent(item)
  if (
    !current ||
    current.id !== item.id ||
    current.hidden !== item.hidden ||
    current.time !== item.time ||
    current.login !== item.login ||
    digest(current) !== digest(item)
  )
    return 'skip'
  const action = decide(current, original, verdict)
  if (action === 'minimize' && minimize) await minimize(current.id)
  return action
}

function minimize(id) {
  gh(
    'api',
    'graphql',
    '-f',
    'query=mutation($id:ID!){minimizeComment(input:{subjectId:$id,classifier:DUPLICATE}){minimizedComment{isMinimized}}}',
    '-f',
    `id=${id}`,
  )
}

async function finish() {
  const queue = read('queue')
  const answers = queue.length
    ? verdicts(readFileSync(file('answers'), 'utf8'), queue.length)
    : []
  const mode = replay ? 'observe' : env.MODERATION_MODE || 'observe'
  const live = mode === 'enforce'
  const observe = mode === 'observe'
  summary(
    live
      ? '### Enforcement'
      : observe
        ? '### Observe (no changes)'
        : '### Dry run',
  )
  const counts = new Map()
  const groups = observe || live ? { Priority: [], Review: [], Keep: [] } : null
  try {
    for (const [i, item] of queue.entries()) {
      const decision = await apply(
        item,
        answers[i].verdict,
        refresh,
        live ? minimize : null,
      )
      const { score, evidence } = risk(answers[i], decision, item.scores)
      const priority = score !== null && score >= priorityThreshold
      let action = decision
      if (score !== null && (decision === 'keep' || decision === 'review'))
        action = score >= reviewThreshold ? 'review' : 'keep'
      const label =
        action === 'minimize' ? (live ? 'minimized' : 'would minimize') : action
      const reasons = item.reasons.join(', ')
      const key = `${label} (${reasons})`
      counts.set(key, (counts.get(key) ?? 0) + 1)
      if (!groups || action === 'skip') continue
      const group = priority
        ? groups.Priority
        : action === 'keep'
          ? groups.Keep
          : groups.Review
      const link = `[#${item.issue}](${item.url})`
      const original =
        action === 'minimize'
          ? ` · [original #${item.original.issue}](${item.original.url})`
          : ''
      const rating = score === null ? 'Unscored' : `${score}/100`
      group.push({
        score,
        line: `| ${link}${original} | ${rating} | ${label} | ${reasons} | ${evidence} |`,
      })
    }
  } finally {
    reportResults(groups, counts)
  }
}

function section(title, count, header, rows, open = false) {
  summary(
    `\n<details${open ? ' open' : ''}>\n<summary>${title} (${count})</summary>\n`,
  )
  summary(rows.length ? [header, ...rows].join('\n') : 'None.')
  summary('\n</details>')
}

function reportResults(groups, counts) {
  if (groups) {
    summary('\n#### Review priority (not a probability)')
    const icons = { Priority: '🔴', Review: '🟡', Keep: '🟢' }
    for (const [name, rows] of Object.entries(groups)) {
      rows.sort((a, b) => (b.score ?? -1) - (a.score ?? -1))
      const lines = rows.map((row) => row.line)
      section(
        `${icons[name]} ${name}`,
        rows.length,
        '| Issue / comment | Score | Decision | Screened for | Evidence |\n| --- | ---: | --- | --- | --- |',
        lines,
        name === 'Priority',
      )
      if (replay && name !== 'Keep') for (const line of lines) console.log(line)
    }
    if (replay) {
      const priority = groups.Priority.length
      console.log(
        `Replay: ${priority + groups.Review.length} flagged, ${priority} priority.`,
      )
      console.log(`Replay: ${groups.Keep.length} Keep rows in summary.`)
    }
  }
  const total = [...counts.values()].reduce((sum, count) => sum + count, 0)
  section(
    '📊 Completed decisions',
    total,
    '| Decision (screening reasons) | Count |\n| --- | ---: |',
    [...counts].map(([key, count]) => `| ${key} | ${count} |`),
  )
}

if (import.meta.main) {
  try {
    await { prepare, classify, finish }[process.argv[2]]()
  } catch (error) {
    console.error(
      `Moderation ${process.argv[2]} failed (${error.code ?? error.status ?? error.name}); checkpoint not advanced.`,
    )
    process.exitCode = 1
  }
}
