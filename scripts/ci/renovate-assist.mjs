import { createHash } from 'node:crypto'
import { readFileSync } from 'node:fs'
import { posix } from 'node:path'

const reviewer = 'renovate-minor-review.lock.yml'
const { contract } = JSON.parse(
  readFileSync(new URL('../contract/inputs.json', import.meta.url), 'utf8'),
)

const snapshot = `query($id: ID!, $base: String!) {
  node(id: $id) {
    ... on PullRequest {
      state isDraft changedFiles headRefOid baseRefOid baseRefName mergeable mergeStateStatus reviewDecision
      mergeQueueEntry { id }
      baseRepository { mergeQueue(branch: $base) { entries(first: 1) { totalCount } } }
      latestReviews(first: 100) { pageInfo { hasNextPage } nodes { state } }
      commits(last: 1) { nodes { commit {
        oid statusCheckRollup {
          state contexts(first: 100) {
            pageInfo { hasNextPage }
            nodes {
              ... on CheckRun {
                name status conclusion detailsUrl
                checkSuite { app { slug } workflowRun { event workflow { name } } }
              }
              ... on StatusContext { context state }
            }
          }
        }
      } } }
    }
  }
}`

function eligible(pr, context) {
  return (
    pr.state === 'open' &&
    !pr.draft &&
    pr.user.login === 'renovate[bot]' &&
    pr.head.repo?.full_name === `${context.repo.owner}/${context.repo.repo}` &&
    pr.head.ref.startsWith('renovate/') &&
    !pr.head.ref.includes('gh-aw') &&
    pr.base.ref === context.payload.repository.default_branch
  )
}

function ready(node, rollup, checks, paths) {
  if (
    node.mergeable !== 'MERGEABLE' ||
    node.mergeStateStatus !== 'CLEAN' ||
    node.baseRepository?.mergeQueue?.entries.totalCount !== 0 ||
    node.latestReviews.pageInfo.hasNextPage ||
    node.latestReviews.nodes.some((r) => r.state === 'CHANGES_REQUESTED') ||
    ['CHANGES_REQUESTED', 'REVIEW_REQUIRED'].includes(node.reviewDecision) ||
    rollup.state !== 'SUCCESS' ||
    checks.some((c) =>
      c.context
        ? c.state !== 'SUCCESS'
        : !['SUCCESS', 'SKIPPED'].includes(c.conclusion),
    )
  )
    return false

  const required = new Map([
    ['frontend', 'Frontend Check'],
    ['rustfmt', 'Check Formatting'],
    ['Rust validation', 'Clippy Lint'],
    ['ai-slop-gate', 'ai-slop-gate'],
    ['linked-issue-check', 'ai-slop-gate'],
  ])
  if (
    paths.some((path) => contract.some((glob) => posix.matchesGlob(path, glob)))
  )
    required.set('contract-parity', 'Contract Parity')
  if (
    paths.some(
      (path) =>
        path.startsWith('src-tauri/') ||
        path === '.github/workflows/backend-guardrails.yml',
    )
  )
    required.set('banned-patterns', 'Backend Guardrails')
  for (const check of checks) {
    const run = check.checkSuite?.workflowRun
    if (
      check.conclusion === 'SUCCESS' &&
      check.checkSuite?.app?.slug === 'github-actions' &&
      run?.event ===
        (run?.workflow?.name === 'ai-slop-gate'
          ? 'pull_request_target'
          : 'pull_request') &&
      required.get(check.name) === run.workflow?.name
    )
      required.delete(check.name)
  }
  return (
    required.size === 0 &&
    checks.some(
      (c) =>
        c.name === 'CodeQL' &&
        c.checkSuite?.app?.slug === 'github-advanced-security' &&
        c.conclusion === 'SUCCESS',
    ) &&
    (!paths.includes('package.json') ||
      checks.some(
        (c) => c.context === 'renovate/stability-days' && c.state === 'SUCCESS',
      ))
  )
}

