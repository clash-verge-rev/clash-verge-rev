import { describe, expect, it } from 'vitest'

import { ruleHiddenInfo } from './zjhidden'
import { parseZjRules, serializeZjRules, type ZjRuleItem, type ZjRulesModel } from './zjrules-doc'
import { createZjRulesDisplayFilter, zjRulesDisplayView, zjRulesDragDisabled } from './zjrules-filter'

const rule = (id: string, enabled: boolean): ZjRuleItem => ({ id, enabled, type: 'DOMAIN', value: `${id}.example`, policy: 'DIRECT', comment: '', noResolve: false })
const model: ZjRulesModel = {
  groups: [
    { id: 'hg', name: '隐藏组', comment: '分组备注关键词', rules: [rule('he', true), rule('hd', false)] },
    { id: 'vg', name: '普通组', comment: '', rules: [rule('ve', true), rule('vd', false)] },
    { id: 'empty', name: '空组', comment: '', rules: [] },
  ],
  ungrouped: [rule('ue', true), rule('ud', false)],
  hidden: [
    { id: 'hidden-group', group: '隐藏组' },
    { id: 'hidden-he-again', value: 'he.example', type: 'DOMAIN' },
    { id: 'hidden-ud', value: 'ud.example', type: 'DOMAIN' },
  ],
}
const ids = (view: ReturnType<typeof zjRulesDisplayView>) => view.buckets.flatMap((b) => b.visible.map((r) => r.id))

describe('ZJ rules editor temporary display toggles', () => {
  it('defaults to both highlighted on EVERY new editor instance, no persisted state', () => {
    const first = createZjRulesDisplayFilter()
    expect(first).toEqual({ showHidden: true, showEnabled: true })
    first.showHidden = false
    first.showEnabled = false
    expect(createZjRulesDisplayFilter()).toEqual({ showHidden: true, showEnabled: true })
  })
  it.each([
    [true, true, ['he', 'hd', 've', 'vd', 'ue', 'ud'], 0],
    [false, true, ['ve', 'vd', 'ue'], 3],
    [true, false, ['hd', 'vd', 'ud'], 3],
    [false, false, ['vd'], 5],
  ] as const)('showHidden=%s showEnabled=%s uses literal enabled semantics and inherited hidden', (showHidden, showEnabled, expected, omitted) => {
    const view = zjRulesDisplayView(model, { showHidden, showEnabled })
    expect(ids(view)).toEqual(expected)
    expect(view.omitted).toBe(omitted)
    expect(view.shown + view.omitted + view.searchOmitted).toBe(6)
    expect(view.searchOmitted).toBe(0)
    expect(view.buckets.map((b) => b.name)).toEqual(['隐藏组', '普通组', '空组', '未分组'])
    expect(view.buckets[0].rules).toBe(model.groups[0].rules)
    expect(ruleHiddenInfo(model, model.groups[0].rules[1])).toMatchObject({ hidden: true, inherited: true })
    expect(zjRulesDragDisabled(false, { showHidden, showEnabled })).toBe(!showHidden || !showEnabled)
    expect(zjRulesDragDisabled(true, { showHidden, showEnabled })).toBe(true)
  })
  it('counts a rule once when both toggles exclude it, even with explicit and group-hidden references', () => {
    const view = zjRulesDisplayView(model, { showHidden: false, showEnabled: false })
    expect(view.buckets[0].omitted).toBe(2)
    expect(view.buckets[1].omitted).toBe(1)
    expect(view.buckets[2].omitted).toBe(0)
    expect(view.buckets[3].omitted).toBe(2)
    expect(view.omitted).toBe(5)
  })
  it('composes text search, and status-only omitted counts remain independent of search', () => {
    const filter = { showHidden: false, showEnabled: false }
    const matchNone = zjRulesDisplayView(model, filter, (text) => text.includes('no-such-rule'))
    expect(ids(matchNone)).toEqual([])
    expect(matchNone.omitted).toBe(5)
    expect(matchNone.searchOmitted).toBe(1)
    expect(matchNone.buckets).toHaveLength(4) // including empty and ungrouped headers
    const matchDisabled = zjRulesDisplayView(model, filter, (text) => text.includes('vd.example'))
    expect(ids(matchDisabled)).toEqual(['vd'])
    expect(matchDisabled.omitted).toBe(5)
    expect(matchDisabled.searchOmitted).toBe(0)
    const fullSearch = zjRulesDisplayView(model, createZjRulesDisplayFilter(), (text) => text.includes('分组备注关键词'))
    expect(ids(fullSearch)).toEqual(['he', 'hd'])
    expect(fullSearch.omitted).toBe(0)
    expect(fullSearch.searchOmitted).toBe(4)
  })
  it('keeps an empty ungrouped header and never mistakes empty search results for empty YAML groups', () => {
    const view = zjRulesDisplayView({ ...model, ungrouped: [] }, { showHidden: false, showEnabled: false }, () => false)
    expect(view.buckets).toHaveLength(4)
    expect(view.buckets.at(-1)).toMatchObject({ name: '未分组', rules: [], visible: [], omitted: 0 })
    expect(view.buckets[0].rules).toHaveLength(2)
    expect(view.buckets[0].visible).toHaveLength(0)
  })
  it('does not mutate model, YAML nodes, hidden/enable state, or comments across filters/search', () => {
    const state = parseZjRules(`# keep document\nhidden:\n  - group: G # keep hidden\ngroups:\n  - name: G # keep group\n    rules:\n      - type: DOMAIN\n        value: test.example # keep value\n        enabled: false\n        policy: DIRECT\nrules: []\n`)
    const before = serializeZjRules(state)
    const sourceRule = state.model.groups[0].rules[0]
    const sourceNode = sourceRule.node
    const sourceHidden = state.model.hidden
    const visible = zjRulesDisplayView(state.model, createZjRulesDisplayFilter())
    expect(visible.buckets[0].visible[0]).toBe(sourceRule)
    for (const showHidden of [false, true]) {
      for (const showEnabled of [false, true]) zjRulesDisplayView(state.model, { showHidden, showEnabled }, () => false)
    }
    expect(state.model.groups[0].rules[0].node).toBe(sourceNode)
    expect(state.model.hidden).toBe(sourceHidden)
    expect(sourceRule.enabled).toBe(false)
    expect(serializeZjRules(state)).toBe(before)
  })
})
