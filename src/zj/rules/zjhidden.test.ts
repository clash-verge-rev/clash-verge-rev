// ZJ 定制：隐藏规则语义、Surge 到 mihomo 身份映射和 YAML 节点/注释保留。
import { describe, expect, it, vi } from 'vitest'

import type { ZjRulesModel } from './zjrules-doc'

vi.mock('@tauri-apps/api/core', () => ({ invoke: vi.fn() }))
vi.mock('@/services/cmds', () => ({ enhanceProfiles: vi.fn() }))

const { parseZjRules, serializeZjRules, updateRule, updateRuleGroup, applyLayout, layoutOf } = await import('./zjrules-doc')
const { connectionHidden, hiddenEntryForConnection, runtimeRuleIdentity, toggleHiddenGroup, toggleHiddenRule, ruleHiddenInfo } = await import('./zjhidden')
const conn = (rule: string, rulePayload: string, host = 'example.org'): IConnectionsItem => ({
  id: 'uuid', rule, rulePayload, chains: ['DIRECT'], upload: 0, download: 0, start: '',
  metadata: { host, network: 'tcp', type: 'TUN', sourceIP: '127.0.0.1', sourcePort: '5000', destinationPort: '443', processPath: '/Applications/Foo.app/Contents/MacOS/Foo' },
})
const YAML = `# document
extra: yes # untouched
hidden: # visibility only
  # hidden reference comment
  - group: Apple # group reference
    extra: keep
  - value: example.com # value reference
  - custom: ADVERT # substring
    unknown: 42
  - future: untouched # unknown entry
groups:
  - name: Apple
    rules:
      - value: /Applications/Safari.app/
        policy: DIRECT
rules:
  - type: DOMAIN-SUFFIX
    value: example.com
    policy: DIRECT
`

