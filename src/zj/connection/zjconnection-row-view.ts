import { useMemo, useRef } from 'react'

import { isIP, registrableDomain } from '@/zj/rules/zj-rule-utils'

import { getZjMergeCount, zjMergeDescription } from './zjconnection-merge'

const TRAFFIC_UNITS = ['B', 'KB', 'MB', 'GB', 'TB', 'PB', 'EB', 'ZB', 'YB']

export interface ConnectionRowView {
  id: string
  mergeCount: number
  mergeDescription: string
  host: string
  process: string
  network: string
  type: string
  chains: string
  rule: string
  time: string
  source: string
  destination: string
  uploadText: string
  downloadText: string
  uploadSpeedText: string
  downloadSpeedText: string
  upload: number
  download: number
  uploadSpeed: number
  downloadSpeed: number
  startTime: number
  searchableHost: string
  searchableDestinationIP: string
  searchableProcess: string
  /** ZJ 定制：主机拆成 前缀 / 主域名（加粗）/ :端口 */
  hostPrefix: string
  hostCore: string
  hostSuffix: string
  /** ZJ 定制：最终出口是 DIRECT / REJECT 时用来上色 */
  chainKind: ZjChainKind
}

export type ZjChainKind = 'direct' | 'reject' | null

/** ZJ 定制：chains 里第一个是最终节点（显示时倒过来，所以在最右边） */
export const getConnectionChainKind = (chains: string[] | undefined): ZjChainKind => {
  const last = (chains?.[0] ?? '').trim().toUpperCase()
  if (last === 'DIRECT') return 'direct'
  if (last.startsWith('REJECT')) return 'reject'
  return null
}

/**
 * ZJ 定制：把「主机:端口」拆成三段，主域名部分单独加粗。
 * 例如 44-courier.push.apple.com:5223 → '44-courier.push.' + 'apple.com' + ':5223'；IP 不拆。
 */
export const getConnectionHostParts = (connection: IConnectionsItem) => {
  const { metadata } = connection
  const suffix = `:${metadata.destinationPort}`
  const domain = metadata.host || ''
  if (!domain || isIP(domain)) {
    return { prefix: getConnectionHost(connection).slice(0, -suffix.length), core: '', suffix }
  }
  const trimmed = domain.replace(/\.$/, '')
  const core = registrableDomain(trimmed)
  const at = trimmed.length - core.length
  if (!core || at < 0 || trimmed.slice(at).toLowerCase() !== core) {
    return { prefix: domain, core: '', suffix }
  }
  return {
    prefix: trimmed.slice(0, at),
    core: trimmed.slice(at),
    suffix: domain.slice(trimmed.length) + suffix,
  }
}

export const formatConnectionTraffic = (value?: number) => {
  if (typeof value !== 'number') return 'NaN'

  const exp =
    value < 1
      ? 0
      : Math.min(Math.floor(Math.log2(value) / 10), TRAFFIC_UNITS.length - 1)
  const data = value / 1024 ** exp
  const text = Math.round(data) >= 1000 ? data.toFixed(0) : data.toPrecision(3)
  return `${text} ${TRAFFIC_UNITS[exp]}`
}

export const formatConnectionChains = (chains: string[]) => {
  let value = ''
  for (let i = chains.length - 1; i >= 0; i -= 1) {
    if (value) value += ' / '
    value += chains[i]
  }
  return value
}

export const getConnectionDestination = (connection: IConnectionsItem) => {
  const { metadata } = connection
  return metadata.destinationIP
    ? `${metadata.destinationIP}:${metadata.destinationPort}`
    : `${metadata.remoteDestination}:${metadata.destinationPort}`
}

export const getConnectionHost = (connection: IConnectionsItem) => {
  const { metadata } = connection
  const host =
    metadata.host || metadata.destinationIP || metadata.remoteDestination
  return `${host}:${metadata.destinationPort}`
}

export const getConnectionProcess = (connection: IConnectionsItem) => {
  const { metadata } = connection
  return metadata.process || metadata.processPath || ''
}

export const getConnectionRule = (connection: IConnectionsItem) => {
  const { rulePayload } = connection
  return rulePayload ? `${connection.rule}(${rulePayload})` : connection.rule
}

/**
 * ZJ 定制：按 mihomo 连接里的 rule 名（DomainSuffix、GeoSite、ProcessName、ProcessPathRegex…）
 * 判断是域名类还是进程类规则，用来给「规则」列上色；其它类型返回 null。
 */
