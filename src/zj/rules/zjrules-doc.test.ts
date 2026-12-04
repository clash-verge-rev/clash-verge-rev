// ZJ 定制：ZJ 规则文件读写的测试（重点：注释保留、分组、旧格式兼容）
import { describe, expect, it, vi } from 'vitest'

vi.mock('@tauri-apps/api/core', () => ({ invoke: vi.fn() }))
vi.mock('@/services/cmds', () => ({ enhanceProfiles: vi.fn() }))

const {
  addRuleGroup,
  applyLayout,
  deleteRuleGroup,
  insertRule,
  layoutOf,
  moveRule,
  newZjId,
  parseZjRules,
  processChoicesOf,
  removeRule,
  resolveRuleGroup,
  serializeZjRules,
  updateRule,
  updateRuleGroup,
  UNGROUPED_ID,
} = await import('./zjrules-doc')

const LEGACY = `# 我的进程规则
rules:
  # Telegram 走直连
  - value: Telegram # 行尾注释
    policy: DIRECT
  # ssh
  - value: /usr/bin/ssh
    policy: REJECT
`

describe('zjrules-doc', () => {
  it('reads legacy file as ungrouped process rules', () => {
    const { model } = parseZjRules(LEGACY)
    expect(model.groups).toHaveLength(0)
    expect(model.ungrouped.map((r) => [r.type, r.value, r.policy])).toEqual([
      ['PROCESS-NAME', 'Telegram', 'DIRECT'],
      ['PROCESS-NAME', '/usr/bin/ssh', 'REJECT'],
    ])
  })

  it('keeps comments when moving rules into a new group', () => {
    const state = parseZjRules(LEGACY)
    let model = state.model
    const telegram = model.ungrouped[0]
    const created = addRuleGroup(model, 'Apple')
    model = updateRule(created.model, { ...telegram, policy: 'Proxy' }, created.id)
    model = insertRule(
      model,
      created.id,
      {
        id: newZjId(),
        type: 'DOMAIN-SUFFIX',
        value: 'apple.com',
        policy: '代理',
        comment: '苹果',
        enabled: true,
        noResolve: false,
      },
      false,
    )
    const text = serializeZjRules({ doc: state.doc, model })
    expect(text).toContain('# 我的进程规则')
    expect(text).toContain('# Telegram 走直连')
    expect(text).toContain('# 行尾注释')
    expect(text).toContain('# ssh')
    // 旧条目没写 type，保持不写
    const again = parseZjRules(text).model
    expect(again.groups[0].name).toBe('Apple')
    expect(again.groups[0].rules.map((r) => r.value)).toEqual([
      'Telegram',
      'apple.com',
    ])
    expect(again.groups[0].rules[0].policy).toBe('Proxy')
    expect(again.groups[0].rules[1].comment).toBe('苹果')
    expect(again.ungrouped.map((r) => r.value)).toEqual(['/usr/bin/ssh'])
    // “Telegram 走直连”的注释跟着规则一起搬进了分组
    expect(text.indexOf('# Telegram 走直连')).toBeGreaterThan(text.indexOf('name: Apple'))
  })

  it('writes enabled/no-resolve only when needed and round-trips', () => {
    const state = parseZjRules('')
    const r = resolveRuleGroup(state.model, 'Google')
    let model = insertRule(
      r.model,
      r.id,
      {
        id: newZjId(),
        type: 'IP-CIDR',
        value: '8.8.8.8/32',
        policy: 'DIRECT',
        comment: '',
        enabled: false,
        noResolve: true,
      },
      true,
    )
    model = insertRule(
      model,
      UNGROUPED_ID,
      {
        id: newZjId(),
        type: 'DOMAIN',
        value: 'a.com',
        policy: 'DIRECT',
        comment: '',
        enabled: true,
        noResolve: true,
      },
      true,
    )
    const text = serializeZjRules({ doc: state.doc, model })
    expect(text).toContain('# ZJ 规则')
    expect(text).toContain('enabled: false')
    expect(text).toContain('no-resolve: true')
    const again = parseZjRules(text).model
    expect(again.groups[0].rules[0]).toMatchObject({ enabled: false, noResolve: true })
    expect(again.ungrouped[0]).toMatchObject({ type: 'DOMAIN', noResolve: false })
  })

  it('moves, removes, deletes groups', () => {
    const { model } = parseZjRules(
      'groups:\n  - name: A\n    rules:\n      - {type: DOMAIN, value: a, policy: DIRECT}\n      - {type: DOMAIN, value: b, policy: DIRECT}\n',
    )
    const [a, b] = model.groups[0].rules
    const moved = moveRule(model, b.id, -1)
    expect(moved.groups[0].rules.map((x) => x.value)).toEqual(['b', 'a'])
    expect(removeRule(moved, a.id).groups[0].rules).toHaveLength(1)
    const kept = deleteRuleGroup(model, model.groups[0].id, true)
    expect(kept.groups).toHaveLength(0)
    expect(kept.ungrouped.map((x) => x.value)).toEqual(['a', 'b'])
    expect(deleteRuleGroup(model, model.groups[0].id, false).ungrouped).toHaveLength(0)
  })

  it('derives process choices', () => {
    expect(processChoicesOf('/Applications/ChatGPT.app/Contents/MacOS/ChatGPT')).toEqual({
      name: 'ChatGPT',
      path: '/Applications/ChatGPT.app/Contents/MacOS/ChatGPT',
      bundle: '/Applications/ChatGPT.app/',
    })
    expect(processChoicesOf('/Applications/Safari.app/').name).toBe('Safari')
  })

  it('rewrites folded long values as one line and keeps trailing comments', () => {
    const long =
      '/Applications/Grok Bot.app/Contents/Frameworks/Grok Bot Helper.app/Contents/MacOS/Grok Bot Helper'
    const text = `rules:\n  - value: >-\n      ${long}\n    policy: Melody # 我的策略\n`
    const state = parseZjRules(text)
    expect(state.model.ungrouped[0].value).toBe(long)
    const out = serializeZjRules(state)
    expect(out).not.toContain('>-')
    expect(out).toContain(`value: ${long}\n`)
    expect(out).toContain('policy: Melody # 我的策略')
  })

  it('reads legacy sections: key and renames it to groups: in place on save', () => {
    const text = `# 顶部注释
# sections 上面的注释
sections:
  # Apple 组上面的注释
  - name: Apple
    rules:
      - {type: DOMAIN, value: apple.com, policy: DIRECT} # 苹果
rules:
  - {type: DOMAIN, value: x.com, policy: DIRECT}
`
    const state = parseZjRules(text)
    expect(state.model.groups.map((g) => g.name)).toEqual(['Apple'])
    const out = serializeZjRules(state)
    expect(out).not.toContain('sections:')
    expect(out).toContain('# sections 上面的注释\ngroups:\n  # Apple 组上面的注释\n  - name: Apple')
    expect(out).toContain('# 苹果')
    // 位置不变：groups 仍在 rules 前面
    expect(out.indexOf('groups:')).toBeLessThan(out.indexOf('\nrules:'))
    expect(parseZjRules(out).model.groups[0].rules[0].value).toBe('apple.com')
  })

  it('merges sections and groups when both exist (sections first)', () => {
    const text =
      'sections:\n  - name: Old\n    rules: []\ngroups:\n  - name: New # 新组\n    rules: []\n'
    const state = parseZjRules(text)
    expect(state.model.groups.map((g) => g.name)).toEqual(['Old', 'New'])
    const out = serializeZjRules(state)
    expect(out).not.toContain('sections:')
    expect(out.match(/groups:/g)).toHaveLength(1)
    expect(out).toContain('# 新组')
    expect(parseZjRules(out).model.groups.map((g) => g.name)).toEqual(['Old', 'New'])
  })

  it('round-trips group comment, placed after name, omitted when empty', () => {
    const state = parseZjRules('groups:\n  - name: A\n    rules:\n      - {type: DOMAIN, value: a, policy: DIRECT}\n')
    expect(state.model.groups[0].comment).toBe('')
    const id = state.model.groups[0].id
    let model = updateRuleGroup(state.model, id, { name: 'Apple', comment: '苹果全家' })
    let out = serializeZjRules({ doc: state.doc, model })
    expect(out).toContain('- name: Apple\n    comment: 苹果全家\n    rules:')
    const again = parseZjRules(out)
    expect(again.model.groups[0]).toMatchObject({ name: 'Apple', comment: '苹果全家' })
    model = updateRuleGroup(again.model, again.model.groups[0].id, { name: 'Apple', comment: '' })
    out = serializeZjRules({ doc: again.doc, model })
    expect(out).not.toContain('comment:')
    const created = addRuleGroup(parseZjRules('').model, 'G', '谷歌')
    const fresh = parseZjRules('')
    out = serializeZjRules({ doc: fresh.doc, model: created.model })
    expect(parseZjRules(out).model.groups[0]).toMatchObject({ name: 'G', comment: '谷歌' })
  })

  it('drag layout moves rules across groups and reorders groups keeping comments', () => {
    const text = `groups:
  # A 组注释
  - name: A
    rules:
      # a1 注释
      - {type: DOMAIN, value: a1, policy: DIRECT} # a1 行尾
      - {type: DOMAIN, value: a2, policy: DIRECT}
  # B 组注释
  - name: B
    comment: 第二组
    rules: []
rules:
  # u1 注释
  - {type: DOMAIN, value: u1, policy: DIRECT}
`
    const state = parseZjRules(text)
    const [a, b] = state.model.groups
    const [a1, a2] = a.rules
    const u1 = state.model.ungrouped[0]
    const layout = layoutOf(state.model)
    // a1 拖进空的 B 组；u1 拖到 A 组最前；B 组拖到 A 组前面
    const model = applyLayout(state.model, {
      order: [b.id, a.id],
      buckets: { [a.id]: [u1.id, a2.id], [b.id]: [a1.id], [UNGROUPED_ID]: [] },
    })
    expect(layout.order).toEqual([a.id, b.id])
    expect(model.groups.map((g) => g.name)).toEqual(['B', 'A'])
    expect(model.groups[0].rules.map((r) => r.value)).toEqual(['a1'])
    expect(model.groups[1].rules.map((r) => r.value)).toEqual(['u1', 'a2'])
    expect(model.ungrouped).toHaveLength(0)
    const out = serializeZjRules({ doc: state.doc, model })
    const again = parseZjRules(out).model
    expect(again.groups.map((g) => [g.name, g.comment])).toEqual([['B', '第二组'], ['A', '']])
    expect(again.groups[0].rules.map((r) => r.value)).toEqual(['a1'])
    expect(again.groups[1].rules.map((r) => r.value)).toEqual(['u1', 'a2'])
    for (const c of ['# A 组注释', '# B 组注释', '# a1 注释', '# a1 行尾', '# u1 注释'])
      expect(out).toContain(c)
    // 注释跟着节点走
    expect(out.indexOf('# B 组注释')).toBeLessThan(out.indexOf('# A 组注释'))
    expect(out.indexOf('# a1 注释')).toBeLessThan(out.indexOf('# A 组注释'))
    expect(out.indexOf('# u1 注释')).toBeGreaterThan(out.indexOf('name: A'))
  })

  it('applyLayout never drops rules missing from the layout', () => {
    const { model } = parseZjRules(
      'groups:\n  - name: A\n    rules:\n      - {type: DOMAIN, value: a, policy: DIRECT}\nrules:\n  - {type: DOMAIN, value: u, policy: DIRECT}\n',
    )
    const next = applyLayout(model, { order: [], buckets: {} })
    expect(next.groups[0].rules.map((r) => r.value)).toEqual(['a'])
    expect(next.ungrouped.map((r) => r.value)).toEqual(['u'])
  })

  it('rejects broken yaml', () => {
    expect(() => parseZjRules('rules: [\n')).toThrow()
    expect(() => parseZjRules('- a\n- b\n')).toThrow()
  })
})
