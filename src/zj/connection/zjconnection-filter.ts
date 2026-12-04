// ZJ 定制：五个标签的独立分类；先统一过滤再分类，计数和实际列表保持一致。
import type { ZjStatusOf } from './zjconnection-status'

export const ZJ_CONNECTION_TABS = [
  { id: 'all', label: '全部' },
  { id: 'active', label: '活跃' },
  { id: 'rejected', label: '被拒绝' },
  { id: 'error', label: '出错' },
  { id: 'closed', label: '已关闭' },
] as const
export type ZjConnectionsTab = (typeof ZJ_CONNECTION_TABS)[number]['id']

export const filterZjConnections = (
  rows: IConnectionsItem[],
  options: {
    onlyMatch: boolean
    network: 'all' | 'tcp' | 'udp'
    search?: (text: string) => boolean
  },
) => rows.filter((c) => {
  if (options.onlyMatch && c.rule.toLowerCase() !== 'match') return false
  if (options.network !== 'all' && c.metadata.network !== options.network) return false
  const { host, destinationIP, process } = c.metadata
  return !options.search || [host, destinationIP, process].some((v) => options.search!(v || ''))
})

export const partitionZjConnections = (rows: IConnectionsItem[], statusOf: ZjStatusOf) => {
  const result: Record<ZjConnectionsTab, IConnectionsItem[]> = {
    all: [], active: [], rejected: [], error: [], closed: [],
  }
  const seen = new Set<string>()
  for (const c of rows) {
    if (seen.has(c.id)) continue
    seen.add(c.id)
    result.all.push(c)
    result[statusOf(c).status].push(c)
  }
  return result
}

// 只隐藏正常关闭（灰点）状态，不删除历史，不影响拒绝/出错；与 YAML hidden 的显示开关无关。
export const filterZjNormallyClosed = (rows: IConnectionsItem[], hideClosed: boolean, statusOf: ZjStatusOf) =>
  hideClosed ? rows.filter((row) => statusOf(row).status !== 'closed') : rows
