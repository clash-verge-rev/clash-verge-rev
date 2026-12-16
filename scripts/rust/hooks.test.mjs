import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { cpSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'
import { pathToFileURL } from 'node:url'

import { pushChecks, refUpdates } from './hooks.mjs'

test('read every update, skipping deletions and unchanged refs', () => {
  const local = '1'.repeat(40)
  const old = '2'.repeat(40)
  const zero = '0'.repeat(40)
  const input = `(delete) ${zero} refs/heads/gone ${old}
refs/heads/a ${local} refs/heads/a ${local}
refs/heads/b ${local} refs/heads/other ${old}
refs/heads/c\u00a0d ${local} refs/heads/c\u00a0d ${zero}
`
  assert.deepEqual(refUpdates(input), [
    { ref: 'refs/heads/b', local, remote: old },
    { ref: 'refs/heads/c\u00a0d', local, remote: zero },
  ])
})

test('dirty contract rules cannot suppress IPC or block docs pushes', async (t) => {
  const root = mkdtempSync(join(tmpdir(), 'push-contract-'))
  t.after(() => rmSync(root, { recursive: true }))
  cpSync(import.meta.dirname, join(root, 'rust'), { recursive: true })
  const { pushChecks } = await import(
    pathToFileURL(join(root, 'rust/hooks.mjs'))
  )
  const check = (path) =>
    pushChecks([{ commit: 'head', paths: [path] }], 'head', [
      'scripts/contract-inputs.json',
    ])
  writeFileSync(join(root, 'contract-inputs.json'), '{"contract":[]}')
  assert.throws(() => check('src-tauri/src/main.rs'), /contract-inputs/)
  writeFileSync(join(root, 'contract-inputs.json'), 'invalid')
  assert.equal(check('README.md').contract, false)
})

test('only desktop validation without IPC permits pending crate tests', () => {
  const icon = 'src-tauri/icons/icon.png'
  const crate = 'crates/clash-verge-draft'
  const check = (path, pending) =>
    pushChecks([{ commit: 'head', paths: [path] }], 'head', [pending])
  for (const input of ['tests/test_me.rs', 'benches/perf.rs', 'src/tests.rs']) {
    assert.doesNotThrow(() => check(icon, `${crate}/${input}`))
    assert.throws(
      () => check('src-tauri/src/main.rs', `${crate}/${input}`),
      /Validation input/,
    )
    assert.throws(
      () => check(`${crate}/data`, `${crate}/${input}`),
      /Validation input/,
    )
  }
  for (const input of [
    'Cargo.lock',
    `${crate}/src/lib.rs`,
    'src-tauri/src/main.rs',
  ]) {
    assert.throws(() => check(icon, input), /Validation input/)
  }
})

test('Sass participates in pushed and pending frontend inputs', () => {
  const updates = [{ commit: 'head', paths: ['src/style.sass'] }]
  assert.equal(pushChecks(updates, 'head', []).frontend, true)
  assert.throws(
    () => pushChecks(updates, 'head', ['src/other.sass']),
    /other.sass/,
  )
})

test('cargo make forwards the entire Git update stream to the hook', () => {
  const result = spawnSync('cargo', ['make', 'pre-push'], {
    env: { ...process.env, CVR_PUSH_REMOTE: 'origin' },
    input: `(delete) ${'0'.repeat(40)} refs/heads/old ${'1'.repeat(40)}\ninvalid\n`,
    encoding: 'utf8',
  })
  assert.notEqual(result.status, 0)
  assert.match(result.stderr, /Invalid pre-push/)
})

test('combine relevant updates only at the checked-out commit', () => {
  const docs = { commit: 'other', paths: ['README.md'] }
  const desktop = { commit: 'head', paths: ['src-tauri/src/utils/server.rs'] }
  const frontend = { commit: 'head', paths: ['src/page.tsx'] }
  assert.deepEqual(
    pushChecks([docs, desktop, frontend, desktop], 'head', ['notes.md']),
    { rust: desktop.paths, contract: true, frontend: true },
  )
  for (const update of [
    desktop,
    frontend,
    { commit: 'head', paths: ['crates/foo/data'] },
  ]) {
    assert.throws(() => pushChecks([docs, update], 'other', []), /Check out/)
  }
})

test('reject pending inputs only for checks that will run', () => {
  const check = (path, pending) =>
    pushChecks([{ commit: 'head', paths: [path] }], 'head', [pending])
  assert.throws(() => check('src/main.ts', 'src/page.tsx'), /src\/page.tsx/)
  assert.throws(
    () => check('src-tauri/src/lib.rs', 'src/services/bindings.ts'),
    /bindings.ts/,
  )
  assert.throws(
    () => check('crates/foo/data', 'crates/foo/src/new.rs'),
    /new.rs/,
  )
  assert.throws(
    () => check('src/services/bindings.ts', '.cargo/config.toml'),
    /config.toml/,
  )
  assert.throws(() => check('src/main.ts', 'scripts/tool.mjs'), /tool.mjs/)
  for (const makefile of [
    'Makefile.toml',
    'makefiles/frontend.toml',
    'makefiles/hooks.toml',
  ]) {
    assert.throws(
      () => check('src/main.ts', makefile),
      /Validation input/,
      makefile,
    )
  }
  assert.equal(check('src/main.ts', 'crates/foo/data').frontend, true)
  assert.equal(check('src/main.ts', 'docs/guide.md').frontend, true)
  assert.equal(check('src-tauri/src/lib.rs', 'src/page.tsx').frontend, false)
  assert.equal(check('crates/.internal/lib.rs', 'notes.md').contract, true)
  assert.equal(check('README.md', 'Cargo.toml').contract, false)
})
