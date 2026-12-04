// ZJ 定制：ZJ连接页「状态」列的判断
// - 已拒绝：最终出口是 REJECT / REJECT-DROP（包括从日志补出来的 REJECT 条目）
// - 出错：从 mihomo 拨号失败日志补出来的条目（这类请求 mihomo 不会建连接记录）
// - 进行中：当前活跃连接
// - 已关闭：其它（正常结束的连接）
import { getZjLogEntryInfo } from '@/zj/hooks/use-zj-reject-log'

import type { ZjChainKind } from './zjconnection-row-view'

export type ZjConnStatus = 'active' | 'closed' | 'error' | 'rejected'

export interface ZjConnStatusInfo {
  status: ZjConnStatus
  message?: string
}

export const ZJ_STATUS_LABEL: Record<ZjConnStatus, string> = {
  active: '进行中',
  closed: '已关闭',
  error: '出错',
  rejected: '已拒绝',
}

/** 按状态排序时的先后 */
export const ZJ_STATUS_RANK: Record<ZjConnStatus, number> = {
  active: 0,
  closed: 1,
  error: 2,
  rejected: 3,
}

export const getZjConnStatus = (
  id: string,
  chainKind: ZjChainKind,
  activeIds: ReadonlySet<string>,
): ZjConnStatusInfo => {
  const log = getZjLogEntryInfo(id)
  if (log) return log
  if (chainKind === 'reject') return { status: 'rejected' }
  return { status: activeIds.has(id) ? 'active' : 'closed' }
}

export type ZjStatusOf = (connection: IConnectionsItem) => ZjConnStatusInfo
