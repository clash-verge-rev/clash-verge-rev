import { useSortable } from '@dnd-kit/react/sortable'
import { useTheme } from '@mui/material'
import { type CSSProperties, type ReactNode, useCallback } from 'react'

export interface SortableItemRenderProps {
  ref: (element: HTMLElement | null) => void
  handleRef: (element: HTMLElement | null) => void
  style: CSSProperties
}

interface SortableItemProps {
  id: string
  index: number
  group?: string
  disabled?: boolean
  measureElement?: (element: HTMLDivElement | null) => void
  dataIndex?: number
  style?: CSSProperties
  children: ReactNode | ((props: SortableItemRenderProps) => ReactNode)
}

export const SortableItem = (props: SortableItemProps) => {
  const {
    id,
    index,
    group,
    disabled,
    measureElement,
    dataIndex,
    children,
    style,
  } = props
  const { ref, handleRef, sortable, isDragging } = useSortable({
    id,
    index,
    group,
    disabled,
  })
  const theme = useTheme()
  const setRef = useCallback(
    (element: HTMLDivElement | null) => {
      handleRef(element?.querySelector('[data-sortable-handle]') ?? null)
      ref(element)
      measureElement?.(element)
    },
    [handleRef, ref, measureElement],
  )

  const mergedStyle: CSSProperties = {
    position: 'relative',
    borderRadius: 8,
    ...style,
    ...(sortable.transition && {
      transition: `${sortable.transition.duration ?? 300}ms ${sortable.transition.easing ?? 'ease'} transform`,
    }),
    ...(isDragging && {
      zIndex: 100,
      backgroundColor: theme.palette.background.paper,
    }),
  }

  if (typeof children === 'function') {
    return children({ ref, handleRef, style: mergedStyle })
  }

  return (
    <div ref={setRef} data-index={dataIndex} style={mergedStyle}>
      {children}
    </div>
  )
}
