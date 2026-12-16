import { execFileSync } from 'node:child_process'
import { writeFileSync } from 'node:fs'
import { dirname, relative, sep } from 'node:path'
import { parseArgs } from 'node:util'

import {
  changedPaths,
  checkBoundaries,
  checkPlatforms,
  pendingPaths,
  plan,
} from './scope.mjs'

function workspace() {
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

function main(action, args) {
  const members = workspace()
  if (action === 'boundaries') {
    checkBoundaries(members)
    checkPlatforms(members)
    return
  }
  if (action === 'input') {
    if (args.length !== 1) throw new Error('Expected exactly one crate name')
    if (plan(members, [], { package: args[0] }).unavailable.length)
      throw new Error(`${args[0]} requires Linux`)
    return
  }
  const { values } = parseArgs({
    args,
    options: {
      base: { type: 'string' },
      head: { type: 'string' },
      all: { type: 'boolean' },
      package: { type: 'string' },
      ...(action === 'scope'
        ? { output: { type: 'string' } }
        : { 'dry-run': { type: 'boolean' } }),
    },
  })
  const { base, head, all, package: name, output } = values
  const range = base !== undefined || head !== undefined
  if (
    (range && (!base || !head)) ||
    [range, all, name !== undefined].filter(Boolean).length > 1
  )
    throw new Error('Use --base REV --head REV, --all or --package NAME')
  const paths = range
    ? changedPaths(base, head)
    : all || name !== undefined
      ? []
      : pendingPaths()
  const result = plan(members, paths, values)
  if (action === 'scope') {
    if (result.boundaries) checkPlatforms(members)
    const json = JSON.stringify(result)
    if (output !== undefined) writeFileSync(output, `${json}\n`)
    else console.log(json)
    return
  }
  function run(...task) {
    console.log(`cargo make ${task.join(' ')}`)
    if (!values['dry-run'])
      execFileSync('cargo', ['make', ...task], { stdio: 'inherit' })
  }
  if (!result.format) return console.log('No Rust changes')
  console.log(`Host: ${result.host}; other platforms require CI`)
  if (action !== 'crates') run(result.formatTask)
  if (result.boundaries) run('crate-boundaries')
  for (const pkg of result.crates) {
    if (result.unavailable.includes(pkg))
      console.log(`${pkg} requires Linux; not run`)
    else run('crate-validate', pkg)
  }
  if (action !== 'crates' && result.localDesktop !== 'none')
    run(`desktop-${result.localDesktop}`)
}

try {
  main(process.argv[2], process.argv.slice(3))
} catch (error) {
  console.error(error.message)
  process.exitCode = 1
}
