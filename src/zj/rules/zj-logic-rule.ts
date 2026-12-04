// ZJ 定制：AND / OR / NOT 逻辑组合规则的解析、校验、翻译与连接快捷条件提取（和 Rust 端 zj.rs 保持一致）。
import { isValidIpCidr } from '@/utils/network'

import { appBundlePrefix, isIP, isIPv6, registrableDomain } from './zj-rule-utils'

export const LOGIC_RULE_TYPES = ['AND', 'OR', 'NOT'] as const
export type ZjLogicOp = (typeof LOGIC_RULE_TYPES)[number]

export const LOGIC_OP_LABEL: Record<ZjLogicOp, string> = {
  AND: '且（全部满足）',
  OR: '或（任一满足）',
  NOT: '非（取反）',
}

export const LOGIC_OP_CONNECTOR: Record<ZjLogicOp, string> = {
  AND: ' 且 ',
  OR: ' 或 ',
  NOT: '非 ',
}

export const SIMPLE_RULE_TYPE_SET = new Set([
  'DOMAIN',
  'DOMAIN-SUFFIX',
  'DOMAIN-KEYWORD',
  'DOMAIN-WILDCARD',
  'DOMAIN-REGEX',
  'GEOSITE',
  'GEOIP',
  'SRC-GEOIP',
  'IP-ASN',
  'SRC-IP-ASN',
  'IP-CIDR',
  'IP-CIDR6',
  'SRC-IP-CIDR',
  'IP-SUFFIX',
  'SRC-IP-SUFFIX',
  'SRC-PORT',
  'DST-PORT',
  'IN-PORT',
  'DSCP',
  'PROCESS-NAME',
  'PROCESS-PATH',
  'PROCESS-NAME-REGEX',
  'PROCESS-PATH-REGEX',
  'NETWORK',
  'UID',
  'IN-TYPE',
  'IN-USER',
  'IN-NAME',
  'RULE-SET',
])

export const NO_RESOLVE_TYPE_SET = new Set([
  'IP-CIDR',
  'IP-CIDR6',
  'IP-SUFFIX',
  'IP-ASN',
  'GEOIP',
  'RULE-SET',
])

export const isLogicRuleType = (type: string): type is ZjLogicOp => {
  const upper = type.trim().toUpperCase()
  return upper === 'AND' || upper === 'OR' || upper === 'NOT'
}

export interface ZjLogicSimpleNode {
  kind: 'simple'
  id: string
  type: string
  value: string
  noResolve: boolean
}

export interface ZjLogicGroupNode {
  kind: 'logic'
  id: string
  op: ZjLogicOp
  children: ZjLogicNode[]
}

export type ZjLogicNode = ZjLogicSimpleNode | ZjLogicGroupNode

let nodeSeed = 0
export const newLogicNodeId = () => `zj-cond-${Date.now().toString(36)}-${(nodeSeed++).toString(36)}`

export const createSimpleNode = (
  type = 'DOMAIN-SUFFIX',
  value = '',
  noResolve = false,
): ZjLogicSimpleNode => ({
  kind: 'simple',
  id: newLogicNodeId(),
  type,
  value,
  noResolve: noResolve && NO_RESOLVE_TYPE_SET.has(type),
})

export const createLogicGroupNode = (
  op: ZjLogicOp,
  children?: ZjLogicNode[],
): ZjLogicGroupNode => ({
  kind: 'logic',
  id: newLogicNodeId(),
  op,
  children: children ?? defaultLogicChildren(op),
})

export const defaultLogicChildren = (op: ZjLogicOp): ZjLogicNode[] =>
  op === 'NOT'
    ? [createSimpleNode('PROCESS-NAME', '')]
    : [createSimpleNode('PROCESS-NAME', ''), createSimpleNode('NETWORK', 'udp')]

