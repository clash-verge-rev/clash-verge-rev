import assert from 'node:assert/strict'
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'

import { checkBoundaries, checkPlatforms, isRustInput, plan } from './scope.mjs'

const logging = 'clash-verge-logging'
const members = [
  { name: 'desktop', dir: 'src-tauri', dependencies: [{ name: 'alpha' }] },
  { name: logging, dir: 'crates/log', dependencies: [] },
  { name: 'alpha', dir: 'crates/new-name', dependencies: [{ name: logging }] },
  { name: 'beta', dir: 'crates/b', dependencies: [] },
]
const scope = (...paths) => plan(members, paths)

test('scope follows manifest names and broadens for removed paths and shared inputs', () => {
  const mixed = scope('crates/new-name/tests/a.rs', 'crates/b/src/lib.rs')
  assert.deepEqual(mixed.crates, ['alpha', 'beta'])
  assert.equal(mixed.localDesktop, 'check')
  assert.equal(mixed.formatTask, 'rust-format-check')
  assert.equal(mixed.boundaries, true)
  for (const path of [
    'crates/old-name/src/lib.rs',
    'Cargo.toml',
    'Cargo.lock',
    '.cargo/config',
    'rust-toolchain.toml',
    '.github/workflows/lint-clippy.yml',
    '.github/workflows/contract-parity.yml',
    'makefiles/crates.toml',
    '.github/workflows/cross_check.yaml',
  ]) {
    const result = scope(path, 'crates/new-name/src/lib.rs')
    assert.deepEqual(result.crates, ['alpha', 'beta', logging], path)
    assert.equal(result.desktop, 'validate')
    assert.equal(result.boundaries, true)
    assert.equal(result.formatTask, 'rust-format-check')
  }
  assert.throws(() => plan(members, [], { package: 'desktop' }))
})

test('a nested workspace member owns its files, not its parent', () => {
  const child = { name: 'child', dir: 'crates/b/child', dependencies: [] }
  const result = plan([...members, child], ['crates/b/child/tests/case.rs'])
  assert.deepEqual(result.crates, ['child'])
  assert.equal(result.desktop, 'none')
})

test('portable crates require a policy for target-specific branches and APIs', (t) => {
  const root = mkdtempSync(join(tmpdir(), 'rust-scope-'))
  t.after(() => rmSync(root, { recursive: true }))
  mkdirSync(join(root, 'crates/b'), { recursive: true })
  const file = join(root, 'crates/b/lib.rs')
  writeFileSync(
    file,
    'use std::os::raw::c_int; use std::{io, os::raw::c_char};',
  )
  checkPlatforms(members, root)
  for (const code of [
    'cfg_select! { target_os = "linux" => { fn run() {} } }',
    'use std::os::unix::fs::PermissionsExt;',
    'use std::{fs::Permissions, os::unix::fs::PermissionsExt};',
    'use std::os::{raw::c_int, unix::fs::PermissionsExt};',
    'use std::os::windows::ffi::OsStrExt;',
    'use std::os::fd::AsFd;',
  ]) {
    writeFileSync(file, code)
    assert.throws(() => checkPlatforms(members, root), /beta/, code)
  }
})

test('production changes include logging consumers and a CI desktop check, tests do not', () => {
  const production = scope('crates/log/src/writer.rs')
  assert.deepEqual(production.crates, ['alpha', logging])
  assert.equal(production.desktop, 'check')
  assert.equal(production.localDesktop, 'check')
  const resource = scope('crates/b/locales/de.yml')
  assert.equal(resource.desktop, 'check')
  assert.equal(resource.localDesktop, 'none')
  assert.equal(scope('crates/b/Cargo.toml').localDesktop, 'check')
  const tests = scope('crates/log/tests/io.rs', 'crates/log/src/tests.rs')
  assert.deepEqual(tests.crates, [logging])
  assert.equal(tests.desktop, 'none')
  assert.equal(tests.localDesktop, 'none')
  const desktop = scope('src-tauri/src/main.rs')
  assert.deepEqual(desktop.crates, [])
  assert.equal(desktop.desktop, 'validate')
  assert.equal(desktop.boundaries, false)
  assert.equal(desktop.formatTask, 'desktop-format-check')
  const none = scope('docs/guide.md')
  assert.equal(none.boundaries, false)
  assert.equal(none.formatTask, null)
})

test('Rust input filtering keeps policy and crate data but not docs or frontend files', () => {
  const paths = [
    'docs/guide.md',
    'src/page.tsx',
    'crates/b/README.md',
    'crates/AGENTS.md',
    'crates/b/locales/de.yml',
  ]
  assert.deepEqual(paths.filter(isRustInput), [
    'crates/AGENTS.md',
    'crates/b/locales/de.yml',
  ])
})

test('boundary checks use declared package names even for inactive and renamed edges', () => {
  checkBoundaries(members)
  for (const [from, name] of [
    [logging, 'alpha'],
    ['alpha', 'beta'],
    ['beta', 'desktop'],
  ]) {
    const graph = structuredClone(members)
    graph
      .find((pkg) => pkg.name === from)
      .dependencies.push({
        name,
        rename: 'alias',
        kind: 'build',
        optional: true,
        target: 'cfg(windows)',
      })
    assert.throws(() => checkBoundaries(graph), new RegExp(`${from}.*${name}`))
  }
})
