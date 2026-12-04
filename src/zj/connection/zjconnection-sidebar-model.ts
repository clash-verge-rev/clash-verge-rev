// ZJ 定制：客户端 / 主机名侧栏的身份和分面计数。只过滤显示，不触碰连接采集、规则和清空范围。
export type ZjSidebarMode = 'client' | 'host'
export type ZjFacetKind = 'process' | 'source' | 'unknownClient' | 'domain' | 'ip' | 'unknownHost'
export interface ZjConnectionFacet {
  key: string
  label: string
  detail: string
  kind: ZjFacetKind
}
export interface ZjConnectionFacetCount extends ZjConnectionFacet { count: number; allClosed: boolean; allHidden: boolean }
export type ZjFacetResolver = (row: IConnectionsItem, mode: ZjSidebarMode) => ZjConnectionFacet
export interface ZjFacetResolverOptions {
  /** 按 macOS .app 应用包聚合同一应用下的主程序、Helper 等子进程。 */
  groupByApp?: boolean
}
export interface ZjMacAppBundle {
  bundlePath: string
  appName: string
}

const MAX_APP_PROCESS_DETAIL = 5

const basename = (path: string) => path.split(/[\\/]/).filter(Boolean).pop() ?? path
const processName = (row: IConnectionsItem) =>
  row.metadata.process?.trim() || basename(row.metadata.processPath?.trim() || '')
const ipLike = (host: string) => /^\d{1,3}(?:\.\d{1,3}){3}$/.test(host) || host.includes(':')

/** 从 macOS 进程路径提取最外层 .app 包，嵌套 Helper.app 等归并到外层宿主 .app。 */
export const extractMacAppBundle = (path: string): ZjMacAppBundle | null => {
  const trimmed = path.trim()
  if (!trimmed) return null
  const normalized = trimmed.replace(/\\/g, '/')
  const leadingSlash = normalized.startsWith('/') ? '/' : ''
  const segments = normalized.split('/').filter(Boolean)
  for (let i = 0; i < segments.length; i += 1) {
    const seg = segments[i]
    if (seg.length > 4 && seg.toLowerCase().endsWith('.app')) {
      return {
        bundlePath: `${leadingSlash}${segments.slice(0, i + 1).join('/')}`,
        appName: seg.slice(0, -4),
      }
    }
  }
  return null
}

/** mihomo host 通常不带端口；兼容手工/其它来源 host:port 与 [IPv6]:port。主机名不合并成主域名。 */
export const normalizeZjFacetHost = (value: string) => {
  let host = value.trim()
  if (host.startsWith('[')) host = /^\[([^\]]+)\](?::\d+)?$/.exec(host)?.[1] ?? host
  else if ((host.match(/:/g) ?? []).length === 1) host = host.replace(/:\d+$/, '')
  return host.toLowerCase().replace(/\.+$/, '')
}

/**
 * 用完整未做侧栏过滤的集合构建身份：路径优先，防止两个同名程序互相混入。
 * 日志只有进程名时，若该名在本次集合中唯一对应一个路径，则并到该路径；否则单列“路径未知”。
 */
export const createZjFacetResolver = (
  identityPool: IConnectionsItem[],
  options?: ZjFacetResolverOptions,
): ZjFacetResolver => {
  const groupByApp = options?.groupByApp === true
  const pathsByName = new Map<string, Set<string>>()
  const bundlesByName = new Map<string, Map<string, ZjMacAppBundle>>()
  for (const row of identityPool) {
    const name = processName(row)
    const path = row.metadata.processPath?.trim()
    if (!name || !path) continue
    const paths = pathsByName.get(name) ?? new Set<string>()
    paths.add(path)
    pathsByName.set(name, paths)
    if (groupByApp) {
      const bundle = extractMacAppBundle(path)
      if (bundle) {
        const bundles = bundlesByName.get(name) ?? new Map<string, ZjMacAppBundle>()
        bundles.set(bundle.bundlePath, bundle)
        bundlesByName.set(name, bundles)
      }
    }
  }
  return (row, mode) => {
    if (mode === 'host') {
      const m = row.metadata
      const host = normalizeZjFacetHost(m.host?.trim() || m.destinationIP?.trim() || m.remoteDestination?.trim() || '')
      return host ? {
        key: `host:${host}`, label: host,
        detail: ipLike(host) ? '无域名时按目标 IP 显示；不区分目标端口' : '完整主机名（不区分大小写、末尾点和端口）',
        kind: ipLike(host) ? 'ip' : 'domain',
      } : { key: 'host:unknown', label: '未知主机名', detail: '核心未提供主机名或目标 IP', kind: 'unknownHost' }
    }
    const name = processName(row)
    let path = row.metadata.processPath?.trim() || ''
    const knownPaths = pathsByName.get(name)
    if (!path && knownPaths?.size === 1) path = knownPaths.values().next().value ?? ''
    if (groupByApp) {
      let bundle = path ? extractMacAppBundle(path) : null
      if (!bundle && !path) {
        const knownBundles = bundlesByName.get(name)
        const onlyBundlePath = knownBundles?.size === 1 ? knownBundles.keys().next().value : undefined
        if (onlyBundlePath && knownPaths && [...knownPaths].every((p) => extractMacAppBundle(p)?.bundlePath === onlyBundlePath)) {
          bundle = knownBundles?.get(onlyBundlePath) ?? null
        }
      }
      if (bundle) {
        return {
          key: `app-bundle:${bundle.bundlePath}`,
          label: bundle.appName,
          detail: bundle.bundlePath,
          kind: 'process',
        }
      }
    }
    if (path || name) return {
      key: path ? `process-path:${path}` : `process-name:${name}`,
      label: name || basename(path),
      detail: path || `${name}（进程路径未知${knownPaths && knownPaths.size > 1 ? '，同名程序无法区分' : ''}）`,
      kind: 'process',
    }
    const source = row.metadata.sourceIP?.trim()
    return source ? { key: `source:${source}`, label: source, detail: '未提供进程信息，按来源 IP 归类（不区分来源端口）', kind: 'source' }
      : { key: 'client:unknown', label: '未知客户端', detail: '核心未提供进程或来源地址', kind: 'unknownClient' }
  }
}