const globToRegex = (value: string) =>
  [...value]
    .map((c) =>
      c === '*'
        ? '.*'
        : c === '?'
          ? '.'
          : '\\.+()|[]{}^$'.includes(c)
            ? `\\${c}`
            : c,
    )
    .join('')

/** 和 Rust translate_process_matcher 同步（Surge 进程写法）。 */
export const translateProcessMatcher = (
  raw: string,
): { type: string; value: string } | null => {
  const value = raw.trim()
  if (!value || value.includes(',')) return null
  const wildcard = /[*?]/.test(value)
  if (!value.startsWith('/')) {
    return wildcard
      ? { type: 'PROCESS-NAME-REGEX', value: `^${globToRegex(value)}$` }
      : { type: 'PROCESS-NAME', value }
  }
  if (value.length > 1 && value.endsWith('/')) {
    return { type: 'PROCESS-PATH-REGEX', value: `^${globToRegex(value)}` }
  }
  if (wildcard) {
    return { type: 'PROCESS-PATH-REGEX', value: `^${globToRegex(value)}$` }
  }
  return { type: 'PROCESS-PATH', value }
}

const MAX_LOGIC_DEPTH = 16

const unwrapParens = (input: string): { ok: true; inner: string } | { ok: false; error: string } => {
  const s = input.trim()
  if (!s.startsWith('(') || !s.endsWith(')')) {
    return {
      ok: false,
      error: '逻辑表达式必须用一对英文括号包裹，例如 ((NETWORK,UDP),(DST-PORT,3478))',
    }
  }
  let depth = 0
  for (let i = 0; i < s.length; i += 1) {
    const ch = s[i]
    if (ch === '(') depth += 1
    else if (ch === ')') {
      depth -= 1
      if (depth < 0) return { ok: false, error: '括号不匹配' }
      if (depth === 0 && i < s.length - 1) {
        return { ok: false, error: '最外层必须由一对完整括号包裹' }
      }
    }
  }
  if (depth !== 0) return { ok: false, error: '括号不匹配' }
  return { ok: true, inner: s.slice(1, -1) }
}

const splitTopLevelCommas = (
  input: string,
): { ok: true; parts: string[] } | { ok: false; error: string } => {
  const parts: string[] = []
  let depth = 0
  let start = 0
  for (let i = 0; i < input.length; i += 1) {
    const ch = input[i]
    if (ch === '(') depth += 1
    else if (ch === ')') {
      depth -= 1
      if (depth < 0) return { ok: false, error: '括号不匹配' }
    } else if (ch === ',' && depth === 0) {
      parts.push(input.slice(start, i))
      start = i + 1
    }
  }
  if (depth !== 0) return { ok: false, error: '括号不匹配' }
  parts.push(input.slice(start))
  return { ok: true, parts }
}

export const validateSimpleConditionValue = (type: string, value: string): string => {
  const upper = type.trim().toUpperCase()
  const v = value.trim()
  if (!SIMPLE_RULE_TYPE_SET.has(upper)) return `不支持的规则类型：${type}`
  if (!v) return '值不能为空'
  if (v.includes(',')) return '值里不能有英文逗号'
  // 括号在逻辑规则里用于分隔子条件，单个简单条件内的括号必须成对平衡
  let depth = 0
  for (const ch of v) {
    if (ch === '(') depth += 1
    else if (ch === ')') {
      depth -= 1
      if (depth < 0) return '值里的括号不匹配'
    }
  }
  if (depth !== 0) return '值里的括号不匹配'
  if (
    ['IP-CIDR', 'IP-CIDR6', 'SRC-IP-CIDR', 'IP-SUFFIX', 'SRC-IP-SUFFIX'].includes(upper) &&
    !isValidIpCidr(v)
  ) {
    return '不是合法的 IP 网段，例如 1.1.1.1/32 或 ::/0'
  }
  if (['DST-PORT', 'SRC-PORT', 'IN-PORT'].includes(upper) && !/^\d+(-\d+)?(\/\d+(-\d+)?)*$/.test(v)) {
    return '端口格式不对，例如 443 或 8000-9000'
  }
  if (upper === 'NETWORK' && !['tcp', 'udp'].includes(v.toLowerCase())) {
    return 'NETWORK 只能是 tcp 或 udp'
  }
  return ''
}

