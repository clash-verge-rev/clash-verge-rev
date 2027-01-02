import { execFileSync } from 'node:child_process'
import { writeFileSync } from 'node:fs'
import { parseArgs } from 'node:util'

import { frontendScope } from './frontend.mjs'
import { changedPaths, pendingPaths, runPush, stagedPaths } from './hooks.mjs'
import { runWithReceipt } from './receipt.mjs'
import {
  checkBoundaries,
  checkPlatforms,
  isRustInput,
  plan,
  workspace,
} from './rust.mjs'

function make(...task) {
  execFileSync('cargo', ['make', ...task], { stdio: 'inherit' })
}

function main(action, args) {
  if (action === 'duplication') {
    const { values } = parseArgs({
      args,
      options: { base: { type: 'string' }, scope: { type: 'string' } },
    })
    return import('./duplication.mjs').then(({ report }) => report(values))
  }
  if (action === 'frontend-scope') {
    if (args.length !== 1) throw new Error('Expected one base revision')
    console.log(frontendScope(changedPaths(args[0], 'HEAD')) ?? 'none')
    return
  }
  if (action === 'format-staged') {
    const paths = stagedPaths().filter(
      (path) => isRustInput(path) && path.endsWith('.rs'),
    )
    if (paths.length)
      make(plan(workspace(), paths).formatTask.replace(/-check$/, ''))
    return
  }
  if (action === 'pre-push') {
    return runPush(process.env.CVR_PUSH_REMOTE, (checks, isolated) => {
      if (isolated && (checks.contract || checks.frontend))
        execFileSync(
          'pnpm',
          ['install', '--frozen-lockfile', '--ignore-scripts'],
          {
            stdio: 'inherit',
            shell: process.platform === 'win32',
          },
        )
      if (checks.contract) make('contract-check')
      if (checks.rust.length)
        validate(plan(workspace(), checks.rust), { push: true, isolated })
      if (checks.frontend)
        make(
          '--allow-private',
          checks.frontend === 'full' ? 'frontend-check' : 'knip-check',
        )
    })
  }
  const members = workspace()
  if (['check', 'clippy', 'test'].includes(action)) {
    if (args.length !== 1) throw new Error('Expected one JSON package array')
    const packages = JSON.parse(args[0])
    if (
      !Array.isArray(packages) ||
      packages.length === 0 ||
      packages.some((pkg) => typeof pkg !== 'string') ||
      new Set(packages).size !== packages.length
    )
      throw new Error('Expected a nonempty array of unique package names')
    for (const pkg of packages) {
      if (plan(members, [], { package: pkg }).unavailable.length)
        throw new Error(`${pkg} requires Linux`)
    }
    runPackages(packages, `crate-${action}`)
    return
  }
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
        ? { output: { type: 'string' }, deep: { type: 'boolean' } }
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
    const json = JSON.stringify(result)
    if (output !== undefined) writeFileSync(output, `${json}\n`)
    else console.log(json)
    return
  }
  validate(result, {
    cratesOnly: action === 'crates',
    dryRun: values['dry-run'],
  })
}

function runPackages(packages, task) {
  const failed = []
  for (const pkg of packages) {
    console.log(`::group::${task} ${pkg}`)
    try {
      make(task, pkg)
    } catch {
      failed.push(pkg)
    } finally {
      console.log('::endgroup::')
    }
  }
  if (failed.length) throw new Error(`${task} failed: ${failed.join(', ')}`)
}

function validate(result, { cratesOnly, dryRun, push, isolated }) {
  if (!result.format) return console.log('No Rust changes')
  console.log(`Host: ${result.host}; other platforms require CI`)
  if (result.full) console.log(`Full Rust validation: ${result.fullReason}`)
  const tasks = []
  if (!cratesOnly) tasks.push([result.formatTask])
  if (result.boundaries) tasks.push(['crate-boundaries'])
  for (const pkg of result.crates) {
    if (result.unavailable.includes(pkg))
      console.log(`${pkg} requires Linux; not run`)
    else tasks.push(['crate-validate', pkg])
  }
  if (!cratesOnly && result.localDesktop !== 'none')
    tasks.push([`desktop-${result.localDesktop}`])
  function run() {
    for (const task of tasks) {
      console.log(`cargo make ${task.join(' ')}`)
      if (!dryRun) make(...task)
    }
  }
  if (dryRun || isolated || cratesOnly || process.env.CI) return run()
  runWithReceipt(tasks, push, run)
}

try {
  await main(process.argv[2], process.argv.slice(3))
} catch (error) {
  console.error(error.message)
  process.exitCode = 1
}
