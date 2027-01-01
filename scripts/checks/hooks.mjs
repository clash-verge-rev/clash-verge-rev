import { execFileSync, spawnSync } from 'node:child_process'
import { existsSync, mkdtempSync, readFileSync, rmdirSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, posix } from 'node:path'
import { setImmediate } from 'node:timers/promises'

import { frontendScope, isFrontend } from './frontend.mjs'
import { isRustInput, plan, workspace } from './rust.mjs'

const git = (...args) =>
  execFileSync('git', args, { encoding: 'utf8' }).replace(/\n$/, '')

function gitPaths(...args) {
  return execFileSync('git', args, { encoding: 'utf8', maxBuffer: 64 << 20 })
    .split('\0')
    .filter(Boolean)
}

// Treat moves as a deletion and an addition, including moves out of scope.
const diff = ['diff', '--no-renames', '--name-only', '-z']
export function changedPaths(base, head) {
  return gitPaths(...diff, '--end-of-options', base, head, '--')
}

export function stagedPaths() {
  return gitPaths(...diff, '--cached')
}

export function sourceDiff(base, context, paths) {
  const tree = git(
    'rev-parse',
    '--verify',
    '--end-of-options',
    `${base}^{tree}`,
  )
  const diff = execFileSync(
    'git',
    [
      'diff',
      '--no-color',
      '--no-ext-diff',
      '--find-renames=1%',
      '--raw',
      '-z',
      '--patch',
      `-U${context}`,
      tree,
      '--',
      ...paths,
    ],
    { encoding: 'utf8', maxBuffer: 64 << 20 },
  )
  if (!diff) return []
  const [raw, patch] = diff.split('\0\0')
  const fields = raw.split('\0')
  const files = []
  for (let i = 0; i < fields.length; ) {
    const header = fields[i++]
    if (/ R\d+$/.test(header)) i++
    const file = fields[i++]
    if (header.endsWith(' T')) files.push(file)
    files.push(file)
  }
  const bodies = patch.split(/^diff --git /m).slice(1)
  if (files.length !== bodies.length)
    throw new Error('Git patch count mismatch')
  return bodies.map((body, i) => ({ file: files[i], body }))
}

export function pendingPaths() {
  return [
    ...new Set([
      ...stagedPaths(),
      ...gitPaths(...diff),
      ...gitPaths('ls-files', '--others', '--exclude-standard', '-z'),
    ]),
  ]
}

function refUpdates(input) {
  const updates = []
  for (const line of input.split('\n').filter(Boolean)) {
    const fields = line.split(' ')
    const [ref, local, , remote] = fields
    if (
      fields.length !== 4 ||
      fields.includes('') ||
      ![local, remote].every((sha) =>
        /^(?:[a-f0-9]{40}|[a-f0-9]{64})$/.test(sha),
      ) ||
      remote.length !== local.length
    )
      throw new Error('Invalid pre-push ref update')
    if (!/^0+$/.test(local) && local !== remote)
      updates.push({ ref, local, remote })
  }
  return updates
}

function newBranchBase(ref, local, remote) {
  if (ref === 'HEAD') ref = git('rev-parse', '--symbolic-full-name', 'HEAD')
  const fallback = `${remote}/HEAD`
  const branch = ref.startsWith('refs/heads/') ? ref.slice(11) : undefined
  const parent = branch
    ? git(
        'config',
        '--default',
        fallback,
        '--get',
        `branch.${branch}.stackParent`,
      )
    : fallback
  const resolve = (name) => {
    const result = spawnSync(
      'git',
      [
        'show-ref',
        '--verify',
        '--hash',
        `refs/remotes/${name.replace(/^refs\/remotes\//, '')}`,
      ],
      { encoding: 'utf8' },
    )
    if (result.error) throw new Error('Unable to resolve remote tracking ref.')
    return result.status === 0 ? result.stdout.trim() : null
  }
  let base = resolve(parent)
  if (!base && parent !== fallback) {
    console.error('Stack parent not found; using the remote default branch.')
    base = resolve(fallback)
  }
  if (!base)
    throw new Error(
      'Remote default branch not found; update its local tracking ref.',
    )
  return git('merge-base', local, base)
}

