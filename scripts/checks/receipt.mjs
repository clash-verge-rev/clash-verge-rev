import { execFileSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import {
  existsSync,
  lstatSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from 'node:fs'
import { homedir } from 'node:os'
import { delimiter, dirname, join } from 'node:path'

const command = (program, ...args) =>
  execFileSync(program, args, {
    encoding: 'utf8',
    maxBuffer: 64 << 20,
  }).trimEnd()

// Invocation metadata differs between the interactive shell and pre-push.
const invocation = new Set([
  'PATH',
  'MANPATH',
  'OLDPWD',
  'SHLVL',
  '_',
  'GIT_EXEC_PATH',
  'GIT_PREFIX',
  'CVR_PUSH_REMOTE',
  'CARGO_MAKE_TASK',
  'CARGO_MAKE_TASK_ARGS',
  'CARGO_MAKE_CURRENT_TASK_INITIAL_MAKEFILE',
  'CARGO_MAKE_CURRENT_TASK_NAME',
])

function fingerprint(tasks) {
  if (
    process.env.RUSTC_WRAPPER ||
    process.env.RUSTC_WORKSPACE_WRAPPER ||
    process.env.CLIPPY_CONF_DIR
  )
    return null
  const hash = createHash('sha256')
  const add = (value) => hash.update(JSON.stringify(value)).update('\0')
  add([tasks, process.cwd(), process.platform, process.arch, process.version])
  // Git and run.sh prepend their own executable directories inside hooks.
  const search = (process.env.PATH ?? '').split(delimiter)
  if (process.env.CVR_PUSH_REMOTE) {
    if (search[0] === 'node_modules/.bin') search.shift()
    if (search[0] === process.env.GIT_EXEC_PATH) search.shift()
  }
  add(search)
  for (const tool of ['rustc', 'cargo', 'rustfmt', 'clippy-driver'])
    add(command(tool, '--version', '--verbose'))
  for (const key of Object.keys(process.env).sort())
    if (!invocation.has(key)) add([key, process.env[key]])

  // Hash working bytes, not the index: validation can precede staging.
  const files = new Set()
  for (const args of [
    ['--exclude-standard'],
    ['--', '.cargo', 'crates', 'src-tauri'],
  ]) {
    const paths = command('git', 'ls-files', '-coz', ...args)
    for (const path of paths.split('\0')) if (path) files.add(path)
  }
  const configs = [process.env.CARGO_HOME || join(homedir(), '.cargo')]
  for (let dir = process.cwd(); ; dir = dirname(dir)) {
    configs.push(join(dir, '.cargo'))
    for (const name of [
      '.clippy.toml',
      'clippy.toml',
      '.rustfmt.toml',
      'rustfmt.toml',
    ]) {
      const path = join(dir, name)
      if (existsSync(path)) files.add(path)
    }
    if (dir === dirname(dir)) break
  }
  for (const dir of configs)
    for (const name of ['config', 'config.toml']) {
      const path = join(dir, name)
      if (!existsSync(path)) continue
      // Cargo can inject settings after Node starts. External rules, includes
      // and escaped TOML keys cannot be fingerprinted from this file alone.
      const config = readFileSync(path, 'utf8')
      if (
        /CLIPPY_CONF_DIR|rustc[-_](workspace[-_])?wrapper|\\u/i.test(config) ||
        /^\s*["']?include["']?\s*=/m.test(config)
      )
        return null
      files.add(path)
    }
  for (const path of [...files].sort()) {
    const stat = lstatSync(path, { throwIfNoEntry: false })
    if (!stat) continue
    if (!stat.isFile()) return null
    if (stat.size > 256 << 20) return null
    const bytes = readFileSync(path)
    add([path, stat.mode, bytes.length])
    hash.update(bytes)
  }
  return hash.digest('hex')
}

// Only a local push may consume a recent, complete run in this checkout.
export function runWithReceipt(tasks, push, run) {
  let path
  let before
  try {
    path = command('git', 'rev-parse', '--git-path', 'cvr-rust-validation')
    before = fingerprint(tasks)
    if (push && before && existsSync(path)) {
      const age = Date.now() - lstatSync(path).mtimeMs
      if (
        age >= 0 &&
        age < 60 * 60 * 1000 &&
        readFileSync(path, 'utf8') === before
      ) {
        console.log(
          'Reusing successful local Rust validation for identical inputs and tasks',
        )
        return
      }
    }
    rmSync(path, { force: true })
  } catch (error) {
    console.warn(`Rust validation reuse unavailable: ${error.message}`)
    before = null
  }
  run()
  if (!before) return
  try {
    if (fingerprint(tasks) === before)
      writeFileSync(path, before, { flag: 'wx' })
  } catch (error) {
    console.warn(`Rust validation result not saved: ${error.message}`)
  }
}
