// ZJ 定制：先逐连接筛选，再 O(n) 合并展示；不修改采集记录/编号，也不批量断开连接。
import { normalizeZjFacetHost } from './zjconnection-sidebar-model'
import type { ZjConnStatusInfo, ZjStatusOf } from './zjconnection-status'

export const ZJ_MERGE_KEY = 'zjconnections.mergeSame'
export const ZJ_MERGE_DEFAULT = false
export const ZJ_MERGE_DISCONNECT_HELP = '合并项请先取消合并后断开'
export const ZJ_MERGE_HELP = '仅合并已通过当前筛选的相同连接：主机/端口、进程路径/名称、完整有序链路（含策略组）、规则及其值、源 IP、目标 IP/端口、网络/入站类型和状态相同。忽略源临时端口、UUID、开始时间和流量。数量为成员数；流量/速度相加，时间取最新，ID 取最小成员序号。标签和侧栏仍按原始连接计数。'

export interface ZjMergeInfo {
  members: readonly IConnectionsItem[]
  representative: IConnectionsItem
  sequence: number
  status: ZjConnStatusInfo
}
export type ZjDisplayConnection = IConnectionsItem & { zjMerge?: ZjMergeInfo }
export const getZjMerge = (row: IConnectionsItem) => (row as ZjDisplayConnection).zjMerge
export const getZjMergeCount = (row: IConnectionsItem) => getZjMerge(row)?.members.length ?? 1
export const canDisconnectZjConnection = (row: IConnectionsItem) => getZjMergeCount(row) === 1
export const zjMergeDescription = (row: IConnectionsItem) => {
  const merge = getZjMerge(row)
  return merge ? `合并 ${merge.members.length} 条可见连接；代表连接 ${merge.representative.id}（最小序号 ${merge.sequence}）。列表流量/速度是合计、时间取最新；源地址显示代表连接的 IP:端口（不是所有成员的共同端口），源临时端口仍不参与合并。点击详情查看代表记录和成员 ID。${ZJ_MERGE_DISCONNECT_HELP}。` : '原始连接，数量 1'
}

const text = (value: unknown) => typeof value === 'string' && value.trim() ? value.trim() : null
const exact = (value: unknown) => typeof value === 'string' && value.length ? value : null
const lower = (value: unknown) => text(value)?.toLowerCase() ?? null
const port = (value: unknown) => (typeof value === 'number' && Number.isFinite(value) ? String(value) : text(value))?.replace(/^0+(?=\d)/, '') ?? null
const endpoint = (value: unknown, fallbackPort: unknown) => {
  const raw = text(value)
  if (!raw) return null // 不把未知 host 和已知目标 IP 冒充同一个主机名。
  const embeddedPort = raw.startsWith('[') ? /^\[[^\]]+\]:(\d+)$/.exec(raw)?.[1]
    : (raw.match(/:/g) ?? []).length === 1 ? /:(\d+)$/.exec(raw)?.[1] : undefined
  return [normalizeZjFacetHost(raw), port(embeddedPort ?? fallbackPort)]
}

/** 未知字段用 null 占位，不与已知字段碰撞；代理名字/链路顺序/规则 payload 保持精确。 */
export const zjConnectionMergeKey = (row: IConnectionsItem, status: ZjConnStatusInfo) => {
  const m = row.metadata
  const extra = m as unknown as Record<string, unknown>
  const r = row as unknown as Record<string, unknown>
  let reason = status.message ?? null
  if (reason && m.sourceIP && m.sourcePort) {
    for (const source of [`${m.sourceIP}:${m.sourcePort}`, `[${m.sourceIP}]:${m.sourcePort}`]) reason = reason.split(source).join(`${m.sourceIP}:<源临时端口>`)
  }
  return JSON.stringify([
    endpoint(m.host, m.destinationPort),
    [exact(m.processPath), exact(m.process)],
    row.chains ?? null, [exact(r.policy), exact(r.ruleTarget), exact(r.proxy)],
    [text(row.rule) ? row.rule.replace(/[-_]/g, '').toLowerCase() : null, row.rulePayload ?? null],
    lower(m.sourceIP), lower(m.destinationIP), endpoint(m.remoteDestination, m.destinationPort), port(m.destinationPort),
    lower(m.network), lower(m.type), status.status, reason,
    // 核心若提供这些入站/特殊策略信息，也不能混为同一条。
    ...['inboundIP', 'inboundPort', 'inboundName', 'inboundUser', 'uid', 'processUid', 'specialProxy', 'specialRules', 'dscp'].map((key) => extra[key] ?? null),
  ])
}
const number = (value: number | undefined) => Number.isFinite(value) ? Math.max(0, value ?? 0) : 0
const start = (row: IConnectionsItem) => Date.parse(row.start) || 0

export const mergeZjConnections = (
  rows: IConnectionsItem[], enabled: boolean, statusOf: ZjStatusOf, sequenceOf: (id: string) => number,
): IConnectionsItem[] => {
  if (!enabled) return rows // 取消合并精确恢复原始对象、UUID 与序号。
  const groups = new Map<string, {
    members: IConnectionsItem[]; representative: IConnectionsItem; sequence: number; status: ZjConnStatusInfo
    latest: IConnectionsItem; upload: number; download: number; curUpload: number; curDownload: number
  }>()
  const seen = new Set<string>()
  for (const row of rows) {
    if (seen.has(row.id)) continue
    seen.add(row.id)
    const status = statusOf(row)
    const key = zjConnectionMergeKey(row, status)
    const seq = sequenceOf(row.id)
    let group = groups.get(key)
    if (!group) {
      group = { members: [], representative: row, sequence: seq, status, latest: row, upload: 0, download: 0, curUpload: 0, curDownload: 0 }
      groups.set(key, group)
    }
    group.members.push(row)
    if (seq < group.sequence || (seq === group.sequence && row.id.localeCompare(group.representative.id) < 0)) {
      group.representative = row
      group.sequence = seq
      group.status = status
    }
    if (start(row) > start(group.latest)) group.latest = row
    group.upload += number(row.upload)
    group.download += number(row.download)
    group.curUpload += number(row.curUpload)
    group.curDownload += number(row.curDownload)
  }
  return [...groups.values()].map((group): ZjDisplayConnection => group.members.length === 1 ? group.members[0] : ({
    ...group.representative,
    // 源地址沿用与详情相同的代表记录（含源端口），悬停说明这是代表而非共同端口。
    metadata: { ...group.representative.metadata },
    start: group.latest.start, upload: group.upload, download: group.download,
    curUpload: group.curUpload, curDownload: group.curDownload,
    zjMerge: { members: group.members, representative: group.representative, sequence: group.sequence, status: group.status },
  }))
}
