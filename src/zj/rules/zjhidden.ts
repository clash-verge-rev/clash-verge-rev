import type { YAMLMap } from 'yaml'

import { formatConnectionTraffic } from '@/zj/connection/zjconnection-row-view'
import { normalizeZjFacetHost } from '@/zj/connection/zjconnection-sidebar-model'
// ZJ 定制：连接显示过滤；只匹配实际命中的规则身份，不修改核心规则，也不关闭连接。

import { isLogicRuleType, translateLogicToMihomo } from './zj-logic-rule'
import { isIP } from './zj-rule-utils'
import type { ZjRuleItem, ZjRulesModel } from './zjrules-doc'

export type ZjHiddenKind = 'host' | 'rule' | 'process'

export interface ZjHiddenEntry {
  id: string
  value?: string
  type?: string
  group?: string
  custom?: string
  host?: string
  process?: string
  node?: YAMLMap
}
export const normalizedRuleType = (type: string) => type.replace(/[-_]/g, '').toLowerCase()
const globRegex = (value: string) => [...value].map((c) =>
  c === '*' ? '.*' : c === '?' ? '.' : '\\.+()|[]{}^$'.includes(c) ? `\\${c}` : c,
).join('')

/** 和 Rust to_mihomo_rule/glob_to_regex/translate_logic_expr 同步（Surge 进程语法 + 逻辑规则）。 */
export const runtimeRuleIdentity = (rule: Pick<ZjRuleItem, 'type' | 'value'>) => {
  let type = normalizedRuleType(rule.type)
  let value = rule.value.trim()
  if (type === 'processname') {
    const path = value.startsWith('/')
    const bundle = path && value.length > 1 && value.endsWith('/')
    const wildcard = /[*?]/.test(value)
    if (bundle) { type = 'processpathregex'; value = `^${globRegex(value)}` }
    else if (wildcard) { type = path ? 'processpathregex' : 'processnameregex'; value = `^${globRegex(value)}$` }
    else if (path) type = 'processpath'
  } else if (isLogicRuleType(rule.type)) {
    const translated = translateLogicToMihomo(rule.type.trim().toUpperCase() as 'AND' | 'OR' | 'NOT', value)
    if (translated.ok) value = translated.payload
  }
  return { type, value }
}
const sameIdentity = (a: { type: string; value: string }, b: { type: string; value: string }) =>
  a.type === b.type && a.value === b.value
const allRules = (model: ZjRulesModel) => [...model.groups.flatMap((g) => g.rules), ...model.ungrouped]

/** 未写 type 时先找同名分组，再找所有 value 相同的规则；显式 group 无歧义。 */
export const hiddenGroupName = (entry: ZjHiddenEntry, model: ZjRulesModel) =>
  entry.group !== undefined ? entry.group : entry.type === undefined && entry.custom === undefined &&
    entry.host === undefined && entry.process === undefined &&
    model.groups.some((g) => g.name === entry.value) ? entry.value : undefined

export const groupIsHidden = (model: ZjRulesModel, name: string) =>
  (model.hidden ?? []).some((h) => hiddenGroupName(h, model) === name)

export const entryMatchesRule = (entry: ZjHiddenEntry, rule: ZjRuleItem, model: ZjRulesModel) => {
  if (entry.custom !== undefined || entry.host !== undefined || entry.process !== undefined) return false
  const groupName = hiddenGroupName(entry, model)
  if (groupName !== undefined) return model.groups.some((g) => g.name === groupName &&
    g.rules.some((r) => sameIdentity(runtimeRuleIdentity(r), runtimeRuleIdentity(rule))))
  if (entry.value === undefined) return false
  if (entry.type) return sameIdentity(runtimeRuleIdentity({ type: entry.type, value: entry.value }), runtimeRuleIdentity(rule))
  return !!entry.value && entry.value === rule.value
}
export const ruleHiddenInfo = (model: ZjRulesModel, rule: ZjRuleItem) => {
  const refs = (model.hidden ?? []).filter((h) => entryMatchesRule(h, rule, model))
  return { hidden: refs.length > 0, inherited: refs.some((h) => hiddenGroupName(h, model) !== undefined) }
}
export const toggleHiddenRule = (model: ZjRulesModel, rule: ZjRuleItem, hide: boolean): ZjRulesModel => {
  const hidden = model.hidden ?? []
  if (hide) {
    if (ruleHiddenInfo(model, rule).hidden) return model
    return { ...model, hidden: [...hidden, { id: `hidden-${rule.id}`, type: rule.type, value: rule.value }] }
  }
  // 分组隐藏不能被单条覆盖；取消分组隐藏请用组头按钮。
  return { ...model, hidden: hidden.filter((h) => hiddenGroupName(h, model) !== undefined || !entryMatchesRule(h, rule, model)) }
}
export const toggleHiddenGroup = (model: ZjRulesModel, name: string): ZjRulesModel => ({
  ...model,
  hidden: groupIsHidden(model, name)
    ? (model.hidden ?? []).filter((h) => hiddenGroupName(h, model) !== name)
    : [...(model.hidden ?? []), { id: `hidden-group-${name}`, group: name }],
})
export const renameHiddenGroup = (model: ZjRulesModel, oldName: string, name: string) =>
  (model.hidden ?? []).map((h) => hiddenGroupName(h, model) === oldName
    ? { ...h, ...(h.group !== undefined ? { group: name } : { value: name }) } : h)
