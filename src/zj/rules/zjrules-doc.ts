// ZJ 定制：ZJ 规则文件（profiles/zj-rules.yaml）的读写
// 用 yaml 的 Document API 读写，文件里的 # 注释在保存后会保留。
// eslint-disable-next-line no-restricted-imports -- ZJ 自有命令没有生成到 bindings 里，直接调用
import { invoke } from '@tauri-apps/api/core'
import {
  type Document,
  isMap,
  isScalar,
  isSeq,
  parseDocument,
  type YAMLMap,
  type YAMLSeq,
} from 'yaml'

import { enhanceProfiles } from '@/services/cmds'
import { isValidIpCidr } from '@/utils/network'
import { getZjSetting, initZjSettings, setZjSetting } from '@/zj/settings/zj-settings'

import { isLogicRuleType, validateLogicRuleValue } from './zj-logic-rule'
import { renameHiddenGroup, renameHiddenRule, type ZjHiddenEntry } from './zjhidden'

export const UNGROUPED_ID = '__zj_ungrouped__'
export const UNGROUPED_LABEL = '未分组'
export const DEFAULT_RULE_TYPE = 'PROCESS-NAME'

export interface ZjRuleTypeInfo {
  name: string
  example: string
  label: string
  noResolve?: boolean
}

/** 和 Rust 端 SIMPLE_TYPES + LOGIC_TYPES 保持一致 */
export const ZJ_RULE_TYPES: ZjRuleTypeInfo[] = [
  { name: 'DOMAIN-SUFFIX', example: 'apple.com', label: '域名后缀' },
  { name: 'DOMAIN', example: 'www.apple.com', label: '完整域名' },
  { name: 'DOMAIN-KEYWORD', example: 'apple', label: '域名关键字' },
  { name: 'DOMAIN-WILDCARD', example: '*.apple.com', label: '域名通配' },
  { name: 'DOMAIN-REGEX', example: '^.*\\.apple\\.com$', label: '域名正则' },
  { name: 'PROCESS-NAME', example: '/Applications/ChatGPT.app/', label: '进程名' },
  { name: 'PROCESS-PATH', example: '/usr/bin/ssh', label: '进程路径' },
  { name: 'PROCESS-NAME-REGEX', example: '.*telegram.*', label: '进程名正则' },
  { name: 'PROCESS-PATH-REGEX', example: '.*bin/wget', label: '进程路径正则' },
  { name: 'AND', example: '((NETWORK,udp),(DST-PORT,3478))', label: '逻辑与（全部满足）' },
  { name: 'OR', example: '((DST-PORT,3478),(DST-PORT,5349))', label: '逻辑或（任一满足）' },
  { name: 'NOT', example: '((PROCESS-NAME,easytier*))', label: '逻辑非（取反）' },
  { name: 'IP-CIDR', example: '1.1.1.1/32', label: 'IPv4 网段', noResolve: true },
  { name: 'IP-CIDR6', example: '2620:0:2d0:200::7/32', label: 'IPv6 网段', noResolve: true },
  { name: 'IP-SUFFIX', example: '8.8.8.8/24', label: 'IP 后缀', noResolve: true },
  { name: 'IP-ASN', example: '13335', label: 'IP 所属 ASN', noResolve: true },
  { name: 'GEOIP', example: 'CN', label: 'IP 所属地区', noResolve: true },
  { name: 'GEOSITE', example: 'youtube', label: '域名集合' },
  { name: 'RULE-SET', example: 'providername', label: '规则集', noResolve: true },
  { name: 'DST-PORT', example: '443', label: '目标端口' },
  { name: 'SRC-PORT', example: '7777', label: '来源端口' },
  { name: 'IN-PORT', example: '7897', label: '入站端口' },
  { name: 'SRC-GEOIP', example: 'CN', label: '来源 IP 地区' },
  { name: 'SRC-IP-ASN', example: '9808', label: '来源 IP ASN' },
  { name: 'SRC-IP-CIDR', example: '192.168.1.201/32', label: '来源 IP 网段' },
  { name: 'SRC-IP-SUFFIX', example: '192.168.1.201/8', label: '来源 IP 后缀' },
  { name: 'NETWORK', example: 'udp', label: '网络类型' },
  { name: 'DSCP', example: '4', label: 'DSCP' },
  { name: 'UID', example: '1001', label: '用户 ID' },
  { name: 'IN-TYPE', example: 'SOCKS/HTTP', label: '入站类型' },
  { name: 'IN-USER', example: 'mihomo', label: '入站用户' },
  { name: 'IN-NAME', example: 'ss', label: '入站名称' },
]

