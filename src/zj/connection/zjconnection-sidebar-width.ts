// ZJ 定制：侧栏首选宽度持久化，但实际显示宽度随窗口限制，不用缩窗结果覆盖用户偏好。
export const ZJ_SIDEBAR_DEFAULT_WIDTH = 224
export const ZJ_SIDEBAR_HANDLE_WIDTH = 8
export const ZJ_SIDEBAR_WIDTH_KEY = 'zjconnections.sidebar.width'
export const zjSidebarWidthBounds = (containerWidth: number) => {
  // 极窄窗口退化为约 38% 侧栏；正常窗口为右侧至少留 360px，侧栏最多 480px。
  const width = Number.isFinite(containerWidth) && containerWidth > 0 ? containerWidth : 1024
  const available = Math.max(0, width - ZJ_SIDEBAR_HANDLE_WIDTH)
  const mainMinimum = Math.min(360, available * 0.62)
  const max = Math.max(0, Math.floor(Math.min(480, available - mainMinimum)))
  return { min: Math.min(168, max), max }
}
export const clampZjSidebarWidth = (preferred: number, containerWidth: number) => {
  const { min, max } = zjSidebarWidthBounds(containerWidth)
  return Math.round(Math.max(min, Math.min(max, Number.isFinite(preferred) ? preferred : ZJ_SIDEBAR_DEFAULT_WIDTH)))
}
export const isZjSidebarWidth = (value: unknown): value is number =>
  typeof value === 'number' && Number.isFinite(value) && value > 0

// 尺寸均为 border-box；padding/滚动条必须从分配宽度内扣除，不能再加到 100% 外面。
export const ZJ_SIDEBAR_PADDING = 8
export const ZJ_SIDEBAR_SCROLLBAR = 8
export const zjSplitPaneTracks = (preferred: number, containerWidth: number) => {
  const sidebar = clampZjSidebarWidth(preferred, containerWidth)
  const handle = ZJ_SIDEBAR_HANDLE_WIDTH
  const container = Number.isFinite(containerWidth) && containerWidth > 0 ? containerWidth : 1024
  return {
    sidebar, handle, main: Math.max(0, container - sidebar - handle),
    content: Math.max(0, sidebar - ZJ_SIDEBAR_PADDING * 2),
    list: Math.max(0, sidebar - ZJ_SIDEBAR_PADDING * 2 - ZJ_SIDEBAR_SCROLLBAR),
    columns: `${sidebar}px ${handle}px minmax(0, 1fr)`,
  }
}
