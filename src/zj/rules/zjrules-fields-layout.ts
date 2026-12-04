// ZJ 定制：t40 明确将当前 187px 加倍为 374px；值继续独占下一行。
export const ZJ_RULE_TYPE_WIDTH = 374
/** 窄表单自动上下排列，避免加宽类型框后把“值”挤没；不依赖整个窗口的断点。 */
export const ZJ_RULE_TYPE_VALUE_LAYOUT = {
  display: 'grid', gridTemplateColumns: 'minmax(0, 1fr)', gap: 1.5, minWidth: 0,
} as const


/** 左侧编辑表单原为 content-box 38% + 20px padding。
 * 保留宽窗口原有比例，同时为 374px 类型框预留 20px padding 和 8px 滚动条。
 * 窄窗口最多占 52%，类型框仍由 max-width:100% 缩小，不挤出主列表。
 */
export const ZJ_RULE_EDITOR_FORM_LAYOUT = {
  width: `max(calc(38% + 20px), ${ZJ_RULE_TYPE_WIDTH + 28}px)`,
  maxWidth: '52%', minWidth: 0, flexShrink: 0, boxSizing: 'border-box',
} as const
