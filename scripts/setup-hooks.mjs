import { execFileSync } from 'node:child_process'
import { existsSync, readdirSync } from 'node:fs'

function git(...args) {
  const output = execFileSync('git', args, { encoding: 'utf8', stdio: 'pipe' })
  return output.replace(/\n$/, '')
}

function setupHooks() {
  if (process.env.CI || !existsSync('.git')) return

  try {
    const path = git('config', '--show-scope', '--get', 'core.hooksPath')
    if (path !== 'local\t.husky/_' && path !== 'local\t.husky') return
  } catch (error) {
    if (error.status !== 1) throw error
    const hooks = git('rev-parse', '--git-path', 'hooks')
    if (
      existsSync(hooks) &&
      readdirSync(hooks).some((name) => !name.endsWith('.sample'))
    ) {
      console.warn(`Keeping existing Git hooks in ${hooks}`)
      return
    }
  }

  git('config', '--local', 'core.hooksPath', '.githooks')
}

try {
  setupHooks()
} catch (error) {
  console.warn('Failed to set up Git hooks:', error.message)
}