const parseLogicDepth = (
  op: ZjLogicOp,
  raw: string,
  depth: number,
  strictValues: boolean,
): { ok: true; children: ZjLogicNode[] } | { ok: false; error: string } => {
  if (depth > MAX_LOGIC_DEPTH) return { ok: false, error: '逻辑嵌套层级过深' }
  const unwrapped = unwrapParens(raw)
  if (!unwrapped.ok) return unwrapped
  const inner = unwrapped.inner.trim()
  if (!inner) return { ok: false, error: `${op} 规则缺少子条件` }

  const split = splitTopLevelCommas(inner)
  if (!split.ok) return split
  if (op === 'NOT' && split.parts.length !== 1) {
    return { ok: false, error: 'NOT 规则必须且只能包含 1 个子条件' }
  }

  const children: ZjLogicNode[] = []
  for (const item of split.parts) {
    const itemUnwrapped = unwrapParens(item)
    if (!itemUnwrapped.ok) {
      return { ok: false, error: `每个子条件都必须用英文括号包裹：${item.trim()}` }
    }
    const itemInner = itemUnwrapped.inner.trim()
    const comma = itemInner.indexOf(',')
    if (comma < 0) return { ok: false, error: `子条件缺少值：${item.trim()}` }
    const subType = itemInner.slice(0, comma).trim().toUpperCase()
    const rest = itemInner.slice(comma + 1).trim()
    if (!subType || !rest) {
      return { ok: false, error: `子条件类型或值不能为空：${item.trim()}` }
    }
    if (isLogicRuleType(subType)) {
      const nested = parseLogicDepth(subType, rest, depth + 1, strictValues)
      if (!nested.ok) return nested
      children.push(createLogicGroupNode(subType, nested.children))
      continue
    }
    if (!SIMPLE_RULE_TYPE_SET.has(subType)) {
      return { ok: false, error: `子条件不支持规则类型：${subType}` }
    }
    const segs = splitTopLevelCommas(rest)
    if (!segs.ok) return segs
    let subVal: string
    let noResolve = false
    if (segs.parts.length === 1) {
      subVal = segs.parts[0].trim()
    } else if (
      segs.parts.length === 2 &&
      segs.parts[1].trim().toLowerCase() === 'no-resolve'
    ) {
      if (!NO_RESOLVE_TYPE_SET.has(subType)) {
        return { ok: false, error: `子条件 ${subType} 不支持 no-resolve` }
      }
      subVal = segs.parts[0].trim()
      noResolve = true
    } else {
      return { ok: false, error: `子条件格式有误或含有多余逗号：${item.trim()}` }
    }
    if (!subVal) return { ok: false, error: `子条件 ${subType} 的值不能为空` }
    if (strictValues) {
      const valErr = validateSimpleConditionValue(subType, subVal)
      if (valErr) return { ok: false, error: `子条件 ${subType}：${valErr}` }
    }
    children.push(createSimpleNode(subType, subVal, noResolve))
  }
  return { ok: true, children }
}

/** 解析逻辑表达式为可视化 AST（允许暂未做细分格式校验时也能载入可视化编辑）。 */
export const parseLogicValue = (
  op: ZjLogicOp,
  raw: string,
): { ok: true; children: ZjLogicNode[] } | { ok: false; error: string } =>
  parseLogicDepth(op, raw, 0, false)

const formatNode = (node: ZjLogicNode): string => {
  if (node.kind === 'logic') {
    return `(${node.op},${formatLogicValue(node.children)})`
  }
  const type = node.type.trim().toUpperCase()
  const value = node.value.trim()
  const suffix = node.noResolve && NO_RESOLVE_TYPE_SET.has(type) ? ',no-resolve' : ''
  return `(${type},${value}${suffix})`
}

