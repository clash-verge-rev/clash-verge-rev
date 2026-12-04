// ZJ 定制：界面编号不是核心 UUID；仅本次页面采集会话有效，过滤/排序/清空历史都不重编号。
import type { ZjConnectionsTab } from './zjconnection-filter'
import type { ZjStatusOf } from './zjconnection-status'

const startOf = (c: IConnectionsItem) => Date.parse(c.start) || 0
export class ZjConnectionSequence {
  private next = 1
  private ids = new Map<string, number>()
  private aliases = new Map<string, { time: number; log: boolean; number: number }>()
  assign(rows: IConnectionsItem[]) {
    for (const c of [...rows].sort((a, b) => startOf(a) - startOf(b) || a.id.localeCompare(b.id))) {
      if (this.ids.has(c.id)) continue
      const log = c.id.startsWith('zjlog-')
      const key = `${c.metadata.network}:${c.metadata.sourceIP}:${c.metadata.sourcePort}>${c.metadata.host || c.metadata.destinationIP}:${c.metadata.destinationPort}`
      const previous = this.aliases.get(key)
      const alias = previous && previous.log !== log && !!c.metadata.sourcePort && Math.abs(previous.time - startOf(c)) < 60_000
      const number = alias ? previous.number : this.next++
      this.ids.set(c.id, number)
      this.aliases.set(key, { time: startOf(c), log, number })
    }
  }
  get = (id: string) => this.ids.get(id) ?? 0
}

/** 按类别清理“历史”，与搜索/隐藏/Match 等显示筛选无关；真实活跃连接永远保留。 */
export const zjClearCategoryIds = (
  category: ZjConnectionsTab,
  rows: IConnectionsItem[],
  active: ReadonlySet<string>,
  statusOf: ZjStatusOf,
) => new Set(rows.filter((c) => !active.has(c.id) && category !== 'active' &&
  (category === 'all' || statusOf(c).status === category)).map((c) => c.id))

/** 新列插入默认位置，已保存的其它列顺序不重置。 */
export const reconcileZjColumnOrder = (stored: string[], base: string[]) => {
  const result = [...new Set(stored.filter((field) => base.includes(field)))]
  base.forEach((field, index) => {
    if (!result.includes(field)) {
      const position = field === 'sequence' && result.includes('status')
        ? result.indexOf('status') + 1
        : field === 'count' && result.includes('sequence') ? result.indexOf('sequence') + 1 : Math.min(index, result.length)
      result.splice(position, 0, field)
    }
  })
  return result
}

// 本次 App 前端会话；切换页面不重编号，也不让手动清掉的 ZJ 历史重新出现。
export const zjConnectionSequence = new ZjConnectionSequence()
export const zjClearedHistory = new Set<string>()