function pushChecks(paths, pending, contract) {
  const isContract = (path) => {
    // Git's recursive globs include dotfiles; node:path skips dot-prefixed components.
    const nested = path.replaceAll('/.', '/_.')
    return contract.some((glob) =>
      posix.matchesGlob(glob.includes('**') ? nested : path, glob),
    )
  }
  const checks = {
    rust: paths.filter(isRustInput),
    contract: paths.some(isContract),
    frontend: frontendScope(paths),
  }
  const members =
    (checks.rust.length || checks.contract) && pending.some(isRustInput)
      ? workspace()
      : null
  const desktopOnly = members && !plan(members, checks.rust).boundaries
  const dirty = pending.find((path) => {
    if (
      (path.startsWith('.github/workflows/') &&
        path !== '.github/workflows/frontend-check.yml') ||
      path.endsWith('.md')
    )
      return false
    if (path === 'Makefile.toml' || path.startsWith('makefiles/'))
      return Boolean(checks.rust.length || checks.contract || checks.frontend)
    if ((checks.rust.length || checks.contract) && isRustInput(path))
      return !desktopOnly || plan(members, [path]).desktop !== 'none'
    return (
      (checks.contract && isContract(path)) ||
      (checks.frontend && isFrontend(path))
    )
  })
  if (dirty)
    throw new Error(`Validation input differs from the pushed commit: ${dirty}`)
  return checks
}

export async function runPush(remote, validate) {
  if (!remote) throw new Error('Expected a remote from the Git pre-push hook')
  const updates = refUpdates(readFileSync(0, 'utf8'))
  if (!updates.length) return
  const head = git('rev-parse', 'HEAD')
  // HEAD uses local dependencies; only isolated checkouts can share a tree.
  const changes = new Map([[head, { commit: head, paths: new Set() }]])
  for (const { ref, local, remote: old } of updates) {
    const base = /^0+$/.test(old) ? newBranchBase(ref, local, remote) : old
    const commit = git('rev-parse', '--verify', `${local}^{commit}`)
    const key = commit === head ? head : git('rev-parse', `${commit}^{tree}`)
    if (!changes.has(key)) changes.set(key, { commit, paths: new Set() })
    const { paths } = changes.get(key)
    for (const path of changedPaths(base, commit)) paths.add(path)
  }
  const root = process.cwd()
  const gitEnv = {}
  let contract
  let directory
  let interrupted
  const cancel = (signal) => {
    interrupted = signal
  }
  try {
    for (const { commit, paths } of changes.values()) {
      if (!paths.size) continue
      const local = commit === head
      if (
        !local &&
        updates.length > 1 &&
        git(
          'diff',
          '--name-only',
          head,
          commit,
          '--',
          '.githooks',
          'Makefile.toml',
          'makefiles',
          'package.json',
          'scripts/checks',
          'scripts/contract',
        )
      )
        throw new Error(
          `Different validation rules at ${commit}; push it separately from its own checkout.`,
        )
      contract ??= JSON.parse(
        git('show', `${head}:scripts/contract/inputs.json`),
      ).contract
      const checks = pushChecks(
        [...paths],
        local ? pendingPaths() : [],
        contract,
      )
      if (!checks.rust.length && !checks.contract && !checks.frontend) continue
      if (!local) {
        if (updates.length === 1)
          throw new Error(
            'Check out the pushed commit before validating its changes.',
          )
        if (!directory) {
          process.on('SIGINT', cancel)
          process.on('SIGTERM', cancel)
          directory = mkdtempSync(join(tmpdir(), 'verge-push-'))
          // Worktree creation must not write through an inherited index.
          for (const name of ['GIT_DIR', 'GIT_WORK_TREE', 'GIT_INDEX_FILE']) {
            if (process.env[name] === undefined) continue
            gitEnv[name] = process.env[name]
          }
          delete process.env.GIT_INDEX_FILE
          git('worktree', 'add', '--quiet', '--detach', directory, commit)
          delete process.env.GIT_DIR
          delete process.env.GIT_WORK_TREE
          process.chdir(directory)
        } else {
          git('switch', '--quiet', '--detach', commit)
        }
        if (git('rev-parse', 'HEAD') !== commit || pendingPaths().length)
          throw new Error(`Expected a clean checkout of ${commit}`)
      }
      console.log(`Validating ${commit}`)
      validate(checks, !local)
      if (!local) {
        // Synchronous validators defer delivery of pending signals.
        await setImmediate()
        if (interrupted)
          throw new Error(`Validation interrupted by ${interrupted}`)
      }
    }
  } finally {
    if (directory) {
      process.chdir(root)
      Object.assign(process.env, gitEnv)
      if (existsSync(join(directory, '.git')))
        git('worktree', 'remove', '--force', directory)
      else if (existsSync(directory)) rmdirSync(directory)
    }
    process.off('SIGINT', cancel)
    process.off('SIGTERM', cancel)
  }
}