const TYPE_MAP = new Map(ZJ_RULE_TYPES.map((info) => [info.name, info]))

export const ruleTypeInfo = (type: string) => TYPE_MAP.get(type)
export const isProcessType = (type: string) => type.startsWith('PROCESS-')
export const supportsNoResolve = (type: string) =>
  TYPE_MAP.get(type)?.noResolve === true

export type ProcessMode = 'name' | 'path' | 'bundle'

/** Surge 写法：不以 / 开头 = 名称；以 / 开头 = 完整路径；以 / 开头且以 / 结尾 = App 整包 */
export const detectProcessMode = (value: string): ProcessMode => {
  const v = value.trim()
  if (!v.startsWith('/')) return 'name'
  return v.length > 1 && v.endsWith('/') ? 'bundle' : 'path'
}

export const PROCESS_MODE_LABEL: Record<ProcessMode, string> = {
  name: '按名称',
  path: '按完整路径',
  bundle: '按 App 整包',
}

export const PROCESS_HELP: Record<ProcessMode, string> = {
  name: '只看程序文件名，任何位置的同名程序都会命中。可用 * 和 ? 通配。',
  path: '以 / 开头：匹配完整路径，只有这个位置的程序会命中。可用 * 和 ? 通配。',
  bundle:
    '以 / 开头并以 / 结尾：整个 App 包里的所有程序（包括各种 Helper 子进程）都会命中。',
}

/** 从一个进程值推出三种写法（推不出来的为空） */
export const processChoicesOf = (
  ...values: (string | undefined)[]
): Record<ProcessMode, string> => {
  const result: Record<ProcessMode, string> = { name: '', path: '', bundle: '' }
  for (const raw of values) {
    const value = raw?.trim()
    if (!value) continue
    const mode = detectProcessMode(value)
    if (!result[mode]) result[mode] = value
    if (mode !== 'name' && !result.name) {
      const last = value.replace(/\/+$/, '').split('/').pop() ?? ''
      result.name = mode === 'bundle' ? last.replace(/\.app$/i, '') : last
    }
    const index = value.indexOf('.app/')
    if (mode === 'path' && index >= 0 && !result.bundle) {
      result.bundle = value.slice(0, index + 5)
    }
  }
  return result
}

export interface ZjRuleItem {
  id: string
  type: string
  value: string
  policy: string
  comment: string
  enabled: boolean
  noResolve: boolean
  /** 文件里对应的 YAML 节点，保存时沿用它，注释才不会丢 */
  node?: YAMLMap
  /** 文件里原本没写 type（旧的进程规则） */
  typeImplicit?: boolean
}

/** 规则分组（groups，和策略组 proxy-groups 无关，只是给规则归类） */
export interface ZjRuleGroupItem {
  id: string
  name: string
  comment: string
  rules: ZjRuleItem[]
  node?: YAMLMap
}

export interface ZjRulesModel {
  hidden?: ZjHiddenEntry[]
  groups: ZjRuleGroupItem[]
  ungrouped: ZjRuleItem[]
}

export interface ZjRulesState {
  doc: Document
  model: ZjRulesModel
}

let idSeed = 0
export const newZjId = () => `zj-${Date.now().toString(36)}-${(idSeed++).toString(36)}`

export const ZJ_RULES_TEMPLATE = `# ZJ 规则：在「ZJ连接 → ZJ规则」里可视化编辑，也可以直接改这个文件。
# 所有规则按文件顺序（各分组从上到下，最后是未分组）放在订阅规则的最前面，优先生效。
# type 不写时当作 PROCESS-NAME，写法同 Surge：
#   Telegram                     只按程序文件名匹配
#   /usr/bin/ssh                 按完整路径匹配
#   /Applications/ChatGPT.app/   以 / 结尾：整个 App 包都算
#   值里可用 * 和 ? 通配，区分大小写。
# 分组写在 groups: 下面，每组有 name（组名）、comment（组备注，可不写）和 rules。
# hidden 仅隐藏 ZJ连接显示，不会停用规则。支持 group: 组名、host: 主机、process: 进程、value: 规则值、custom: 文本。
# value 同名时优先分组；带 type 的 value 精确指定规则类型。
# 可以随意加 # 注释，保存时会保留。
`