export const formatLogicValue = (children: ZjLogicNode[]): string =>
  `(${children.map(formatNode).join(',')})`

const translateNodeToMihomo = (node: ZjLogicNode): string | null => {
  if (node.kind === 'logic') {
    const inner = node.children.map(translateNodeToMihomo)
    if (inner.some((x) => !x)) return null
    return `(${node.op},(${inner.join(',')}))`
  }
  const type = node.type.trim().toUpperCase()
  const value = node.value.trim()
  if (type === 'PROCESS-NAME') {
    const matcher = translateProcessMatcher(value)
    if (!matcher) return null
    return `(${matcher.type},${matcher.value})`
  }
  const suffix = node.noResolve && NO_RESOLVE_TYPE_SET.has(type) ? ',no-resolve' : ''
  return `(${type},${value}${suffix})`
}

/** 校验并翻译逻辑表达式为 Mihomo 实际运行时 payload（不含外层 TYPE 与 policy）。 */
export const translateLogicToMihomo = (
  op: ZjLogicOp,
  raw: string,
): { ok: true; payload: string } | { ok: false; error: string } => {
  const parsed = parseLogicDepth(op, raw, 0, false)
  if (!parsed.ok) return parsed
  const parts = parsed.children.map(translateNodeToMihomo)
  if (parts.some((x) => !x)) return { ok: false, error: '子条件写法有误' }
  return { ok: true, payload: `(${parts.join(',')})` }
}

/** 前端表单校验（含 IP-CIDR / 端口 / NETWORK 格式检查）。 */
export const validateLogicRuleValue = (op: ZjLogicOp, raw: string): string => {
  const parsed = parseLogicDepth(op, raw, 0, true)
  return parsed.ok ? '' : parsed.error
}

const shortNodeText = (node: ZjLogicNode): string => {
  if (node.kind === 'logic') {
    const inner =
      node.op === 'NOT'
        ? `非 ${node.children[0] ? shortNodeText(node.children[0]) : '?'}`
        : node.children.map(shortNodeText).join(LOGIC_OP_CONNECTOR[node.op])
    return `(${inner})`
  }
  const type = node.type.toUpperCase()
  const v = node.value.trim()
  if (type === 'NETWORK') return v.toUpperCase()
  if (type === 'DST-PORT') return `端口 ${v}`
  if (type === 'SRC-PORT') return `源端口 ${v}`
  if (type === 'PROCESS-NAME' || type === 'PROCESS-PATH') {
    if (v.startsWith('/Applications/') && v.endsWith('/')) {
      return v.slice('/Applications/'.length)
    }
    return v
  }
  if (type === 'IP-CIDR6' && v === '::/0') return 'IPv6'
  return v || type
}

/** 生成规则列表用的简明中文摘要 + 顶层条件数。 */
export const describeLogicValue = (
  op: ZjLogicOp,
  raw: string,
): { summary: string; count: number } | null => {
  const parsed = parseLogicValue(op, raw)
  if (!parsed.ok) return null
  const summary =
    op === 'NOT'
      ? `非 ${parsed.children[0] ? shortNodeText(parsed.children[0]) : ''}`
      : parsed.children.map(shortNodeText).join(LOGIC_OP_CONNECTOR[op])
  return { summary, count: parsed.children.length }
}

export interface ZjLogicPreset {
  label: string
  description: string
  op: ZjLogicOp
  children: () => ZjLogicNode[]
  suggestedPolicy?: string
  suggestedComment?: string
}

