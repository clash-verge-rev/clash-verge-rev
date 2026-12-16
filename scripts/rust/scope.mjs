import { execFileSync } from 'node:child_process'
import { globSync, readFileSync } from 'node:fs'
import { dirname, join, relative, sep } from 'node:path'

const logging = 'clash-verge-logging'
const linuxOnly = process.env.RUST_LINUX_ONLY?.split(' ') ?? []
const crossPlatform = process.env.RUST_CROSS_PLATFORM?.split(' ') ?? []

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
    .map(({ name, dependencies, manifest_path }) => ({
      name,
      dependencies,
      dir: relative(metadata.workspace_root, dirname(manifest_path))
        .split(sep)
        .join('/'),
    }))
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
    /^(\.cargo|makefiles|scripts\/rust)\//.test(path) ||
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

export function checkPlatforms(members, root = '.') {
  const packages = cratePackages(members)
  const cfg =
    /\b(?:cfg(?:_attr)?!?\s*\([^;{]*?|cfg_select\s*![\s\S]*?)\b(?:target_\w+|windows|unix)\b/
  const osApi = /\bstd\s*::\s*(?:\{[^;]*?)?\bos\s*::\s*(?:\{\s*)?(?!raw\b)\w+/
  const groupedOs =
    /\bstd\s*::\s*(?:\{[^;]*?)?\bos\s*::\s*\{[^;]*\b(?:unix|windows|fd|linux|android|wasi|hermit|motor|trusty|uefi|vxworks|solid|teeos)\b/
  for (const { name, dir, dependencies } of packages) {
    if (linuxOnly.includes(name) || crossPlatform.includes(name)) continue
    const target = dependencies.find(
      (dep) => dep.target && dep.target !== 'cfg(loom)',
    )
    const exclude = packages
      .filter((pkg) => pkg.dir.startsWith(`${dir}/`))
      .map((pkg) => `${pkg.dir}/**`)
    const source = globSync(`${dir}/**/*.rs`, { cwd: root, exclude }).find(
      (file) => {
        const code = readFileSync(join(root, file), 'utf8')
        return cfg.test(code) || osApi.test(code) || groupedOs.test(code)
      },
    )
    if (target || source)
      throw new Error(
        `Declare ${name}'s platform policy in makefiles/crates.toml (${target?.target ?? source})`,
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
  const crates = (full ? packages.map((pkg) => pkg.name) : [...selected]).sort()
  const matrix = crates.flatMap((name) => {
    const runners = ['ubuntu-22.04']
    if (crossPlatform.includes(name))
      runners.push('windows-latest', 'macos-latest')
    return runners.map((os) => ({ package: name, os }))
  })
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
    unavailable: crates.filter(
      (name) => linuxOnly.includes(name) && host !== 'linux',
    ),
    format: formatTask !== null,
    formatTask,
    boundaries,
    desktop: full || desktop ? 'validate' : consumer ? 'check' : 'none',
    localDesktop: full || desktop ? 'validate' : apiRisk ? 'check' : 'none',
  }
}