export const renameHiddenRule = (model: ZjRulesModel, old: ZjRuleItem, next: ZjRuleItem) =>
  (model.hidden ?? []).map((h) => hiddenGroupName(h, model) === undefined && entryMatchesRule(h, old, model)
    ? { ...h, type: next.type, value: next.value } : h)

/** 右键规则：带 type 的精确规则引用；Match 的空 payload 合法，其它规则缺 payload 不冒险隐藏。 */
export const hiddenEntryForConnection = (c: IConnectionsItem): ZjHiddenEntry | null => {
  if (!c.rule || (!c.rulePayload && normalizedRuleType(c.rule) !== 'match')) return null
  return { id: `hidden-${c.id}`, type: c.rule, value: c.rulePayload ?? '' }
}

/** 右键「新增隐藏项」可选的主机 / 规则 / 进程值；没有值的类型在对话框里禁用。 */
export const connectionHideValues = (c: IConnectionsItem) => ({
  host: normalizeZjFacetHost(
    c.metadata.host || c.metadata.destinationIP || c.metadata.remoteDestination || '',
  ),
  process: c.metadata.process || c.metadata.processPath || '',
  rule: hiddenEntryForConnection(c),
})

const sameText = (left: string | undefined, right: string | undefined) => {
  const a = left?.trim().toLowerCase()
  const b = right?.trim().toLowerCase()
  return !!a && a === b
}
const sameAnyText = (value: string | undefined, candidates: (string | undefined)[]) =>
  candidates.some((candidate) => sameText(value, candidate))

/** 主机按主域名匹配（包含子域名）；IP 只做精确匹配。 */
const sameHost = (value: string | undefined, candidates: (string | undefined)[]) => {
  const target = normalizeZjFacetHost(value ?? '')
  if (!target) return false
  return candidates.some((candidate) => {
    const host = normalizeZjFacetHost(candidate ?? '')
    if (!host) return false
    return host === target || (!isIP(target) && host.endsWith(`.${target}`))
  })
}

export const connectionHidden = (
  model: ZjRulesModel,
  c: IConnectionsItem,
  extraText = '',
) => {
  const identity = { type: normalizedRuleType(c.rule), value: c.rulePayload ?? '' }
  const text = [c.id, ...Object.values(c.metadata), c.rule, c.rulePayload, ...c.chains, c.start,
    c.upload, c.download, formatConnectionTraffic(c.upload), formatConnectionTraffic(c.download),
    `${formatConnectionTraffic(c.curUpload)}/s`, `${formatConnectionTraffic(c.curDownload)}/s`, extraText]
    .join(' ').toLowerCase()
  return (model.hidden ?? []).some((h) => {
    if (h.custom !== undefined) return !!h.custom.trim() && text.includes(h.custom.trim().toLowerCase())
    if (h.host !== undefined)
      return sameHost(h.host, [c.metadata.host, c.metadata.destinationIP, c.metadata.remoteDestination])
    if (h.process !== undefined)
      return sameAnyText(h.process, [c.metadata.process, c.metadata.processPath])
    const groupName = hiddenGroupName(h, model)
    if (groupName !== undefined) return model.groups.some((g) => g.name === groupName &&
      g.rules.some((r) => sameIdentity(runtimeRuleIdentity(r), identity)))
    if (h.value === undefined) return false
    if (h.type) return sameIdentity(runtimeRuleIdentity({ type: h.type, value: h.value }), identity)
    return !!h.value && allRules(model).some((r) => r.value === h.value && sameIdentity(runtimeRuleIdentity(r), identity))
  })
}
