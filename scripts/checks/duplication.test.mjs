import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import {
  mkdirSync,
  mkdtempSync,
  readFileSync,
  renameSync,
  rmSync,
  writeFileSync,
} from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'
import { fileURLToPath } from 'node:url'

const runner = fileURLToPath(new URL('./run.mjs', import.meta.url))

test('report new copies regardless of file order, excluding moves and shortening', (t) => {
  const cwd = mkdtempSync(join(tmpdir(), 'duplication-'))
  t.after(() => rmSync(cwd, { recursive: true, force: true }))
  const git = (...args) =>
    execFileSync('git', args, { cwd, encoding: 'utf8' }).trim()
  const scan = (...args) =>
    execFileSync(process.execPath, [runner, 'duplication', ...args], {
      cwd,
      encoding: 'utf8',
      stdio: 'pipe',
    })
  const write = (file, lines = 60) =>
    writeFileSync(
      join(cwd, file),
      Array.from(
        { length: lines },
        (_, i) => `export const value${i} = ${i} * 2\n`,
      ).join(''),
    )
  git('init', '-q')
  write('a.ts')
  write('c.ts')
  git('add', '.')
  const base = git('write-tree')
  assert.match(scan(), /a\.ts:1-/)
  const report = () => scan('--base', base)
  assert.doesNotMatch(report(), /a\.ts:/)
  write('b.ts')
  git('add', 'b.ts')
  assert.match(report(), /b\.ts:1-/)
  rmSync(join(cwd, 'b.ts'))
  renameSync(join(cwd, 'c.ts'), join(cwd, 'd.ts'))
  git('add', '-A')
  assert.doesNotMatch(report(), /d\.ts:/)
  write('a.ts', 18)
  write('d.ts', 18)
  assert.doesNotMatch(report(), /a\.ts:/)
  for (const name of ['a.ts', 'd.ts']) {
    const file = join(cwd, name)
    writeFileSync(
      file,
      readFileSync(file, 'utf8').replace(/^export const value12 = .*\n/m, ''),
    )
  }
  assert.doesNotMatch(report(), /a\.ts:/)
  mkdirSync(join(cwd, 'generated'))
  write('generated/copy.ts')
  git('add', '.')
  assert.doesNotMatch(scan(), /generated/)
  write('one.rs')
  write('two.rs')
  git('add', '.')
  const frontend = scan('--scope', 'frontend')
  assert.match(frontend, /a\.ts:/)
  assert.doesNotMatch(frontend, /\.rs:/)
  const backend = scan('--scope', 'backend', '--base', base)
  assert.match(backend, /one\.rs:/)
  assert.doesNotMatch(backend, /\.ts:/)
  assert.throws(() => scan('--scope', 'other'), /Unknown duplication scope/)
  const writeFunction = (name) =>
    writeFileSync(
      join(cwd, `${name}.ts`),
      `export function ${name}(${name}Value: number) {
${Array.from({ length: 12 }, (_, i) => `  ${name}Value += ${i} * ${name}Value`).join('\n')}
  return ${name}Value
}\n`,
    )
  writeFunction('first')
  git('add', 'first.ts')
  const beforeCopy = git('write-tree')
  writeFunction('second')
  git('add', 'second.ts')
  const structural = scan('--base', beforeCopy)
  assert.match(structural, /first\.ts:1-.*\(AST 1\.00\)/)
  assert.match(structural, /second\.ts:1-.*\(AST 1\.00\)/)
  assert.doesNotMatch(scan('--base', git('write-tree')), /second\.ts:/)
  if (process.platform !== 'win32') {
    const shortened = git('write-tree')
    write('quoted"name\v.ts')
    git('add', '.')
    assert.match(scan('--base', shortened), /quoted"name\v\.ts:/)
  }
  writeFileSync(join(cwd, '.jscpd.json'), '{"threshold": 1}')
  assert.throws(() => scan(), /jscpd failed \(1\)/)
})
