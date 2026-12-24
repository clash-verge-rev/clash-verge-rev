import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { mkdtempSync, rmSync, unlinkSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test } from 'node:test'
import { fileURLToPath } from 'node:url'
import { inspectUpdate, updateVersion, verifySetup } from './gh-aw-renovate.mjs'

const path = '.github/workflows/copilot-setup-steps.yml'
const before = `      - name: Install gh-aw extension
        uses: github/gh-aw-actions/setup-cli@${'a'.repeat(40)} # v1.5.6
        with:
          version: v1.5.6
`
const after = before
  .replace('a'.repeat(40), 'b'.repeat(40))
  .replace('# v1.5.6', '# v1.5.7')

test('extracts the Renovate action update and synchronizes the CLI version', () => {
  assert.deepEqual(inspectUpdate([path], before, after), {
    sha: 'b'.repeat(40),
    version: 'v1.5.7',
  })
  const updated = updateVersion(after, 'v1.5.7')
  assert.match(updated, /version: v1\.5\.7/)
  assert.doesNotThrow(() => verifySetup(updated, 'v1.5.7', 'b'.repeat(40)))
})

test('rejects additional changes and malformed action pins', () => {
  assert.throws(() => inspectUpdate([path, 'other'], before, after))
  assert.throws(() => inspectUpdate([path], before, `${after}extra\n`))
  assert.throws(() =>
    inspectUpdate([path], before, after.replace('# v1.5.7', '# latest')),
  )
  assert.throws(() =>
    updateVersion(
      after.replace('version: v1.5.6', 'version: latest'),
      'v1.5.7',
    ),
  )
  assert.throws(() => verifySetup(after, 'v1.5.7', 'b'.repeat(40)))
  assert.throws(() =>
    verifySetup(updateVersion(after, 'v1.5.7'), 'v1.5.7', 'c'.repeat(40)),
  )
})

test('creates an optimistic signed-commit payload for additions and deletions', () => {
  const dir = mkdtempSync(join(tmpdir(), 'gh-aw-renovate-test-'))
  const git = (...args) =>
    execFileSync('git', args, { cwd: dir, encoding: 'utf8' })
  try {
    git('init', '--quiet')
    writeFileSync(join(dir, 'old'), 'old')
    git('add', 'old')
    git('-c', 'commit.gpgsign=false', 'commit', '--quiet', '-m', 'initial')
    const head = git('rev-parse', 'HEAD').trim()
    unlinkSync(join(dir, 'old'))
    writeFileSync(join(dir, 'new'), 'new content')
    git('add', '-A')
    const output = execFileSync(
      process.execPath,
      [
        fileURLToPath(new URL('./gh-aw-renovate.mjs', import.meta.url)),
        'commit-payload',
        'renovate/gh-aw',
        head,
      ],
      {
        cwd: dir,
        encoding: 'utf8',
        env: { ...process.env, GITHUB_REPOSITORY: 'owner/repo' },
      },
    )
    const input = JSON.parse(output).variables.input
    assert.equal(input.expectedHeadOid, head)
    assert.deepEqual(input.branch, {
      repositoryNameWithOwner: 'owner/repo',
      branchName: 'renovate/gh-aw',
    })
    assert.deepEqual(input.fileChanges, {
      additions: [
        {
          path: 'new',
          contents: Buffer.from('new content').toString('base64'),
        },
      ],
      deletions: [{ path: 'old' }],
    })
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
})
