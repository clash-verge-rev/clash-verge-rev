// ZJ 定制：ZJ连接表格的表头单元格
// - 按住标题左右拖动可以调换列的顺序（@dnd-kit，移动超过几像素才算拖动，单击照常排序）
// - 右边缘是调整列宽的拖动条，画一条细竖线，鼠标移上去会高亮，方便找到
import { useSortable } from '@dnd-kit/react/sortable'
import { alpha, styled, useTheme } from '@mui/material/styles'
import type {
  MouseEvent as ReactMouseEvent,
  ReactNode,
  TouchEvent as ReactTouchEvent,
} from 'react'

export const ZJ_COLUMN_DND_TYPE = 'zjconnection-column'
const RESIZE_HIT_WIDTH = 9

interface Props {
  id: string
  index: number
  size: number
  minWidth: number
  maxWidth?: number
  align?: 'left' | 'right' | 'center'
  color: string
  children: ReactNode
  onSortClick: () => void
  onResizeMouseDown: (event: ReactMouseEvent<HTMLDivElement>) => void
  onResizeTouchStart: (event: ReactTouchEvent<HTMLDivElement>) => void
}

export const ZjConnectionHeaderCell = ({
  id,
  index,
  size,
  minWidth,
  maxWidth,
  align,
  color,
  children,
  onSortClick,
  onResizeMouseDown,
  onResizeTouchStart,
}: Props) => {
  const theme = useTheme()
  const { ref, handleRef, isDragging } = useSortable({
    id,
    index,
    type: ZJ_COLUMN_DND_TYPE,
    accept: ZJ_COLUMN_DND_TYPE,
  })
  return (
    <div
      ref={ref}
      style={{
        display: 'flex',
        alignItems: 'center',
        position: 'relative',
        boxSizing: 'border-box',
        flex: `0 0 ${size}px`,
        minWidth,
        maxWidth,
        fontSize: 13,
        fontWeight: 600,
        color,
        userSelect: 'none',
        backgroundColor: isDragging ? theme.palette.background.paper : undefined,
        zIndex: isDragging ? 3 : undefined,
      }}
    >
      <button
        ref={handleRef}
        type="button"
        title="单击排序；按住左右拖动可调换列的顺序"
        onClick={onSortClick}
        style={{
          flex: 1,
          minWidth: 0,
          display: 'flex',
          alignItems: 'center',
          justifyContent:
            align === 'right' ? 'flex-end' : align === 'center' ? 'center' : 'flex-start',
          gap: 4,
          padding: 8,
          border: 0,
          background: 'transparent',
          color: 'inherit',
          font: 'inherit',
          textAlign: align ?? 'left',
          cursor: isDragging ? 'grabbing' : 'pointer',
          whiteSpace: 'nowrap',
          overflow: 'hidden',
        }}
      >
        {children}
      </button>
      <ResizeHandle
        title="拖动调整列宽"
        onMouseDown={onResizeMouseDown}
        onTouchStart={onResizeTouchStart}
      />
    </div>
  )
}

const ResizeHandle = styled('div')(({ theme }) => ({
  cursor: 'col-resize',
  position: 'absolute',
  right: 0,
  top: 0,
  width: RESIZE_HIT_WIDTH,
  height: '100%',
  transform: 'translateX(50%)',
  zIndex: 1,
  display: 'flex',
  justifyContent: 'center',
  alignItems: 'center',
  '&::after': {
    content: '""',
    width: 1,
    height: '55%',
    borderRadius: 1,
    backgroundColor: theme.palette.divider,
    transition: 'background-color 120ms, width 120ms, height 120ms',
  },
  '&:hover::after, &:active::after': {
    width: 3,
    height: '80%',
    backgroundColor: alpha(theme.palette.primary.main, 0.8),
  },
}))
