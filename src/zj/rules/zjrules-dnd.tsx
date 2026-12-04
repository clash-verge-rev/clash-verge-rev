// ZJ 定制：ZJ 规则编辑器的拖动排序（@dnd-kit，和官方编辑器用的同一套）
// 规则可在分组内、跨分组拖动；分组标题可拖动调整分组顺序。只有拖动手柄能拖，点击规则照常打开编辑。
import { useDroppable } from '@dnd-kit/react'
import { useSortable } from '@dnd-kit/react/sortable'
import { useTheme } from '@mui/material'
import type { CSSProperties, ReactNode } from 'react'

export const ZJ_DND_RULE = 'zj-rule'
export const ZJ_DND_GROUP = 'zj-group'
/** 分组容器的碰撞优先级低于规则，拖到规则上时按规则位置插入，拖到空白/折叠的分组上时放进该分组 */
const GROUP_COLLISION_PRIORITY = 1

interface DragHandleProps {
  handleRef: (element: Element | null) => void
}

export const ZjSortableRule = ({
  id,
  index,
  group,
  disabled,
  children,
}: {
  id: string
  index: number
  group: string
  disabled: boolean
  children: (props: DragHandleProps) => ReactNode
}) => {
  const theme = useTheme()
  const { ref, handleRef, isDragging } = useSortable({
    id,
    index,
    group,
    type: ZJ_DND_RULE,
    accept: ZJ_DND_RULE,
    disabled,
  })
  const style: CSSProperties = {
    position: 'relative',
    borderRadius: 8,
    ...(isDragging && {
      zIndex: 100,
      backgroundColor: theme.palette.background.paper,
    }),
  }
  return (
    <div ref={ref} style={style}>
      {children({ handleRef })}
    </div>
  )
}

export const ZjSortableGroup = ({
  id,
  index,
  disabled,
  children,
}: {
  id: string
  index: number
  disabled: boolean
  children: (props: DragHandleProps) => ReactNode
}) => {
  const theme = useTheme()
  const { ref, handleRef, isDragging, isDropTarget } = useSortable({
    id,
    index,
    type: ZJ_DND_GROUP,
    accept: [ZJ_DND_GROUP, ZJ_DND_RULE],
    collisionPriority: GROUP_COLLISION_PRIORITY,
    disabled,
  })
  return (
    <div
      ref={ref}
      style={{
        position: 'relative',
        borderRadius: 8,
        marginBottom: 8,
        outline: isDropTarget ? `1px dashed ${theme.palette.primary.main}` : undefined,
        ...(isDragging && {
          zIndex: 100,
          backgroundColor: theme.palette.background.paper,
        }),
      }}
    >
      {children({ handleRef })}
    </div>
  )
}

/** 「未分组」固定在最后，不能拖动，但可以把规则拖进来 */
export const ZjUngroupedDropZone = ({
  id,
  disabled,
  children,
}: {
  id: string
  disabled: boolean
  children: ReactNode
}) => {
  const theme = useTheme()
  const { ref, isDropTarget } = useDroppable({
    id,
    type: ZJ_DND_GROUP,
    accept: ZJ_DND_RULE,
    collisionPriority: GROUP_COLLISION_PRIORITY,
    disabled,
  })
  return (
    <div
      ref={ref}
      style={{
        borderRadius: 8,
        marginBottom: 8,
        outline: isDropTarget ? `1px dashed ${theme.palette.primary.main}` : undefined,
      }}
    >
      {children}
    </div>
  )
}
