// ZJ 定制：ZJ 规则相关的小工具（域名、进程路径、策略列表）
import type { ProxyViewV1 } from '@/types/proxy-view'

// 常见的两段式后缀，取“主域名”时要多保留一段
const MULTI_PART_SUFFIXES = new Set([
  'com.cn',
  'net.cn',
  'org.cn',
  'gov.cn',
  'edu.cn',
  'ac.cn',
  'com.hk',
  'com.tw',
  'org.tw',
  'net.tw',
  'co.uk',
  'org.uk',
  'ac.uk',
  'co.jp',
  'ne.jp',
  'or.jp',
  'co.kr',
  'com.au',
  'net.au',
  'org.au',
  'com.sg',
  'com.br',
  'co.nz',
  'co.in',
])

export const isIPv4 = (value: string) =>
  /^(\d{1,3}\.){3}\d{1,3}$/.test(value.trim())

export const isIPv6 = (value: string) =>
  value.includes(':') && /^[0-9a-fA-F:.]+$/.test(value.trim())

export const isIP = (value: string) => isIPv4(value) || isIPv6(value)

/** 取主域名，例如 certs.apple.com → apple.com，www.baidu.com.cn → baidu.com.cn */
export const registrableDomain = (host: string) => {
  const parts = host.trim().toLowerCase().replace(/\.$/, '').split('.')
  if (parts.length <= 2) return parts.join('.')
  const lastTwo = parts.slice(-2).join('.')
  const keep = MULTI_PART_SUFFIXES.has(lastTwo) ? 3 : 2
  return parts.slice(-keep).join('.')
}

/** 进程路径里的 App 整包前缀，例如 /Applications/ChatGPT.app/ */
export const appBundlePrefix = (path?: string) => {
  if (!path) return ''
  const index = path.indexOf('.app/')
  return index < 0 ? '' : path.slice(0, index + 5)
}

export const BUILTIN_POLICIES = ['DIRECT', 'REJECT'] as const
export const ADVANCED_POLICIES = ['REJECT-DROP', 'PASS'] as const
const ALL_BUILTIN = new Set<string>([
  ...BUILTIN_POLICIES,
  ...ADVANCED_POLICIES,
  'COMPATIBLE',
  'GLOBAL',
])

export interface PolicyOptions {
  proxies: string[]
  groups: string[]
}

/** 只列出规则里能直接引用的：策略组 + 配置里写的节点（订阅提供者里的节点规则不能直接引用） */
export const collectPolicies = (view: ProxyViewV1 | null | undefined) => {
  if (!view) return { proxies: [], groups: [] } as PolicyOptions
  const groups = view.groups
    .map((group) => group.name)
    .filter((name) => !ALL_BUILTIN.has(name))
  const groupSet = new Set(groups)
  const proxies: string[] = []
  const seen = new Set<string>()
  for (const record of Object.values(view.records)) {
    if (record.source.kind !== 'core') continue
    const name = record.name
    if (ALL_BUILTIN.has(name) || groupSet.has(name) || seen.has(name)) continue
    seen.add(name)
    proxies.push(name)
  }
  return { proxies, groups } as PolicyOptions
}

/** 规则里能直接写的所有策略名（内置 + 节点 + 策略组） */
export const knownPolicySet = (options: PolicyOptions) =>
  new Set<string>([
    ...BUILTIN_POLICIES,
    ...ADVANCED_POLICIES,
    'COMPATIBLE',
    ...options.proxies,
    ...options.groups,
  ])