const str = (value: unknown) =>
  value === null || value === undefined ? '' : String(value)

/** 序列第一项上方的注释，yaml 库会挂在序列本身上；挪到第一项，移动规则时注释跟着走 */
const liftSeqComment = (seq: YAMLSeq) => {
  const first = seq.items[0] as { commentBefore?: string | null } | undefined
  if (seq.commentBefore && first && typeof first === 'object' && !first.commentBefore) {
    first.commentBefore = seq.commentBefore
    seq.commentBefore = undefined
  }
}

const readRules = (seq: unknown, where: string): ZjRuleItem[] => {
  if (seq === undefined || seq === null) return []
  if (!isSeq(seq)) throw new Error(`「${where}」的 rules 应该是一个列表`)
  liftSeqComment(seq)
  return seq.items.map((item) => {
    if (!isMap(item)) throw new Error(`「${where}」里有一条规则格式不对`)
    const data = item.toJSON() as Record<string, unknown>
    const rawType = str(data.type).trim()
    return {
      id: newZjId(),
      type: rawType ? rawType.toUpperCase() : DEFAULT_RULE_TYPE,
      value: str(data.value),
      policy: str(data.policy),
      comment: str(data.comment),
      enabled: data.enabled !== false,
      noResolve: data['no-resolve'] === true,
      node: item,
      typeImplicit: !rawType,
    }
  })
}

const GROUPS_KEY = 'groups'
const LEGACY_GROUPS_KEY = 'sections'

const readGroups = (seq: unknown, key: string): ZjRuleGroupItem[] => {
  if (seq === undefined || seq === null) return []
  if (!isSeq(seq)) throw new Error(`${key} 应该是一个列表`)
  liftSeqComment(seq)
  return seq.items.map((item) => {
    if (!isMap(item)) throw new Error(`${key} 里有一个分组格式不对`)
    const name = str(item.get('name'))
    return {
      id: newZjId(),
      name,
      comment: str(item.get('comment')),
      rules: readRules(item.get('rules', true), name || '未命名分组'),
      node: item,
    }
  })
}

/**
 * 旧键名 sections 原地改成 groups（位置和上方注释不变）。
 * 两个键都有时，groups 里的分组已经并进模型，删掉多余的 groups 键。
 */
const migrateGroupsKey = (root: YAMLMap) => {
  const legacy = root.items.find(
    (pair) => isScalar(pair.key) && pair.key.value === LEGACY_GROUPS_KEY,
  )
  if (!legacy || !isScalar(legacy.key)) return
  if (root.has(GROUPS_KEY)) root.delete(GROUPS_KEY)
  legacy.key.value = GROUPS_KEY
}

/** 没有这个键时插到 afterKey 后面（不是追加到最后），文件读起来顺一些 */
const setAfter = (
  doc: Document,
  map: YAMLMap,
  key: string,
  value: string,
  afterKey: string,
) => {
  if (map.has(key)) {
    setOneLine(map, key, value)
    return
  }
  const index = map.items.findIndex(
    (pair) => isScalar(pair.key) && pair.key.value === afterKey,
  )
  const pair = doc.createPair(key, value)
  if (index >= 0) map.items.splice(index + 1, 0, pair)
  else map.items.push(pair)
}

