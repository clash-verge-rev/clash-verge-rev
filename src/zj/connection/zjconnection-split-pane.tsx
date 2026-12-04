// ZJ 定制：持久化的可调宽侧栏；指针捕获、键盘调整、随窗口约束，不影响表格列宽/排序。
import { Box } from '@mui/material'
import { useCallback, useEffect, useRef, useState, type ReactNode } from 'react'

import { useZjSetting } from '@/zj/settings/zj-settings'

import { clampZjSidebarWidth, isZjSidebarWidth, ZJ_SIDEBAR_DEFAULT_WIDTH, ZJ_SIDEBAR_WIDTH_KEY, zjSidebarWidthBounds, zjSplitPaneTracks } from './zjconnection-sidebar-width'

export const ZjConnectionSplitPane = ({ sidebar, children }: { sidebar: ReactNode; children: ReactNode }) => {
  const [preferredWidth, setPreferredWidth] = useZjSetting(ZJ_SIDEBAR_WIDTH_KEY, ZJ_SIDEBAR_DEFAULT_WIDTH, isZjSidebarWidth)
  const [containerWidth, setContainerWidth] = useState(1024)
  const [dragging, setDragging] = useState(false)
  const observerRef = useRef<ResizeObserver | null>(null)
  const containerRef = useRef<HTMLDivElement | null>(null)
  const dragRef = useRef<{ id: number; x: number; width: number } | null>(null)
  const setContainer = useCallback((element: HTMLDivElement | null) => {
    observerRef.current?.disconnect()
    containerRef.current = element
    if (!element) return
    setContainerWidth(element.clientWidth)
    observerRef.current = new ResizeObserver(() => setContainerWidth(element.clientWidth))
    observerRef.current.observe(element)
  }, [])
  useEffect(() => () => { observerRef.current?.disconnect() }, [])
  const tracks = zjSplitPaneTracks(preferredWidth, containerWidth)
  const width = tracks.sidebar
  const bounds = zjSidebarWidthBounds(containerWidth)
  return (
    <Box ref={setContainer} sx={{ display: 'grid', gridTemplateColumns: tracks.columns, flex: 1, width: '100%', boxSizing: 'border-box', minHeight: 0, minWidth: 0, overflow: 'hidden',
      userSelect: dragging ? 'none' : undefined, cursor: dragging ? 'col-resize' : undefined }}>
      <Box sx={{ width: '100%', boxSizing: 'border-box', minWidth: 0, minHeight: 0, display: 'flex', overflow: 'hidden' }}>{sidebar}</Box>
      <Box role="separator" aria-label="调整客户端/主机名侧栏宽度" aria-orientation="vertical"
        aria-valuemin={Math.round(bounds.min)} aria-valuemax={Math.round(bounds.max)} aria-valuenow={width}
        aria-valuetext={`${width} 像素`} tabIndex={0} title="拖动调整侧栏宽度；方向键调整，双击恢复默认"
        onPointerDown={(event) => {
          if (event.button !== 0 || !event.isPrimary) return
          event.preventDefault()
          event.currentTarget.focus()
          event.currentTarget.setPointerCapture(event.pointerId)
          dragRef.current = { id: event.pointerId, x: event.clientX, width }
          setDragging(true)
        }}
        onPointerMove={(event) => {
          const current = dragRef.current
          if (!current || current.id !== event.pointerId) return
          event.preventDefault()
          setPreferredWidth(clampZjSidebarWidth(current.width + event.clientX - current.x, containerRef.current?.clientWidth ?? containerWidth))
        }}
        onPointerUp={(event) => {
          if (dragRef.current?.id !== event.pointerId) return
          dragRef.current = null
          setDragging(false)
          if (event.currentTarget.hasPointerCapture(event.pointerId)) event.currentTarget.releasePointerCapture(event.pointerId)
        }}
        onPointerCancel={() => { dragRef.current = null; setDragging(false) }}
        onLostPointerCapture={() => { dragRef.current = null; setDragging(false) }}
        onDoubleClick={() => setPreferredWidth(ZJ_SIDEBAR_DEFAULT_WIDTH)}
        onKeyDown={(event) => {
          const step = event.shiftKey ? 40 : 10
          let next: number
          if (event.key === 'ArrowLeft') next = width - step
          else if (event.key === 'ArrowRight') next = width + step
          else if (event.key === 'Home') next = bounds.min
          else if (event.key === 'End') next = bounds.max
          else return
          event.preventDefault()
          setPreferredWidth(clampZjSidebarWidth(next, containerWidth))
        }}
        sx={{ width: '100%', boxSizing: 'border-box', minWidth: 0, overflow: 'hidden', cursor: 'col-resize', touchAction: 'none', position: 'relative', outline: 'none',
          '&::after': { content: '""', position: 'absolute', left: '50%', transform: 'translateX(-50%)', top: 0, bottom: 0,
            width: dragging ? 3 : 1, bgcolor: dragging ? 'primary.main' : 'divider', transition: 'width 100ms, background-color 100ms' },
          '&:hover::after, &:focus-visible::after': { width: 3, bgcolor: 'primary.main' },
        }} />
      <Box sx={{ display: 'flex', flexDirection: 'column', boxSizing: 'border-box', overflow: 'hidden', minWidth: 0, minHeight: 0 }}>{children}</Box>
    </Box>
  )
}
