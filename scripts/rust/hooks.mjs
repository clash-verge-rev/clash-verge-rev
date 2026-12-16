import { execFileSync } from 'node:child_process'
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
const isFrontend = (path) =>
  /\.(jsx?|tsx?|[mc][jt]s|json|s?css|sass|html)$/.test(path) ||
  /^pnpm-(lock|workspace)\.yaml$/.test(path)
const isFrontendMakefile = (path) =>
  path === 'Makefile.toml' || /^makefiles\/(frontend|hooks)\.toml$/.test(path)

export function refUpdates(input) {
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
  const tracking = `refs/remotes/${parent.replace(/^refs\/remotes\//, '')}`
  return git(
    'merge-base',
    local,
    git('show-ref', '--verify', '--hash', tracking),
  )
}

export function pushChecks(updates, head, pending) {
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
    frontend: paths.some(isFrontend),
  }
  const members =
    checks.rust.length && !checks.contract && pending.some(isRustInput)
      ? workspace()
      : null
  const desktopOnly = members && !plan(members, checks.rust).boundaries
  const dirty = pending.find(
    (path) =>
      ((checks.rust.length || checks.contract) &&
        isRustInput(path) &&
        (!desktopOnly || plan(members, [path]).desktop !== 'none')) ||
      (checks.contract && isContract(path)) ||
      (checks.frontend && (isFrontend(path) || isFrontendMakefile(path))),
  )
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