/** 解析文件原文；YAML 有错时抛出 */
export const parseZjRules = (text: string): ZjRulesState => {
  const doc = parseDocument(text.trim() ? text : ZJ_RULES_TEMPLATE)
  if (doc.errors.length > 0) {
    throw new Error(`YAML 格式有误：${doc.errors[0].message}`)
  }
  const root = doc.contents
  if (root !== null && !isMap(root)) {
    throw new Error('文件最外层应该是 groups: / rules: 这样的键值')
  }
  const model: ZjRulesModel = { groups: [], ungrouped: [] }
  if (root) {
    // 旧文件的键名是 sections，照样读（排在 groups 前面，和 Rust 端一致）
    model.groups = [
      ...readGroups(root.get(LEGACY_GROUPS_KEY, true), LEGACY_GROUPS_KEY),
      ...readGroups(root.get(GROUPS_KEY, true), GROUPS_KEY),
    ]
    model.ungrouped = readRules(root.get('rules', true), UNGROUPED_LABEL)
    const hidden = root.get('hidden', true)
    if (hidden != null) {
      if (!isSeq(hidden)) throw new Error('hidden 应该是一个列表')
      liftSeqComment(hidden)
      model.hidden = hidden.items.map((item) => {
        if (!isMap(item)) throw new Error('hidden 条目应该是键值对象')
        const entry: ZjHiddenEntry = { id: newZjId(), node: item }
        for (const key of ['value', 'type', 'group', 'custom', 'host', 'process'] as const) {
          if (item.has(key)) entry[key] = str(item.get(key))
        }
        return entry
      })
    }
  }
  return { doc, model }
}

const setOrDelete = (map: YAMLMap, key: string, value: unknown) => {
  if (value === undefined) map.delete(key)
  else map.set(key, value)
}

// 旧版本或手写时长值可能被写成 >- / | 折行块，保存时统一改回单行（保留行尾注释）
const setOneLine = (map: YAMLMap, key: string, value: string) => {
  const node = map.get(key, true)
  if (isScalar(node) && (node.type === 'BLOCK_FOLDED' || node.type === 'BLOCK_LITERAL')) {
    node.type = undefined
  }
  map.set(key, value)
}

const writeRule = (doc: Document, rule: ZjRuleItem): YAMLMap => {
  const map = rule.node ?? (doc.createNode({}) as YAMLMap)
  const type = rule.type.trim().toUpperCase() || DEFAULT_RULE_TYPE
  const keepImplicit = rule.typeImplicit && type === DEFAULT_RULE_TYPE
  if (keepImplicit) {
    map.delete('type')
  } else if (map.has('type')) {
    map.set('type', type)
  } else {
    map.items.unshift(doc.createPair('type', type))
  }
  setOneLine(map, 'value', rule.value.trim())
  setOneLine(map, 'policy', rule.policy.trim())
  const comment = rule.comment.trim()
  if (comment) setOneLine(map, 'comment', comment)
  else map.delete('comment')
  setOrDelete(map, 'enabled', rule.enabled ? undefined : false)
  setOrDelete(
    map,
    'no-resolve',
    rule.noResolve && supportsNoResolve(type) ? true : undefined,
  )
  return map
}

const writeSeq = (doc: Document, parent: YAMLMap, key: string, items: YAMLMap[]) => {
  const existing = parent.get(key, true)
  if (isSeq(existing)) {
    existing.items = items
    existing.flow = false
  } else {
    const seq = doc.createNode([]) as YAMLSeq
    seq.items = items
    parent.set(key, seq)
  }
}

/** 把模型写回文档（尽量沿用原节点），返回新的文件原文 */
export const serializeZjRules = (state: ZjRulesState): string => {
  const { doc, model } = state
  if (!isMap(doc.contents)) {
    doc.contents = doc.createNode({}) as YAMLMap as typeof doc.contents
  }
  const root = doc.contents as unknown as YAMLMap
  migrateGroupsKey(root)
  if (model.hidden !== undefined) {
    writeSeq(doc, root, 'hidden', model.hidden.map((entry) => {
      const map = entry.node ?? (doc.createNode({}) as YAMLMap)
      for (const key of ['value', 'type', 'group', 'custom', 'host', 'process'] as const) {
        if (entry[key] !== undefined) setOneLine(map, key, entry[key]!)
      }
      return map
    }))
  }
  if (model.groups.length > 0 || root.has(GROUPS_KEY)) {
    writeSeq(
      doc,
      root,
      GROUPS_KEY,
      model.groups.map((group) => {
        const map = group.node ?? (doc.createNode({}) as YAMLMap)
        setOneLine(map, 'name', group.name.trim())
        const comment = group.comment.trim()
        if (comment) setAfter(doc, map, 'comment', comment, 'name')
        else map.delete('comment')
        writeSeq(
          doc,
          map,
          'rules',
          group.rules.map((rule) => writeRule(doc, rule)),
        )
        return map
      }),
    )
  }
  if (model.ungrouped.length > 0 || root.has('rules')) {
    writeSeq(
      doc,
      root,
      'rules',
      model.ungrouped.map((rule) => writeRule(doc, rule)),
    )
  }
  return doc.toString({ lineWidth: 0 })
}

