import { Accessibility } from '@dnd-kit/dom'
import { arrayMove } from '@dnd-kit/helpers'
import {
  DragDropProvider,
  type DragEndEvent,
  PointerSensor,
} from '@dnd-kit/react'
import { isSortable } from '@dnd-kit/react/sortable'
import { DragIndicatorRounded } from '@mui/icons-material'
import {
  Button,
  Dialog,
  DialogActions,
  DialogContent,
  DialogContentText,
  DialogTitle,
  IconButton,
  List,
  ListItem,
  ListItemText,
} from '@mui/material'
import {
  type KeyboardEvent,
  useId,
  useLayoutEffect,
  useRef,
  useState,
} from 'react'
import { useTranslation } from 'react-i18next'

import { SortableItem } from '@/components/base'

interface Props {
  name: string
  initialOrder: string[]
  canReset: boolean
  onApply: (order?: string[]) => void
  onClose: () => void
}

const sensors = [PointerSensor]

interface PriorityState {
  order: string[]
  keyboardDrag: { member: string; originalOrder: string[] } | null
}

export const FallbackPriorityDialog = ({
  name,
  initialOrder,
  canReset,
  onApply,
  onClose,
}: Props) => {
  const { t } = useTranslation()
  const descriptionId = useId()
  const [priority, setPriority] = useState<PriorityState>({
    order: initialOrder,
    keyboardDrag: null,
  })
  const { order, keyboardDrag } = priority
  const focusAfterMoveRef = useRef<HTMLButtonElement | null>(null)
  const changed = order.some((member, index) => member !== initialOrder[index])

  // Moving the row can remove focus from the handle in Chromium.
  useLayoutEffect(() => {
    const handle = focusAfterMoveRef.current
    focusAfterMoveRef.current = null
    handle?.focus()
  }, [priority])

  const onDragEnd = ({ operation, canceled }: DragEndEvent) => {
    const { source, target } = operation
    if (canceled || !target || !isSortable(source)) return

    const { initialIndex, index } = source.sortable
    if (initialIndex !== index) {
      setPriority((current) => ({
        ...current,
        order: arrayMove(current.order, initialIndex, index),
      }))
    }
  }

  const onHandleKeyDown = (
    event: KeyboardEvent<HTMLButtonElement>,
    member: string,
    index: number,
  ) => {
    const { currentTarget: handle, key } = event
    const isPickedUp = keyboardDrag?.member === member
    if (key === ' ' || key === 'Enter') {
      event.preventDefault()
      if (event.repeat) return
      setPriority({
        order,
        keyboardDrag: isPickedUp ? null : { member, originalOrder: order },
      })
      return
    }
    if (!isPickedUp) return

    if (key === 'Tab') {
      setPriority({ order, keyboardDrag: null })
    } else if (key === 'Escape') {
      event.stopPropagation()
      focusAfterMoveRef.current = handle
      setPriority({ order: keyboardDrag.originalOrder, keyboardDrag: null })
    } else if (key === 'ArrowUp' || key === 'ArrowDown') {
      event.preventDefault()
      const nextIndex = index + (key === 'ArrowUp' ? -1 : 1)
      if (nextIndex < 0 || nextIndex >= order.length) return
      focusAfterMoveRef.current = handle
      setPriority({ order: arrayMove(order, index, nextIndex), keyboardDrag })
    }
  }

  return (
    <Dialog open onClose={onClose} maxWidth="xs" fullWidth>
      <DialogTitle>
        {t('profiles.modals.groupsEditor.fallbackPriority.title', { name })}
      </DialogTitle>
      <DialogContent dividers>
        <DialogContentText id={descriptionId} sx={{ mb: 1 }}>
          {t('profiles.modals.groupsEditor.fallbackPriority.description')}
        </DialogContentText>
        <DragDropProvider
          sensors={sensors}
          plugins={(defaults) =>
            // The plugin would overwrite the keyboard handle's pressed state.
            defaults.filter((plugin) => plugin !== Accessibility)
          }
          onDragEnd={onDragEnd}
        >
          <List component="div" role="list" dense disablePadding>
            {order.map((member, index) => (
              <SortableItem
                key={member}
                id={member}
                index={index}
                disabled={order.length < 2 || keyboardDrag !== null}
              >
                <ListItem
                  component="div"
                  role="listitem"
                  aria-posinset={index + 1}
                  aria-setsize={order.length}
                  disableGutters
                  sx={{ gap: 1, borderBottom: 1, borderColor: 'divider' }}
                >
                  <IconButton
                    size="small"
                    color={
                      keyboardDrag?.member === member ? 'primary' : 'default'
                    }
                    disabled={order.length < 2}
                    data-sortable-handle
                    onKeyDown={(event) => onHandleKeyDown(event, member, index)}
                    aria-describedby={descriptionId}
                    aria-pressed={keyboardDrag?.member === member}
                    aria-keyshortcuts="Space Enter ArrowUp ArrowDown Escape"
                    sx={{ cursor: 'grab', touchAction: 'none' }}
                    aria-label={t(
                      'profiles.modals.groupsEditor.fallbackPriority.dragHandle',
                      { name: member },
                    )}
                  >
                    <DragIndicatorRounded fontSize="small" />
                  </IconButton>
                  <ListItemText
                    primary={member}
                    sx={{ overflowWrap: 'anywhere' }}
                  />
                </ListItem>
              </SortableItem>
            ))}
          </List>
        </DragDropProvider>
      </DialogContent>
      <DialogActions>
        {canReset && (
          <Button onClick={() => onApply()}>
            {t('shared.actions.resetToDefault')}
          </Button>
        )}
        <Button onClick={onClose}>{t('shared.actions.cancel')}</Button>
        <Button
          variant="contained"
          disabled={!changed || keyboardDrag !== null}
          onClick={() => onApply(order)}
        >
          {t('shared.actions.confirm')}
        </Button>
      </DialogActions>
    </Dialog>
  )
}
