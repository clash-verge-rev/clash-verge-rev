import { arrayMove, move } from '@dnd-kit/helpers'
import {
  DragDropProvider,
  type DragEndEvent,
  type DragOverEvent,
  KeyboardSensor,
  PointerSensor,
} from '@dnd-kit/react'
import { isSortable, isSortableOperation } from '@dnd-kit/react/sortable'
import { List } from '@mui/material'
import { useVirtualizer } from '@tanstack/react-virtual'
import {
  type Dispatch,
  type SetStateAction,
  type ReactNode,
  useRef,
  useState,
} from 'react'

import { BaseSearchBox, SortableItem } from '../base'

import { getGroupedMove, type GroupedVirtualItem } from './grouped-items'

interface GroupedVirtualListProps<T> {
  items: GroupedVirtualItem<T>[]
  renderItem: (entry: GroupedVirtualItem<T>) => ReactNode
  onReorder: Record<'prepend' | 'append', Dispatch<SetStateAction<T[]>>>
  onSearch: (match: (content: string) => boolean) => void
}

const GROUPED_LIST_SENSORS = [PointerSensor, KeyboardSensor]

export function GroupedVirtualList<T>(props: GroupedVirtualListProps<T>) {
  const { items: itemsProp, renderItem, onReorder, onSearch } = props
  const [drag, setDrag] = useState<{
    snapshot: GroupedVirtualItem<T>[]
    preview: GroupedVirtualItem<T>[]
  } | null>(null)
  const items = drag?.snapshot === itemsProp ? drag.preview : itemsProp
  const scrollRef = useRef<HTMLDivElement>(null)

  const virtualizer = useVirtualizer({
    count: items.length,
    getScrollElement: () => scrollRef.current,
    estimateSize: () => 56,
    overscan: 15,
    gap: 8,
    getItemKey: (index) => items[index]?.id ?? index,
  })

  const onDragStart = () => {
    setDrag({ snapshot: itemsProp, preview: itemsProp })
  }

  const onDragOver = (event: DragOverEvent) => {
    const { operation } = event
    if (!isSortableOperation(operation)) return

    const { source, target } = operation
    if (!source || !target) return

    const sourceEntry = items.find((entry) => entry.id === source.id)
    const targetEntry = items.find((entry) => entry.id === target.id)
    if (
      !sourceEntry ||
      !targetEntry ||
      sourceEntry.category !== targetEntry.category
    ) {
      event.preventDefault()
      return
    }

    setDrag((current) =>
      current?.snapshot === itemsProp
        ? { ...current, preview: move(current.preview, event) }
        : current,
    )
  }

  const onDragEnd = (event: DragEndEvent) => {
    const source = event.operation.source

    setDrag(null)
    if (event.canceled || !isSortable(source) || drag?.snapshot !== itemsProp)
      return

    const reorder = getGroupedMove(drag.snapshot, drag.preview, source.id)
    if (reorder) {
      onReorder[reorder.category]((list) =>
        arrayMove(list, reorder.from, reorder.to),
      )
    }
  }

  return (
    <List sx={{ width: '50%', padding: '0 10px' }}>
      <BaseSearchBox onSearch={onSearch} />
      <DragDropProvider
        sensors={GROUPED_LIST_SENSORS}
        onDragStart={onDragStart}
        onDragOver={onDragOver}
        onDragEnd={onDragEnd}
      >
        <div
          ref={scrollRef}
          style={{
            height: 'calc(100% - 24px)',
            marginTop: '8px',
            overflow: 'auto',
          }}
        >
          <div
            style={{
              height: virtualizer.getTotalSize(),
              position: 'relative',
              marginRight: '4px',
            }}
          >
            {virtualizer.getVirtualItems().map((vi) => {
              const entry = items.at(vi.index)
              if (!entry) return null

              return (
                <SortableItem
                  key={vi.key}
                  id={entry.id}
                  index={vi.index}
                  disabled={entry.category === 'original'}
                  measureElement={virtualizer.measureElement}
                  dataIndex={vi.index}
                  style={{
                    position: 'absolute',
                    top: `${vi.start}px`,
                    left: 0,
                    width: '100%',
                  }}
                >
                  {renderItem(entry)}
                </SortableItem>
              )
            })}
          </div>
        </div>
      </DragDropProvider>
    </List>
  )
}
