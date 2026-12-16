import { execFileSync } from 'node:child_process'
import { dirname, relative, sep } from 'node:path'

const logging = 'clash-verge-logging'

export function workspace() {
  const metadata = JSON.parse(
    execFileSync(
      'cargo',
      ['metadata', '--no-deps', '--format-version', '1', '--locked'],
      { encoding: 'utf8' },
    ),
  )
  return metadata.packages
    .filter((pkg) => metadata.workspace_members.includes(pkg.id))
    .map(
      ({ name, dependencies, manifest_path, metadata: packageMetadata }) => ({
        name,
        dependencies,
        metadata: packageMetadata,
        dir: relative(metadata.workspace_root, dirname(manifest_path))
          .split(sep)
          .join('/'),
      }),
    )
}

function gitPaths(...args) {
  return execFileSync('git', args, { encoding: 'utf8', maxBuffer: 64 << 20 })
    .split('\0')
    .filter(Boolean)
}

// Treat moves as a deletion and an addition, including moves out of Rust scope.
const diff = ['diff', '--no-renames', '--name-only', '-z']
export function changedPaths(base, head) {
  return gitPaths(...diff, '--end-of-options', base, head, '--')
}

export function stagedPaths() {
  return gitPaths(...diff, '--cached')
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

export function isRustInput(path) {
  return (
    /^(crates|src-tauri)\/AGENTS\.md$/.test(path) ||
    (/^(crates|src-tauri)\//.test(path) && !path.endsWith('.md')) ||
    /(^|\/)(Cargo\.(toml|lock)|.*\.rs)$/.test(path) ||
    /^(\.cargo|scripts\/rust)\//.test(path) ||
    (path.startsWith('makefiles/') && path !== 'makefiles/frontend.toml') ||
    path === '.github/workflows/contract-parity.yml' ||
    /^(Makefile\.toml|rust-toolchain(\.toml)?|\.?(rustfmt|clippy)\.toml|deny\.toml|\.tool-versions)$/.test(
      path,
    ) ||
    /^\.github\/workflows\/.*(rust|cargo|crate|desktop|clippy|cross_check|backend-guardrails).*\.ya?ml$/.test(
      path,
    )
  )
}

export function checkBoundaries(members) {
  const names = new Set(members.map((pkg) => pkg.name))
  for (const pkg of members.filter((pkg) => pkg.dir.startsWith('crates/'))) {
    for (const dep of pkg.dependencies) {
      if (names.has(dep.name) && (dep.name !== logging || pkg.name === logging))
        throw new Error(
          `${pkg.name} must not depend on workspace member ${dep.name}`,
        )
    }
  }
}

function cratePackages(members) {
  return members
    .filter((pkg) => pkg.dir.startsWith('crates/'))
    .sort((a, b) => b.dir.length - a.dir.length)
}

export function checkPlatforms(members) {
  for (const { name, dir, metadata } of cratePackages(members)) {
    if (!['portable', 'native', 'linux'].includes(metadata?.cvr?.platform))
      throw new Error(
        `Set [package.metadata.cvr] platform = "portable", "native", or "linux" in ${dir}/Cargo.toml (${name})`,
      )
  }
}

export function plan(members, paths, options = {}) {
  const packages = cratePackages(members)
  const selected = new Set()
  let full = options.all ?? false
  let desktop = false
  let consumer = false
  let apiRisk = false
  if (options.package !== undefined) {
    if (!packages.some((pkg) => pkg.name === options.package))
      throw new Error(
        `Expected a workspace package under crates/, got: ${options.package}`,
      )
    selected.add(options.package)
  }
  for (const path of paths.filter(isRustInput)) {
    if (path.startsWith('src-tauri/')) {
      desktop = true
      continue
    }
    const pkg = packages.find((pkg) => path.startsWith(`${pkg.dir}/`))
    if (!pkg) {
      full = true
      break
    }
    selected.add(pkg.name)
    const file = path.slice(pkg.dir.length + 1)
    if (/^(tests\/|bench(es)?\/|src\/tests(\.rs$|\/))/.test(file)) continue
    consumer = true
    // Even a leaf module can be re-exported or implement a public type.
    if (!/^locales\/[^/]+\.ya?ml$/.test(file)) apiRisk = true
    if (pkg.name === logging) {
      for (const other of packages)
        if (other.dependencies.some((dep) => dep.name === logging))
          selected.add(other.name)
    }
  }
  if (full || selected.size > 0) checkPlatforms(members)
  const selectedPackages = packages
    .filter((pkg) => full || selected.has(pkg.name))
    .sort((a, b) => a.name.localeCompare(b.name))
  const crates = selectedPackages.map((pkg) => pkg.name)
  const groups = new Map()
  for (const pkg of selectedPackages) {
    const runners = ['ubuntu-22.04']
    if (
      pkg.metadata.cvr.platform === 'native' ||
      (options.deep && pkg.metadata.cvr.platform === 'portable')
    )
      runners.push('windows-latest', 'macos-latest')
    const tauri = pkg.dependencies.some((dep) => dep.name === 'tauri')
    for (const os of runners) {
      if (!groups.has(os)) groups.set(os, { os, packages: [], tauri: false })
      const group = groups.get(os)
      group.packages.push(pkg.name)
      group.tauri ||= tauri
    }
  }
  const matrix = [...groups.values()]
  const host = process.platform
  const boundaries = full || crates.length > 0
  const formatTask = boundaries
    ? 'rust-format-check'
    : desktop
      ? 'desktop-format-check'
      : null
  return {
    paths,
    full,
    crates,
    matrix,
    host,
    unavailable: selectedPackages
      .filter(
        (pkg) => pkg.metadata.cvr.platform === 'linux' && host !== 'linux',
      )
      .map((pkg) => pkg.name),
    format: formatTask !== null,
    formatTask,
    boundaries,
    desktop: full || desktop ? 'validate' : consumer ? 'check' : 'none',
    localDesktop: full || desktop ? 'validate' : apiRisk ? 'check' : 'none',
  }
}