export async function inspect(github, context, pr) {
  if (!eligible(pr, context)) return
  const files = await github.paginate(github.rest.pulls.listFiles, {
    ...context.repo,
    pull_number: pr.number,
    per_page: 100,
  })
  const paths = files.flatMap((file) =>
    [file.filename, file.previous_filename].filter(Boolean),
  )
  if (
    !files.length ||
    paths.some((path) => path.endsWith('.lock.yml')) ||
    files.some(
      (file) =>
        /^[+-].*github\/gh-aw\b/im.test(file.patch) ||
        (file.filename.startsWith('.github/workflows/') && !file.patch),
    )
  )
    return

  const { node } = await github.graphql(snapshot, {
    id: pr.node_id,
    base: pr.base.ref,
  })
  const commit = node?.commits.nodes[0]?.commit
  const rollup = commit?.statusCheckRollup
  if (
    !rollup ||
    rollup.contexts.pageInfo.hasNextPage ||
    node.state !== 'OPEN' ||
    node.isDraft ||
    node.mergeQueueEntry ||
    node.headRefOid !== pr.head.sha ||
    commit.oid !== pr.head.sha ||
    node.changedFiles !== files.length ||
    node.baseRefName !== pr.base.ref ||
    node.baseRefOid !== pr.base.sha
  )
    return
  const checks = rollup.contexts.nodes
  if (
    checks.some((c) =>
      c.context ? c.state === 'PENDING' : c.status !== 'COMPLETED',
    )
  )
    return
  const failures = []
  for (const check of checks) {
    if (
      check.conclusion !== 'FAILURE' ||
      check.checkSuite?.app?.slug !== 'github-actions' ||
      check.checkSuite.workflowRun?.event !== 'pull_request'
    )
      continue
    const job = check.detailsUrl?.match(/\/actions\/runs\/\d+\/job\/(\d+)$/)
    if (!job) continue
    const { data } = await github.rest.actions.getJobForWorkflowRun({
      ...context.repo,
      job_id: Number(job[1]),
    })
    const steps = data.steps
      .filter((s) => s.conclusion === 'failure')
      .map((s) => s.name)
    failures.push({ name: check.name, steps, url: check.detailsUrl })
  }
  if (!failures.length)
    return ready(node, rollup, checks, paths) ? { queue: true } : undefined

  const versions = files.map((file) => [
    file.filename,
    file.patch?.match(/^[+-].*$/gm) ?? file.sha,
  ])
  const failed = failures
    .map(({ name, steps }) => JSON.stringify([name, steps]))
    .sort()
  const key = createHash('sha256')
    .update(JSON.stringify([versions, failed]))
    .digest('hex')
  return { failures, key }
}

export async function route({ github, context, core }) {
  const base = context.payload.repository.default_branch
  const prs = await github.paginate(github.rest.pulls.list, {
    ...context.repo,
    state: 'open',
    base,
    per_page: 100,
  })
  let queued = false
  for (const pr of prs.filter((candidate) => eligible(candidate, context))) {
    try {
      const decision = await inspect(github, context, pr)
      if (decision?.queue && !queued) {
        const { data } = await github.rest.repos.compareCommitsWithBasehead({
          ...context.repo,
          basehead: `${base}...${pr.head.sha}`,
          per_page: 1,
        })
        if (data.status !== 'ahead' || data.base_commit.sha !== pr.base.sha) {
          core.info(`Waiting for Renovate to rebase #${pr.number}`)
          continue
        }
        const result = await github.graphql(
          `mutation($input: EnqueuePullRequestInput!) {
          enqueuePullRequest(input: $input) { mergeQueueEntry { id } }
        }`,
          {
            input: { pullRequestId: pr.node_id, expectedHeadOid: pr.head.sha },
          },
        )
        if (!result.enqueuePullRequest.mergeQueueEntry)
          throw new Error('Queue entry missing')
        queued = true
        core.info(`Queued #${pr.number} at ${pr.head.sha}`)
      } else if (decision?.failures) {
        const title = `Renovate analysis #${pr.number} ${decision.key}`
        const runs = await github.paginate(
          github.rest.actions.listWorkflowRuns,
          {
            ...context.repo,
            workflow_id: reviewer,
            event: 'workflow_dispatch',
            created: `>=${pr.created_at}`,
            per_page: 100,
          },
        )
        const attempts = runs.filter((run) => run.display_title === title)
        if (
          attempts.length >= 2 ||
          attempts.some(
            (run) => run.status !== 'completed' || run.conclusion === 'success',
          )
        )
          continue
        await github.rest.actions.createWorkflowDispatch({
          ...context.repo,
          workflow_id: reviewer,
          ref: base,
          inputs: {
            pr_number: String(pr.number),
            head_sha: pr.head.sha,
            failure_key: decision.key,
          },
        })
        core.info(`Requested Copilot analysis for #${pr.number}`)
      } else {
        core.info(`Not ready to queue #${pr.number}`)
      }
    } catch (error) {
      core.setFailed(`Renovate #${pr.number}: ${error.message}`)
    }
  }
}