export const ZJ_LOGIC_PRESETS: ZjLogicPreset[] = [
  {
    label: '指定 App 的 UDP',
    description: '只匹配某浏览器/应用的 UDP 流量（防 WebRTC / QUIC 泄漏）',
    op: 'AND',
    children: () => [
      createSimpleNode('PROCESS-NAME', '/Applications/Google Chrome.app/'),
      createSimpleNode('NETWORK', 'udp'),
    ],
    suggestedPolicy: 'REJECT-DROP',
    suggestedComment: '拦截 Chrome 的 UDP 流量',
  },
  {
    label: '常见 STUN 端口 UDP',
    description: '只拦截 UDP 3478 / 5349 / 19302，不影响 TCP',
    op: 'AND',
    children: () => [
      createSimpleNode('NETWORK', 'udp'),
      createLogicGroupNode('OR', [
        createSimpleNode('DST-PORT', '3478'),
        createSimpleNode('DST-PORT', '5349'),
        createSimpleNode('DST-PORT', '19302'),
      ]),
    ],
    suggestedPolicy: 'REJECT-DROP',
    suggestedComment: '拦截常见 STUN UDP 端口',
  },
  {
    label: '排除某进程后的 IPv6',
    description: '仅放行指定进程（如 EasyTier）的 IPv6，其余拦截',
    op: 'AND',
    children: () => [
      createLogicGroupNode('NOT', [createSimpleNode('PROCESS-NAME', 'easytier*')]),
      createSimpleNode('IP-CIDR6', '::/0', true),
    ],
    suggestedPolicy: 'REJECT-DROP',
    suggestedComment: '除 EasyTier 外禁 IPv6',
  },
]

export interface ConnectionConditionOption {
  key: 'process' | 'host' | 'network' | 'dstPort' | 'srcPort' | 'inType'
  label: string
  defaultChecked: boolean
  node: () => ZjLogicSimpleNode
}

/** 从一条 ZJ连接记录提取可用于组合规则的一键勾选维度。 */
export const extractConnectionConditions = (
  connection: IConnectionsItem,
): ConnectionConditionOption[] => {
  const meta = connection.metadata
  const options: ConnectionConditionOption[] = []

  const processVal =
    appBundlePrefix(meta.processPath) || meta.processPath || meta.process || ''
  if (processVal) {
    const shortName = meta.process || processVal.split('/').filter(Boolean).pop() || processVal
    options.push({
      key: 'process',
      label: `进程：${shortName}`,
      defaultChecked: true,
      node: () => createSimpleNode('PROCESS-NAME', processVal),
    })
  }

  const host = meta.host?.trim()
  const destIp = meta.destinationIP?.trim()
  if (host && !isIP(host)) {
    const domain = registrableDomain(host)
    options.push({
      key: 'host',
      label: `域名：${domain}`,
      defaultChecked: !processVal || meta.network.toLowerCase() !== 'udp',
      node: () => createSimpleNode('DOMAIN-SUFFIX', domain),
    })
  } else if (host || destIp) {
    const ip = host || destIp || ''
    const v6 = isIPv6(ip)
    options.push({
      key: 'host',
      label: `IP：${ip}`,
      defaultChecked: !processVal,
      node: () => createSimpleNode(v6 ? 'IP-CIDR6' : 'IP-CIDR', `${ip}/${v6 ? 128 : 32}`, true),
    })
  }

  const network = meta.network?.trim().toLowerCase()
  if (network === 'tcp' || network === 'udp') {
    options.push({
      key: 'network',
      label: `协议：${network.toUpperCase()}`,
      defaultChecked: network === 'udp' || options.length < 2,
      node: () => createSimpleNode('NETWORK', network),
    })
  }

  const dstPort = meta.destinationPort?.trim()
  if (dstPort && /^\d+$/.test(dstPort)) {
    options.push({
      key: 'dstPort',
      label: `目标端口：${dstPort}`,
      defaultChecked: network === 'udp' || options.length < 2,
      node: () => createSimpleNode('DST-PORT', dstPort),
    })
  }

  const inType = meta.type?.trim()
  if (inType) {
    options.push({
      key: 'inType',
      label: `入站：${inType}`,
      defaultChecked: false,
      node: () => createSimpleNode('IN-TYPE', inType),
    })
  }

  return options
}