// ---------- 规则校验（和 Rust 端一致，界面上提前提示） ----------

export const validateZjRule = (type: string, value: string, policy: string) => {
  const upper = type.trim().toUpperCase()
  const v = value.trim()
  if (!ruleTypeInfo(upper)) return `不支持的规则类型：${type}`
  if (!v) return '值不能为空'
  if (!policy.trim()) return '请选择策略'
  if (policy.includes(',')) return '策略里不能有英文逗号'
  if (isLogicRuleType(upper)) {
    return validateLogicRuleValue(upper, v)
  }
  if (v.includes(',')) return '值里不能有英文逗号'
  if (['IP-CIDR', 'IP-CIDR6', 'SRC-IP-CIDR', 'IP-SUFFIX', 'SRC-IP-SUFFIX'].includes(upper) && !isValidIpCidr(v))
    return '不是合法的 IP 网段，例如 1.1.1.1/32'
  if (['DST-PORT', 'SRC-PORT', 'IN-PORT'].includes(upper) && !/^\d+(-\d+)?(\/\d+(-\d+)?)*$/.test(v))
    return '端口格式不对，例如 443 或 8000-9000'
  if (upper === 'NETWORK' && !['tcp', 'udp'].includes(v.toLowerCase()))
    return 'NETWORK 只能是 tcp 或 udp'
  return ''
}

export const ruleKey = (type: string, value: string) =>
  `${type.trim().toUpperCase()}\u0000${value.trim()}`

// ---------- 模型操作（都返回新对象） ----------

export interface ZjBucket {
  id: string
  name: string
  rules: ZjRuleItem[]
}

export const bucketsOf = (model: ZjRulesModel): ZjBucket[] => [
  ...model.groups.map((g) => ({ id: g.id, name: g.name, rules: g.rules })),
  { id: UNGROUPED_ID, name: UNGROUPED_LABEL, rules: model.ungrouped },
]

export const withBucketRules = (
  model: ZjRulesModel,
  bucketId: string,
  rules: ZjRuleItem[],
): ZjRulesModel =>
  bucketId === UNGROUPED_ID
    ? { ...model, ungrouped: rules }
    : {
        ...model,
        groups: model.groups.map((g) => (g.id === bucketId ? { ...g, rules } : g)),
      }

export const locateRule = (model: ZjRulesModel, ruleId: string) => {
  for (const bucket of bucketsOf(model)) {
    const index = bucket.rules.findIndex((r) => r.id === ruleId)
    if (index >= 0) return { bucket, index, rule: bucket.rules[index] }
  }
  return null
}

export const removeRule = (model: ZjRulesModel, ruleId: string) => {
  const found = locateRule(model, ruleId)
  if (!found) return model
  return withBucketRules(
    model,
    found.bucket.id,
    found.bucket.rules.filter((r) => r.id !== ruleId),
  )
}

export const insertRule = (
  model: ZjRulesModel,
  bucketId: string,
  rule: ZjRuleItem,
  atTop: boolean,
) => {
  const bucket = bucketsOf(model).find((b) => b.id === bucketId)
  if (!bucket) return model
  return withBucketRules(
    model,
    bucketId,
    atTop ? [rule, ...bucket.rules] : [...bucket.rules, rule],
  )
}

/** 修改一条规则；换了分组时放到新分组的最上面 */
export const updateRule = (
  model: ZjRulesModel,
  next: ZjRuleItem,
  bucketId: string,
) => {
  const found = locateRule(model, next.id)
  if (!found) return model
  model = { ...model, hidden: renameHiddenRule(model, found.rule, next) }
  if (found.bucket.id === bucketId) {
    return withBucketRules(
      model,
      bucketId,
      found.bucket.rules.map((r) => (r.id === next.id ? next : r)),
    )
  }
  return insertRule(removeRule(model, next.id), bucketId, next, true)
}