export const getConnectionRuleKind = (
  rule: string | undefined,
): 'domain' | 'process' | null => {
  const name = (rule ?? '').toLowerCase().replace(/[^a-z]/g, '')
  if (name.startsWith('domain') || name === 'geosite') return 'domain'
  if (name.startsWith('process')) return 'process'
  return null
}

export const getConnectionSource = (connection: IConnectionsItem) => {
  const { metadata } = connection
  return `${metadata.sourceIP}:${metadata.sourcePort}`
}

export const getConnectionTypeLabel = (connection: IConnectionsItem) => {
  const { metadata } = connection
  return `${metadata.type}(${metadata.network})`
}

export const getConnectionStartTime = (connection: IConnectionsItem) =>
  Date.parse(connection.start || '') || 0

const createConnectionRowView = (connection: IConnectionsItem) => {
  const uploadSpeed = connection.curUpload ?? 0
  const downloadSpeed = connection.curDownload ?? 0

  return {
    id: connection.id,
    mergeCount: getZjMergeCount(connection),
    mergeDescription: zjMergeDescription(connection),
    host: getConnectionHost(connection),
    process: getConnectionProcess(connection),
    network: connection.metadata.network,
    type: connection.metadata.type,
    chains: formatConnectionChains(connection.chains),
    rule: getConnectionRule(connection),
    time: connection.start,
    source: getConnectionSource(connection),
    destination: getConnectionDestination(connection),
    uploadText: formatConnectionTraffic(connection.upload),
    downloadText: formatConnectionTraffic(connection.download),
    uploadSpeedText: `${formatConnectionTraffic(uploadSpeed)}/s`,
    downloadSpeedText: `${formatConnectionTraffic(downloadSpeed)}/s`,
    upload: connection.upload ?? 0,
    download: connection.download ?? 0,
    uploadSpeed,
    downloadSpeed,
    startTime: getConnectionStartTime(connection),
    searchableHost: connection.metadata.host || '',
    searchableDestinationIP: connection.metadata.destinationIP || '',
    searchableProcess: connection.metadata.process || '',
    ...(() => {
      const parts = getConnectionHostParts(connection)
      return { hostPrefix: parts.prefix, hostCore: parts.core, hostSuffix: parts.suffix }
    })(),
    chainKind: getConnectionChainKind(connection.chains),
  } satisfies ConnectionRowView
}

const sameConnectionRowView = (
  left: ConnectionRowView,
  right: ConnectionRowView,
) =>
  left.mergeCount === right.mergeCount &&
  left.mergeDescription === right.mergeDescription &&
  left.host === right.host &&
  left.process === right.process &&
  left.network === right.network &&
  left.type === right.type &&
  left.chains === right.chains &&
  left.rule === right.rule &&
  left.time === right.time &&
  left.source === right.source &&
  left.destination === right.destination &&
  left.uploadText === right.uploadText &&
  left.downloadText === right.downloadText &&
  left.uploadSpeedText === right.uploadSpeedText &&
  left.downloadSpeedText === right.downloadSpeedText &&
  left.upload === right.upload &&
  left.download === right.download &&
  left.uploadSpeed === right.uploadSpeed &&
  left.downloadSpeed === right.downloadSpeed &&
  left.searchableHost === right.searchableHost &&
  left.searchableDestinationIP === right.searchableDestinationIP &&
  left.searchableProcess === right.searchableProcess

export const useConnectionRowViews = (connections: IConnectionsItem[]) => {
  const previousRowsRef = useRef(new Map<string, ConnectionRowView>())
  const previousConnectionsRef = useRef(new Map<string, IConnectionsItem>())

  return useMemo(() => {
    const previousRows = previousRowsRef.current
    const previousConnections = previousConnectionsRef.current
    const nextRows = new Map<string, ConnectionRowView>()
    const nextConnections = new Map<string, IConnectionsItem>()
    const rows: ConnectionRowView[] = []

    connections.forEach((connection) => {
      nextConnections.set(connection.id, connection)

      const previousRow = previousRows.get(connection.id)
      const previousConnection = previousConnections.get(connection.id)

      let row: ConnectionRowView
      if (previousRow && previousConnection === connection) {
        row = previousRow
      } else {
        const nextRow = createConnectionRowView(connection)
        row =
          previousRow && sameConnectionRowView(previousRow, nextRow)
            ? previousRow
            : nextRow
      }

      nextRows.set(connection.id, row)
      rows.push(row)
    })

    previousRowsRef.current = nextRows
    previousConnectionsRef.current = nextConnections
    return rows
  }, [connections])
}
