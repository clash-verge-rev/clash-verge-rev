import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import test from 'node:test'
import { load } from 'js-yaml'

const workflow = (name) =>
  readFileSync(
    new URL(`../../.github/workflows/${name}`, import.meta.url),
    'utf8',
  )
const trigger = load(workflow('pr-ownership-trigger.yml')).jobs.dispatch
  .steps[0].with.script
const review = load(workflow('pr-ai-slop-review.md').split('---')[1])
const execute = (script, ...args) =>
  new Function(
    'github',
    'context',
    'core',
    'require',
    `return (async()=>{${script}})()`,
  )(...args)

function fixture(association = 'NONE', access = 'read') {
  const pr = {
    number: 1,
    author_association: association,
    user: { login: 'reader' },
    head: { sha: 'abc' },
    commits: 1,
  }
  const context = {
    repo: {},
    payload: { pull_request: pr, repository: { default_branch: 'dev' } },
  }
  const commit = {
    sha: 'abc',
    commit: { message: 'docs: update help', verification: { reason: 'valid' } },
    parents: [{}],
  }
  const calls = []
  const github = {
    rest: {
      repos: {
        getCollaboratorPermissionLevel: async () => ({
          data: { permission: access },
        }),
        getCommit: async () => ({
          data: { files: [{ filename: 'runtime.rs', patch: '+start();' }] },
        }),
      },
      pulls: {
        get: async () => ({ data: pr }),
        listCommits: async () => ({ data: [commit] }),
      },
      actions: { createWorkflowDispatch: async () => calls.push('dispatch') },
    },
  }
  return {
    pr,
    github,
    context,
    commit,
    calls,
    core: { setFailed: () => calls.push('fail'), warning: () => {} },
  }
}

test('read-only members keep ownership review without new signature checks', async () => {
  for (const f of [fixture('MEMBER'), fixture('OWNER')]) {
    f.commit.commit.verification.reason = 'unsigned'
    await execute(trigger, f.github, f.context, f.core)
    assert.deepEqual(f.calls, ['dispatch'])
  }
})

test('trusted writers skip dispatch, unsigned external changes fail the trigger', async () => {
  for (const f of [
    fixture('MEMBER', 'write'),
    fixture('OWNER', 'admin'),
    fixture('COLLABORATOR', 'write'),
  ]) {
    await execute(trigger, f.github, f.context, f.core)
    assert.deepEqual(f.calls, [])
  }
  const f = fixture()
  f.commit.commit.verification.reason = 'unsigned'
  await execute(trigger, f.github, f.context, f.core)
  assert.deepEqual(f.calls, ['dispatch', 'fail'])
})

test('long subjects flag incomplete evidence even with full patches', async () => {
  const step = review['pre-agent-steps'].find(
    (x) => x.name === 'Collect commit evidence',
  )
  const f = fixture()
  f.commit.commit.message = 'a'.repeat(241)
  let result
  await execute(step.with.script, f.github, f.context, f.core, () => ({
    readFileSync: () => JSON.stringify({ number: 1, head_sha: 'abc' }),
    writeFileSync: (_, s) => {
      result = JSON.parse(s)
    },
  }))
  assert.equal(result.commits[0].partial, true)
})

test('history exposes mismatches and truncation, exempting trusted manual targets', async () => {
  const step = review['pre-agent-steps'].find(
    (x) => x.name === 'Collect commit evidence',
  )
  assert.ok(step)
  for (const f of [
    fixture(),
    fixture('MEMBER'),
    fixture('COLLABORATOR', 'admin'),
  ]) {
    f.pr.commits = 2
    let result
    const fs = {
      readFileSync: () => JSON.stringify({ number: 1, head_sha: 'abc' }),
      writeFileSync: (_, s) => {
        result = JSON.parse(s)
      },
    }
    await execute(step.with.script, f.github, f.context, f.core, () => fs)
    if (f.pr.author_association === 'NONE') {
      assert.equal(result.truncated, true)
      assert.equal(result.commits[0].subject, 'docs: update help')
      assert.equal(result.commits[0].files[0].patch, '+start();')
    } else assert.equal(result.exempt, true)
    f.pr.head.sha = 'changed'
    await assert.rejects(
      execute(step.with.script, f.github, f.context, f.core, () => fs),
      /head changed/,
    )
  }
})
