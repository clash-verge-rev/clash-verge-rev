import { execFileSync, spawnSync } from 'node:child_process'
import { readFileSync } from 'node:fs'
import { posix } from 'node:path'

import {
  changedPaths,
  isRustInput,
  pendingPaths,
  plan,
  workspace,
} from './scope.mjs'

const git = (...args) =>
  execFileSync('git', args, { encoding: 'utf8' }).replace(/\n$/, '')

const isFrontendApp = (path) =>
  (/^(src|tests)\//.test(path) && !/\.mdx?$/.test(path)) ||
  path === '.github/workflows/frontend-check.yml' ||
  /^(package\.json|pnpm-(lock|workspace)\.yaml|\.npmrc)$/.test(path) ||
  /^(biome|knip|tsconfig(\.[^/]+)?)\.jsonc?$/.test(path) ||
  /^(eslint|vite|vitest)\.config\.[^/]+$/.test(path) ||
  /^scripts\/(generate-i18n-keys|cleanup-unused-i18n|check-architecture|gen-contract)\.mjs$/.test(
    path,
  )
const isFrontendScript = (path) =>
  path === 'makefiles/frontend.toml' ||
  /^scripts(-workflow)?\/.*\.(jsx?|tsx?|[mc][jt]s|json|s?css|sass|html)$/.test(
    path,
  )
const isFrontend = (path) => isFrontendApp(path) || isFrontendScript(path)

export function frontendScope(paths) {
  if (paths.some(isFrontendApp)) return 'full'
  return paths.some(isFrontendScript) ? 'scripts' : null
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

function pushChecks(updates, head, pending) {
  const { contract } = JSON.parse(
    git('show', 'HEAD:scripts/contract-inputs.json'),
  )
  const isContract = (path) => {
    // Git's recursive globs include dotfiles; node:path skips dot-prefixed components.
    const nested = path.replaceAll('/.', '/_.')
    return contract.some((glob) =>
      posix.matchesGlob(glob.includes('**') ? nested : path, glob),
    )
  }
  const relevant = (path) =>
    isRustInput(path) || isContract(path) || isFrontend(path)
  const changed = new Set()
  for (const { commit, paths } of updates) {
    if (!paths.some(relevant)) continue
    if (commit !== head)
      throw new Error(
        'Check out the pushed commit before validating its changes.',
      )
    for (const path of paths) changed.add(path)
  }
  const paths = [...changed]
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

export function readPush(remote) {
  if (!remote) throw new Error('Expected a remote from the Git pre-push hook')
  const updates = refUpdates(readFileSync(0, 'utf8'))
  if (!updates.length) return
  const changes = updates.map(({ ref, local, remote: old }) => {
    const base = /^0+$/.test(old) ? newBranchBase(ref, local, remote) : old
    const commit = git('rev-parse', '--verify', `${local}^{commit}`)
    return { commit, paths: changedPaths(base, commit) }
  })
  return pushChecks(changes, git('rev-parse', 'HEAD'), pendingPaths())
}