export const moveRule = (model: ZjRulesModel, ruleId: string, delta: number) => {
  const found = locateRule(model, ruleId)
  if (!found) return model
  const target = found.index + delta
  if (target < 0 || target >= found.bucket.rules.length) return model
  const rules = [...found.bucket.rules]
  const [item] = rules.splice(found.index, 1)
  rules.splice(target, 0, item)
  return withBucketRules(model, found.bucket.id, rules)
}

export const moveRuleGroup = (model: ZjRulesModel, groupId: string, delta: number) => {
  const index = model.groups.findIndex((g) => g.id === groupId)
  const target = index + delta
  if (index < 0 || target < 0 || target >= model.groups.length) return model
  const groups = [...model.groups]
  const [item] = groups.splice(index, 1)
  groups.splice(target, 0, item)
  return { ...model, groups }
}

export const updateRuleGroup = (
  model: ZjRulesModel,
  groupId: string,
  patch: { name: string; comment: string },
) => ({
  ...model,
  hidden: renameHiddenGroup(model, model.groups.find((g) => g.id === groupId)?.name ?? '', patch.name),
  groups: model.groups.map((g) => (g.id === groupId ? { ...g, ...patch } : g)),
})

export const addRuleGroup = (
  model: ZjRulesModel,
  name: string,
  comment = '',
  atTop = false,
) => {
  const group: ZjRuleGroupItem = { id: newZjId(), name, comment, rules: [] }
  return {
    model: {
      ...model,
      groups: atTop ? [group, ...model.groups] : [...model.groups, group],
    },
    id: group.id,
  }
}

export const deleteRuleGroup = (model: ZjRulesModel, groupId: string, keepRules: boolean) => {
  const group = model.groups.find((g) => g.id === groupId)
  if (!group) return model
  return {
    ...model,
    groups: model.groups.filter((g) => g.id !== groupId),
    ungrouped: keepRules ? [...group.rules, ...model.ungrouped] : model.ungrouped,
  }
}

/** 拖动后的排列：分组顺序 + 每个桶（分组 id / UNGROUPED_ID）里的规则 id */
export interface ZjRulesLayout {
  order: string[]
  buckets: Record<string, string[]>
}

export const layoutOf = (model: ZjRulesModel): ZjRulesLayout => ({
  order: model.groups.map((g) => g.id),
  buckets: Object.fromEntries(bucketsOf(model).map((b) => [b.id, b.rules.map((r) => r.id)])),
})

/**
 * 按拖动后的排列重排模型。规则和分组对象（连同 YAML 节点、注释）原样沿用，只换位置。
 * 排列里漏掉的规则/分组会补回原处附近，不会丢。
 */
export const applyLayout = (model: ZjRulesModel, layout: ZjRulesLayout): ZjRulesModel => {
  const rulesById = new Map(bucketsOf(model).flatMap((b) => b.rules.map((r) => [r.id, r] as const)))
  const used = new Set<string>()
  const take = (bucketId: string, original: ZjRuleItem[]) => {
    const list: ZjRuleItem[] = []
    for (const id of layout.buckets[bucketId] ?? []) {
      const rule = rulesById.get(id)
      if (rule && !used.has(id)) {
        used.add(id)
        list.push(rule)
      }
    }
    return { list, original }
  }
  const groupsById = new Map(model.groups.map((g) => [g.id, g]))
  const orderedGroups = [
    ...layout.order.map((id) => groupsById.get(id)).filter((g): g is ZjRuleGroupItem => !!g),
    ...model.groups.filter((g) => !layout.order.includes(g.id)),
  ].filter((g, i, all) => all.indexOf(g) === i)
  const pending = [
    ...orderedGroups.map((g) => ({ id: g.id, ...take(g.id, g.rules) })),
    { id: UNGROUPED_ID, ...take(UNGROUPED_ID, model.ungrouped) },
  ]
  for (const bucket of pending) {
    for (const rule of bucket.original) {
      if (!used.has(rule.id)) {
        used.add(rule.id)
        bucket.list.push(rule)
      }
    }
  }
  return {
    ...model,
    groups: orderedGroups.map((g, i) => ({ ...g, rules: pending[i].list })),
    ungrouped: pending[pending.length - 1].list,
  }
}

