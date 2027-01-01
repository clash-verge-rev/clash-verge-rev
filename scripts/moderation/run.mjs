import { execFileSync } from 'node:child_process'
import { appendFileSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { limits, plan, protectedReason, unchanged } from './policy.mjs'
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
  execFileSync('gh', args, {
    encoding: 'utf8',
    maxBuffer: 32 * 1024 * 1024,
    stdio: 'pipe',
  })
const api = (path) => JSON.parse(gh('api', `${repo}/${path}`))
const summary = (text) => appendFileSync(env.GITHUB_STEP_SUMMARY, `${text}\n`)

function previousState(now, page = 1, retry = false) {
  const runs = api(
    `actions/workflows/issue-moderation.yml/runs?branch=${encodeURIComponent(env.GITHUB_REF_NAME)}&per_page=20&page=${page}`,
  )
  const scans = runs.workflow_runs.filter(
    (run) =>
      String(run.id) !== env.GITHUB_RUN_ID &&
      ['schedule', 'workflow_dispatch'].includes(run.event) &&
      run.display_title !== 'Issue moderation (Replay)' &&
      run.head_repository?.full_name === env.GITHUB_REPOSITORY,
  )
  const last = scans.find((run) => run.conclusion === 'success')
  retry ||= scans.length > 0 && scans[0] !== last
  if (!last && runs.workflow_runs.length === 20)
    return previousState(now, page + 1, retry)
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
  return { ...state, retry }
}

const issueGuard = `locked isPinned viewerCanClose viewerCanLabel
  assignees { totalCount } milestone { id } labels(first:50) { totalCount nodes { name } }
  comments { totalCount }
  timelineItems(last:1,itemTypes:[REOPENED_EVENT,UNLABELED_EVENT,ASSIGNED_EVENT,CONNECTED_EVENT,COMMENT_DELETED_EVENT,RENAMED_TITLE_EVENT]) { totalCount }`

function load(ids, verify = false) {
  const result = []
  const guard = verify ? issueGuard : ''
  for (let index = 0; index < ids.length; index += 40) {
    const query = `query { nodes(ids:${JSON.stringify(ids.slice(index, index + 40))}) {
      __typename id
      ... on Issue { repository{nameWithOwner} url number title body author {login __typename} authorAssociation createdAt lastEditedAt closed ${guard} }
      ... on IssueComment { repository{nameWithOwner} url body author {login __typename} authorAssociation createdAt updatedAt lastEditedAt isMinimized isPinned viewerCanMinimize issue { number closed ${guard} } }
    } }`
    const { data } = JSON.parse(gh('api', 'graphql', '-f', `query=${query}`))
    for (const node of data.nodes) {
      if (
        !node?.author?.login ||
        node.repository?.nameWithOwner !== env.GITHUB_REPOSITORY ||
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
        ...(verify && {
          guard: node.issue ?? node,
          updated: Date.parse(node.updatedAt),
          pinned: node.isPinned,
          canMinimize: node.viewerCanMinimize,
        }),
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
      const complete =
        result.incomplete_results === false &&
        result.total_count === history.length &&
        history.every(
          (row) =>
            row.user?.login === login &&
            row.repository_url &&
            !row.pull_request,
        )
      if (!complete) incomplete++
      for (const item of items) item.historyComplete = complete
    } catch {
      incomplete++
    }
    for (const item of items)
      Object.assign(
        item,
        automation(
          item,
          history,
          `${env.GITHUB_API_URL || 'https://api.github.com'}/${repo}`,
        ),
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
  for (const item of queue)
    item.retry =
      !replay &&
      (env.GITHUB_RUN_ATTEMPT !== '1' ||
        previous.retry ||
        Object.hasOwn(previous.seen, item.id))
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
  const [current] = load([item.id], true)
  if (current) current.access = access(current.login)
  return current
}

function mutate(query, id, args = []) {
  const result = JSON.parse(
    gh('api', 'graphql', '-f', `query=${query}`, '-f', `id=${id}`, ...args),
  )
  if (result.errors?.length) throw new Error('Mutation failed')
  return result.data
}

function apply(item, current, proposed, link, live) {
  const { fold, labels, close } = proposed
  const effects = []
  function write(description, operation) {
    if (!live) {
      effects.push(`would ${description}`)
      return
    }
    try {
      if (!operation()) throw new Error('Unconfirmed mutation')
    } catch (error) {
      summary(
        `- ${link} · unconfirmed: ${description}. Check GitHub before retrying.`,
      )
      throw error
    }
    effects.push(description)
    summary(`- ${link} · applied: ${description}`)
  }
  if (fold) {
    if (!current.canMinimize) return { human: 'Cannot minimize', effects }
    write(
      `minimize ${fold}`,
      () =>
        mutate(
          `mutation($id:ID!){minimizeComment(input:{subjectId:$id,classifier:${fold}}){minimizedComment{isMinimized}}}`,
          current.id,
        ).minimizeComment.minimizedComment.isMinimized === true,
    )
  }
  if (labels) {
    if (
      !current.guard.viewerCanLabel ||
      (close && !current.guard.viewerCanClose)
    )
      return { human: 'Missing issue permissions', effects }
    const ids = live
      ? labels.map((name) => api(`labels/${encodeURIComponent(name)}`).node_id)
      : []
    if (live) {
      if (!ids.every(Boolean)) throw new Error('Missing moderation label')
      const latest = refresh(item)
      if (
        !unchanged(item, latest) ||
        protectedReason(latest) ||
        !latest.guard.viewerCanLabel ||
        (close && !latest.guard.viewerCanClose)
      )
        return { human: 'Changed before labeling', effects }
    }
    write(`add ${labels.join(', ')}`, () => {
      const added = mutate(
        'mutation($id:ID!,$ids:[ID!]!){addLabelsToLabelable(input:{labelableId:$id,labelIds:$ids}){labelable{labels(first:50){nodes{name}}}}}',
        current.id,
        ids.flatMap((id) => ['-f', `ids[]=${id}`]),
      ).addLabelsToLabelable.labelable.labels.nodes
      return labels.every((name) => added.some((label) => label.name === name))
    })
    if (close) {
      if (live) {
        const latest = refresh(item)
        if (
          !unchanged(item, latest) ||
          protectedReason(latest, labels) ||
          !latest.guard.viewerCanClose
        )
          return {
            human: 'Changed after labeling; verify before closing',
            effects,
          }
      }
      write('close as not planned', () => {
        const issue = mutate(
          'mutation($id:ID!){closeIssue(input:{issueId:$id,stateReason:NOT_PLANNED}){issue{closed stateReason}}}',
          current.id,
        ).closeIssue.issue
        return issue.closed === true && issue.stateReason === 'NOT_PLANNED'
      })
    }
  }
  return { ...proposed, effects }
}

function finish() {
  const queue = read('queue')
  const answers = queue.length
    ? verdicts(readFileSync(file('answers'), 'utf8'), queue.length)
    : []
  const mode = replay ? 'strict' : env.MODERATION_MODE || 'observe'
  const live = !replay && ['enforce', 'balanced', 'strict'].includes(mode)
  const observe = replay || mode === 'observe'
  const remaining = { ...limits }
  summary(
    live
      ? `### Enforcement (${mode})`
      : observe
        ? '### Observe (no changes) — Strict preview'
        : '### Dry run',
  )
  const counts = new Map()
  const groups = observe || live ? { Priority: [], Review: [], Keep: [] } : null
  const work = {
    human: [],
    automated: [],
    protected: [],
    risk: 0,
    handled: 0,
    recorded: 0,
  }
  try {
    for (const [i, item] of queue.entries()) {
      const answer = answers[i]
      const original =
        item.original &&
        answer.verdict === 'duplicate' &&
        refresh(item.original)
      const current = refresh(item)
      const decision = unchanged(item, current)
        ? decide(current, original, answer.verdict)
        : 'skip'
      const { score, evidence } = risk(answers[i], decision, item.scores)
      const priority = score !== null && score >= priorityThreshold
      let action = decision
      if (score !== null && (decision === 'keep' || decision === 'review'))
        action = score >= reviewThreshold ? 'review' : 'keep'
      const link = `[#${item.issue}](${item.url})`
      const proposal = plan(
        item,
        current,
        answer,
        action,
        score,
        mode === 'observe' ? 'strict' : mode,
        remaining,
      )
      const outcome = apply(item, current, proposal, link, live)
      const label =
        outcome.effects.join('; ') ||
        (action === 'minimize' ? 'review' : action)
      const reasons = item.reasons.join(', ')
      const key = `${label} (${reasons})`
      counts.set(key, (counts.get(key) ?? 0) + 1)
      if (!groups) continue
      if (outcome.human) work.human.push(`| ${link} | ${outcome.human} |`)
      if (outcome.protected)
        work.protected.push(`| ${link} | ${outcome.protected} |`)
      else {
        if (action !== 'keep') work.risk++
        if (outcome.record) work.recorded++
        if (!outcome.human && outcome.effects.length) work.handled++
        if (outcome.effects.length)
          work.automated.push(`| ${link} | ${label} |`)
      }
      if (action === 'skip') continue
      const group = priority
        ? groups.Priority
        : action === 'keep'
          ? groups.Keep
          : groups.Review
      const comparison =
        action === 'minimize'
          ? ` · [original #${item.original.issue}](${item.original.url})`
          : ''
      const rating = score === null ? 'Unscored' : `${score}/100`
      group.push({
        score,
        line: `| ${link}${comparison} | ${rating} | ${outcome.protected ? 'protected' : outcome.record ? 'record only' : label} | ${reasons} | ${evidence}${item.templateMatch && !item.scores['repeated template'] ? ', matching template (not scored separately)' : ''}${answer.verdict === 'review' ? `, project evidence: ${answer.projectEvidence}` : ''} |`,
      })
    }
  } finally {
    reportResults(groups, counts, work, live)
  }
}

function section(title, count, header, rows, open = false) {
  summary(
    `\n<details${open ? ' open' : ''}>\n<summary>${title} (${count})</summary>\n`,
  )
  summary(rows.length ? [header, ...rows].join('\n') : 'None.')
  summary('\n</details>')
}

function reportResults(groups, counts, work, live) {
  const total = [...counts.values()].reduce((sum, count) => sum + count, 0)
  if (groups) {
    const eligible = total - work.protected.length
    const rate = (n, d) =>
      d ? `${n}/${d} (${((100 * n) / d).toFixed(1)}%)` : 'N/A'
    const automatic = eligible - work.risk + work.recorded + work.handled
    const overview = `${live ? 'Actual' : 'Simulated'} automation: ${rate(automatic, eligible)} overall; ${rate(work.handled, work.risk)} at risk. Human review: ${work.human.length}. Record only: ${work.recorded}. Protected: ${work.protected.length}.`
    summary(`\n${overview}`)
    if (replay) console.log(overview)
    const header = '| Issue / comment | Reason or action |\n| --- | --- |'
    section(
      '🟡 Human review required',
      work.human.length,
      header,
      work.human,
      true,
    )
    section(
      live ? '🛡️ Automated actions' : '🛡️ Simulated actions',
      work.automated.length,
      header,
      work.automated,
      true,
    )
    section('🔒 Protected', work.protected.length, header, work.protected)
    summary(
      '\nRecovery: unminimize a comment, remove a label or reopen the issue. Use `moderation:approved` to protect a thread.',
    )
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
        false,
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