/** 侧栏条目从其它筛选后的候选集合生成，但绝不先按侧栏当前选中项过滤（避免列表只剩自己）。 */
export const buildZjFacetCounts = (
  candidates: IConnectionsItem[],
  mode: ZjSidebarMode,
  resolve: ZjFacetResolver,
  isClosed: (row: IConnectionsItem) => boolean = () => false,
  isHidden: (row: IConnectionsItem) => boolean = () => false,
): ZjConnectionFacetCount[] => {
  const counts = new Map<string, ZjConnectionFacetCount>()
  const appProcesses = new Map<string, Set<string>>()
  const seen = new Set<string>()
  for (const row of candidates) {
    if (seen.has(row.id)) continue
    seen.add(row.id)
    const facet = resolve(row, mode)
    const closed = isClosed(row)
    const hidden = isHidden(row)
    const previous = counts.get(facet.key)
    if (previous) {
      previous.count += 1
      previous.allClosed = previous.allClosed && closed
      previous.allHidden = previous.allHidden && hidden
    } else {
      counts.set(facet.key, { ...facet, count: 1, allClosed: closed, allHidden: hidden })
    }
    if (facet.key.startsWith('app-bundle:')) {
      const name = processName(row)
      if (name) {
        const names = appProcesses.get(facet.key) ?? new Set<string>()
        names.add(name)
        appProcesses.set(facet.key, names)
      }
    }
  }
  for (const [key, names] of appProcesses) {
    const entry = counts.get(key)
    if (!entry || names.size === 0) continue
    const list = [...names].sort((a, b) => a.localeCompare(b, 'zh-CN', { numeric: true }))
    if (list.length > 1) {
      const shown = list.slice(0, MAX_APP_PROCESS_DETAIL).join('、')
      const suffix = list.length > MAX_APP_PROCESS_DETAIL ? ` 等 ${list.length} 个进程` : ''
      entry.detail = `${entry.detail}（含 ${list.length} 个进程：${shown}${suffix}）`
    } else if (list[0] !== entry.label) {
      entry.detail = `${entry.detail}（${list[0]}）`
    }
  }
  return [...counts.values()].sort((a, b) => a.label.localeCompare(b.label, 'zh-CN', { numeric: true }) || a.key.localeCompare(b.key))
}

export const filterZjFacet = (
  candidates: IConnectionsItem[], mode: ZjSidebarMode, selected: ZjConnectionFacet | null, resolve: ZjFacetResolver,
) => selected ? candidates.filter((row) => resolve(row, mode).key === selected.key) : candidates

// 路径信息后来补全时继续识别原来仅有名称的选择（仅当有唯一匹配，绝不合并同名的多个路径）。
export const reconcileZjFacetSelection = (
  selected: ZjConnectionFacet | null, facets: ZjConnectionFacetCount[],
): ZjConnectionFacet | null => {
  if (!selected) return null
  const exact = facets.find((f) => f.key === selected.key)
  if (exact) return exact
  if (selected.key.startsWith('process-name:')) {
    const same = facets.filter((f) => f.kind === 'process' && f.label === selected.label)
    if (same.length === 1) return same[0]
  }
  return selected
}

/** 切换按 .app 聚合 / 按进程分开时，把原选中项平滑映射到新模式；多进程拆分无唯一对应时回到「所有」。 */
export const transitionZjClientGroupingSelection = (
  selected: ZjConnectionFacet | null,
  nextGroupByApp: boolean,
  identityPool: IConnectionsItem[],
): ZjConnectionFacet | null => {
  if (!selected) return null
  if (nextGroupByApp) {
    if (selected.key.startsWith('process-path:')) {
      const bundle = extractMacAppBundle(selected.key.slice('process-path:'.length))
      if (bundle) {
        return {
          key: `app-bundle:${bundle.bundlePath}`,
          label: bundle.appName,
          detail: bundle.bundlePath,
          kind: 'process',
        }
      }
    }
    return selected
  }
  if (selected.key.startsWith('app-bundle:')) {
    const appResolver = createZjFacetResolver(identityPool, { groupByApp: true })
    const splitResolver = createZjFacetResolver(identityPool, { groupByApp: false })
    const matches = new Map<string, ZjConnectionFacet>()
    for (const row of identityPool) {
      if (appResolver(row, 'client').key !== selected.key) continue
      const splitFacet = splitResolver(row, 'client')
      matches.set(splitFacet.key, splitFacet)
    }
    return matches.size === 1 ? (matches.values().next().value ?? null) : null
  }
  return selected
}

/** All 徽标数实体，不数连接；输入必须是本地搜索/选中项补零之前的候选分面。 */
export const countZjSidebarEntities = (facets: readonly ZjConnectionFacetCount[]) =>
  new Set(facets.filter((facet) => Number.isFinite(facet.count) && facet.count > 0).map((facet) => facet.key)).size