/** 分组名 → 分组 id；'' 表示未分组；不存在时新建分组（放在最后） */
export const resolveRuleGroup = (model: ZjRulesModel, name: string) => {
  const trimmed = name.trim()
  if (!trimmed || trimmed === UNGROUPED_LABEL) return { model, id: UNGROUPED_ID }
  const existing = model.groups.find((g) => g.name.trim() === trimmed)
  if (existing) return { model, id: existing.id }
  return addRuleGroup(model, trimmed)
}

export const ruleGroupNameError = (model: ZjRulesModel, name: string, selfId?: string) => {
  const trimmed = name.trim()
  if (!trimmed) return '分组名不能为空'
  if (trimmed === UNGROUPED_LABEL) return `「${UNGROUPED_LABEL}」是保留名称`
  if (model.groups.some((g) => g.id !== selfId && g.name.trim() === trimmed))
    return '已经有同名的分组'
  return ''
}

// ---------- 与后端交互 ----------

/** 命令出错时，Rust 返回 { detail } 结构 */
export const errorText = (err: unknown) => {
  if (err instanceof Error) return err.message
  if (err && typeof err === 'object' && 'detail' in err)
    return String((err as { detail: unknown }).detail)
  return String(err)
}

/** 读规则原文；顺便确保 ZJ 设置已载入（getLastRuleGroup 要用） */
export const readZjRulesText = async () => {
  const [text] = await Promise.all([invoke<string>('zj_read_rules'), initZjSettings()])
  return text
}

export const zjRulesPath = () => invoke<string>('zj_rules_path')

/** 保存原文（Rust 端会校验），然后重新生成配置让规则马上生效 */
export const saveZjRulesText = async (content: string) => {
  await saveZjRulesDisplayText(content)
  await enhanceProfiles()
}

// 上次用的规则分组存在 profiles/zj-settings.json；读之前先 await initZjSettings()
const LAST_GROUP_SETTING = 'zjrules.lastGroup'

export const getLastRuleGroup = () => {
  const value = getZjSetting<unknown>(LAST_GROUP_SETTING, '')
  return typeof value === 'string' ? value : ''
}

export const setLastRuleGroup = (name: string) => {
  setZjSetting(LAST_GROUP_SETTING, name.trim())
}

/**
 * 右键“增加规则”用：加一条规则到指定分组的最上面。
 * 同类型同值的旧规则会被替换（沿用旧节点，旁边的注释保留）。
 */
export const addZjRule = async (
  rule: Omit<ZjRuleItem, 'id' | 'node' | 'typeImplicit'>,
  groupName: string,
) => {
  const state = parseZjRules(await readZjRulesText())
  let model = state.model
  const key = ruleKey(rule.type, rule.value)
  const old = bucketsOf(model)
    .flatMap((b) => b.rules)
    .find((r) => ruleKey(r.type, r.value) === key)
  if (old) model = removeRule(model, old.id)
  const resolved = resolveRuleGroup(model, groupName)
  model = insertRule(
    resolved.model,
    resolved.id,
    { ...rule, id: newZjId(), node: old?.node, typeImplicit: false },
    true,
  )
  await saveZjRulesText(serializeZjRules({ doc: state.doc, model }))
  setLastRuleGroup(groupName)
  return { replaced: !!old }
}

export const ruleGroupNamesOf = (text: string) => {
  try {
    return parseZjRules(text).model.groups.map((g) => g.name)
  } catch {
    return []
  }
}

// 只修改显示过滤时不重新生成核心配置；同窗口订阅者立即刷新。
const zjRulesListeners = new Set<() => void>()
export const subscribeZjRules = (listener: () => void) => {
  zjRulesListeners.add(listener)
  return () => { zjRulesListeners.delete(listener) }
}
export const saveZjRulesDisplayText = async (content: string) => {
  await invoke('zj_save_rules', { content })
  zjRulesListeners.forEach((listener) => listener())
}
let displayWriteQueue: Promise<unknown> = Promise.resolve()
export const addZjHiddenEntry = (entry: ZjHiddenEntry) => {
  const write = async () => {
    const state = parseZjRules(await readZjRulesText())
    state.model.hidden = [...(state.model.hidden ?? []), entry]
    await saveZjRulesDisplayText(serializeZjRules(state))
  }
  const task = displayWriteQueue.then(write)
  displayWriteQueue = task.catch(() => undefined)
  return task
}
