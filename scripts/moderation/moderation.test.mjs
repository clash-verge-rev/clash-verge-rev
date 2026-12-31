import assert from 'node:assert/strict'
import test from 'node:test'
import { batch, decide, digest, screen, verdicts, external } from './screen.mjs'

const minute = 60000
const now = Date.UTC(2026, 11, 30)
const post = (id, minutes, body = `update ${id}`) => ({
  id,
  time: now + minutes * minute,
  created: now + minutes * minute,
  body,
  login: 'reader',
  issue: 1,
  comment: true,
  access: 'read',
})
const text =
  'I finished my investigation and will now repeat this same very long report in every issue. '.repeat(
    3,
  )
const original = post('a', 0, text)
const copy = { ...post('b', 1440, text), issue: 2 }

test('never re-fold a comment restored during classification', async () => {
  const { apply } = await import('./run.mjs')
  const hidden = { ...copy, hidden: true, original }
  assert.equal(
    await apply(
      hidden,
      'duplicate',
      async (x) => ({ ...x, hidden: false }),
      assert.fail,
    ),
    'skip',
  )
})

test('edits to historical originals do not become automatic duplicates', () => {
  const old = { ...copy, created: now - 10 * 86400000 }
  assert.equal(decide(old, original, 'duplicate'), 'review')
})

test('fenced code and quoted evidence alone cannot qualify as prose', () => {
  for (const body of [`~~~log\n${text}\n~~~`, `   > ${text}`, `    ${text}`]) {
    assert.equal(
      decide({ ...copy, body }, { ...original, body }, 'duplicate'),
      'review',
    )
  }
})

test('shorter and inline fences do not end longer Markdown code blocks', () => {
  for (const body of [
    `~~~~log\n~~~\n${text}\n~~~~`,
    `\`\`\`\`\ninline \`\`\`\`\n${text}\n\`\`\`\`\``,
  ]) {
    assert.equal(
      decide({ ...copy, body }, { ...original, body }, 'duplicate'),
      'review',
    )
  }
})

test('dry runs never expose links', async () => {
  const { reviewLink } = await import('./run.mjs')
  assert.equal(reviewLink(copy, 'review', false), null)
  assert.match(reviewLink(copy, 'restore-manually', true), /issues\/2/)
})

test('uses rolling windows across batches, never mixing authors', () => {
  const history = [post('a', 0), post('b', 5)]
  assert.ok(screen(post('c', 30), history).includes('burst'))
  assert.ok(!screen(post('c', 31), history).includes('burst'))
  assert.ok(screen(post('c', 240), history).includes('series'))
  assert.ok(!screen(post('c', 241), history).includes('series'))
  assert.deepEqual(screen({ ...post('c', 20), login: 'other' }, history), [])
  assert.ok(screen(copy, [original]).includes('duplicate'))
  assert.ok(
    !screen({ ...copy, time: copy.time + minute }, [original]).includes(
      'duplicate',
    ),
  )
})

test('exempts only trusted identities and skips unknown permissions and PRs', () => {
  for (const access of ['write', 'maintain', 'admin', undefined])
    assert.equal(external({ ...copy, access }), false)
  for (const association of ['OWNER', 'MEMBER'])
    assert.equal(external({ ...copy, association }), false)
  assert.equal(external({ ...copy, login: 'renovate[bot]' }), false)
  assert.equal(external({ ...copy, pr: true }), false)
  assert.equal(external({ ...copy, login: 'other[bot]' }), true)
})

test('overlap, cosmetics, initial boundary and carried candidates', () => {
  const state = { start: now, seen: {} }
  const items = [
    original,
    copy,
    { ...copy, id: 'c', issue: 3, time: copy.time + minute },
  ]
  const first = batch(items, state, 1)
  assert.deepEqual(
    first.queue.map((x) => x.id),
    ['b'],
  )
  const next = batch(items, first.state, 1)
  assert.deepEqual(
    next.queue.map((x) => x.id),
    ['c'],
  )
  assert.equal(batch(items, next.state, 1).queue.length, 0)
  assert.equal(digest(copy), digest({ ...copy, body: `\n${text.trim()}  ` }))
  assert.notEqual(
    digest(copy),
    digest({ ...copy, body: `${text}New evidence` }),
  )
  assert.equal(
    batch(items, { start: now + 2 * 86400000, seen: {} }, 1).queue.length,
    0,
  )
})

test('old context expires and stale edits cannot be acted upon', async () => {
  const { apply } = await import('./run.mjs')
  const edited = { ...copy, body: 'corrected' }
  const { queue } = batch([post('z', -9000), original, copy], {
    start: now,
    seen: {},
  })
  assert.deepEqual(
    queue[0].context.map((x) => x.id),
    ['a'],
  )
  let writes = 0
  const write = () => writes++
  assert.equal(
    await apply(queue[0], 'duplicate', async () => edited, write),
    'skip',
  )
  assert.equal(writes, 0)
  assert.equal(
    await apply(queue[0], 'duplicate', async (x) => x, write),
    'minimize',
  )
  assert.equal(writes, 1)
})

test('only confirmed unchanged duplicate comments can be minimized; recovery stays manual', () => {
  assert.equal(decide(copy, original, 'duplicate'), 'minimize')
  for (const changed of [
    { access: 'admin' },
    { body: `${text} correction`, closed: true },
    { comment: false },
    { hidden: true },
    { issue: 1 },
  ]) {
    assert.notEqual(
      decide({ ...copy, ...changed }, original, 'duplicate'),
      'minimize',
    )
  }
  assert.equal(
    decide({ ...copy, hidden: true }, original, 'keep'),
    'restore-manually',
  )
  assert.equal(decide(copy, null, 'duplicate'), 'review')
  assert.equal(decide(copy, original, 'keep'), 'keep')
  assert.throws(() => verdicts('["duplicate","keep"]', 1))
  assert.throws(() => verdicts('[{"id":"a","action":"minimize"}]', 1))
})