describe('hidden document and matching', () => {
  it('round trips comments and unknown fields, including entry nodes during reorder', () => {
    const state = parseZjRules(YAML)
    const groupNode = state.model.hidden![0].node
    state.model = applyLayout(state.model, layoutOf(state.model))
    state.model.hidden = [...state.model.hidden!].reverse()
    const out = serializeZjRules(state)
    for (const text of ['# document', '# untouched', '# visibility only', '# hidden reference comment', '# group reference', '# value reference', '# substring', 'unknown: 42', 'extra: keep', 'future: untouched # unknown entry'])
      expect(out).toContain(text)
    expect(state.model.hidden![3].node).toBe(groupNode)
    expect(parseZjRules(out).model.hidden).toHaveLength(4)
  })
  it('matches group members by converted actual rule, not destination', () => {
    const { model } = parseZjRules(YAML)
    expect(connectionHidden(model, conn('ProcessPathRegex', '^/Applications/Safari\\.app/'))).toBe(true)
    expect(connectionHidden(model, conn('DomainSuffix', 'example.com'))).toBe(true)
    expect(connectionHidden(model, conn('Domain', 'example.com'))).toBe(false)
    expect(connectionHidden(model, conn('Match', '', 'example.com'))).toBe(false)
    expect(connectionHidden(model, conn('Match', '', 'x.ADVERT.net'))).toBe(true)
    expect(connectionHidden(model, conn('Match', ''), '已拒绝 17')).toBe(false)
    const m = { ...model, hidden: [{ id: 'custom', custom: '已拒绝' }] }
    expect(connectionHidden(m, conn('Match', ''), '已拒绝 17')).toBe(true)
    expect(connectionHidden({ ...model, hidden: [{ id: 'blank', custom: '  ' }] }, conn('Match', ''))).toBe(false)
  })
  it('group shorthand takes precedence over same-named raw value; typed value is explicit', () => {
    const { model } = parseZjRules('hidden:\n  - value: Apple\ngroups:\n  - name: Apple\n    rules:\n      - {type: DOMAIN, value: apple.com, policy: DIRECT}\nrules:\n  - {type: DOMAIN, value: Apple, policy: DIRECT}\n')
    expect(connectionHidden(model, conn('Domain', 'apple.com'))).toBe(true)
    expect(connectionHidden(model, conn('Domain', 'Apple'))).toBe(false)
    model.hidden![0].type = 'DOMAIN'
    expect(connectionHidden(model, conn('Domain', 'apple.com'))).toBe(false)
    expect(connectionHidden(model, conn('Domain', 'Apple'))).toBe(true)
  })
  it('host matches the main domain with subdomains; process matches name or path', () => {
    const withMeta = (patch: Partial<IConnectionsItem['metadata']>) => ({
      ...conn('Match', ''),
      metadata: { ...conn('Match', '').metadata, ...patch },
    })
    const model = (...hidden: NonNullable<ZjRulesModel['hidden']>) => ({ groups: [], ungrouped: [], hidden })
    const host = model({ id: 'host', host: 'Example.ORG' })
    expect(connectionHidden(host, conn('Match', '', 'example.org'))).toBe(true)
    expect(connectionHidden(host, conn('Match', '', 'api.example.org'))).toBe(true)
    expect(connectionHidden(host, conn('Match', '', 'API.Example.ORG:443'))).toBe(true)
    expect(connectionHidden(host, conn('Match', '', 'sub.example.org'))).toBe(true)
    expect(connectionHidden(host, conn('Match', '', 'notexample.org'))).toBe(false)
    expect(connectionHidden(host, withMeta({ host: '', destinationIP: 'example.org' }))).toBe(true)

    const process = model({ id: 'process', process: 'Foo' })
    expect(connectionHidden(process, withMeta({ process: 'foo' }))).toBe(true)
    expect(connectionHidden(process, withMeta({ process: 'Bar' }))).toBe(false)
    const path = model({ id: 'path', process: '/Applications/Foo.app/Contents/MacOS/Foo' })
    expect(connectionHidden(path, conn('Match', ''))).toBe(true)
    expect(connectionHidden(path, withMeta({ process: 'Foo' }))).toBe(true)
    expect(connectionHidden(path, withMeta({ processPath: '/Applications/Bar.app/Contents/MacOS/Bar' }))).toBe(false)

    const ip = model({ id: 'ip', host: '1.2.3.4' })
    expect(connectionHidden(ip, withMeta({ host: 'example.org', destinationIP: '1.2.3.4' }))).toBe(true)
    expect(connectionHidden(ip, withMeta({ host: 'example.org', destinationIP: '1.2.3.45' }))).toBe(false)
    expect(connectionHidden(ip, withMeta({ host: 'example.org', destinationIP: '5.6.7.8' }))).toBe(false)
  })
  it('host and process entries do not act as rule or group references', () => {
    const { model } = parseZjRules('hidden:\n  - value: Apple\n    host: example.com\ngroups:\n  - name: Apple\n    rules:\n      - {type: DOMAIN, value: apple.com, policy: DIRECT}\n')
    expect(connectionHidden(model, conn('Domain', 'apple.com'))).toBe(false)
    expect(connectionHidden(model, conn('Match', '', 'example.com'))).toBe(true)
  })
  it('keeps host and process keys and comments when saving', () => {
    const state = parseZjRules('hidden:\n  - host: Example.com # host reference\n  - process: Foo.Bar\n')
    expect(state.model.hidden).toMatchObject([{ host: 'Example.com' }, { process: 'Foo.Bar' }])
    const out = serializeZjRules(state)
    expect(out).toContain('host: Example.com # host reference')
    expect(out).toContain('process: Foo.Bar')
  })
  it('right-click identity works for non-ZJ rules and empty Match payload only', () => {
    for (const [rule, payload] of [['DomainSuffix', 'external.com'], ['ProcessPathRegex', '^/Foo\\.app/'], ['Match', '']]) {
      const entry = hiddenEntryForConnection(conn(rule, payload))!
      expect(entry).not.toBeNull()
      const model = { groups: [], ungrouped: [], hidden: [entry] }
      expect(connectionHidden(model, conn(rule, payload))).toBe(true)
      expect(connectionHidden(model, conn('Domain', payload))).toBe(false)
    }
    expect(hiddenEntryForConnection(conn('', 'x'))).toBeNull()
    expect(hiddenEntryForConnection(conn('Domain', ''))).toBeNull()
  })
  it('rule edits and group renames follow hidden references and keep comments', () => {
    const state = parseZjRules(YAML)
    const g = state.model.groups[0]
    let model: ZjRulesModel = updateRuleGroup(state.model, g.id, { name: 'Apple New', comment: '' })
    expect(model.hidden![0].group).toBe('Apple New')
    const rule = model.ungrouped[0]
    model = updateRule(model, { ...rule, value: 'renamed.com' }, '__zj_ungrouped__')
    expect(model.hidden![1]).toMatchObject({ type: 'DOMAIN-SUFFIX', value: 'renamed.com' })
    const out = serializeZjRules({ doc: state.doc, model })
    expect(out).toContain('group: Apple New # group reference')
    expect(out).toContain('value: renamed.com # value reference')
    expect(connectionHidden(model, conn('DomainSuffix', 'renamed.com'))).toBe(true)
    expect(connectionHidden(model, conn('DomainSuffix', 'example.com'))).toBe(false)
  })
  it('group inheritance is explicit and not overridable by a single row', () => {
    const { model } = parseZjRules(YAML)
    const rule = model.groups[0].rules[0]
    expect(ruleHiddenInfo(model, rule)).toEqual({ hidden: true, inherited: true })
    expect(ruleHiddenInfo(toggleHiddenRule(model, rule, false), rule).hidden).toBe(true)
    const shown = toggleHiddenGroup(model, 'Apple')
    expect(ruleHiddenInfo(shown, rule).hidden).toBe(false)
    const hidden = toggleHiddenRule(shown, rule, true)
    expect(ruleHiddenInfo(hidden, rule)).toEqual({ hidden: true, inherited: false })
    expect(ruleHiddenInfo(toggleHiddenRule(hidden, rule, false), rule).hidden).toBe(false)
  })
})

describe('Surge rule conversion matches Rust', () => {
  it.each([
    ['Telegram', 'processname', 'Telegram'],
    ['Tele*?', 'processnameregex', '^Tele.*.$'],
    ['/usr/bin/ssh', 'processpath', '/usr/bin/ssh'],
    ['/Applications/Foo.app/', 'processpathregex', '^/Applications/Foo\\.app/'],
    ['/Applications/*.app/Contents/*', 'processpathregex', '^/Applications/.*\\.app/Contents/.*$'],
  ])('%s', (value, type, payload) => {
    expect(runtimeRuleIdentity({ type: 'PROCESS-NAME', value })).toEqual({ type, value: payload })
  })
})
