import { arrayMove } from '@dnd-kit/helpers'
import {
  DragDropProvider,
  KeyboardSensor,
  PointerSensor,
  type DragEndEvent,
} from '@dnd-kit/react'
import { isSortable } from '@dnd-kit/react/sortable'
import { DragIndicatorRounded } from '@mui/icons-material'
import {
  Button,
  Checkbox,
  Dialog,
  DialogActions,
  DialogContent,
  DialogTitle,
  FormControlLabel,
  IconButton,
  List,
  ListItem,
} from '@mui/material'
import { useLockFn } from 'ahooks'
import { useState } from 'react'
import { useTranslation } from 'react-i18next'

import { SortableItem } from '@/components/base'
import { useVerge } from '@/hooks/use-verge'
import { showNotice } from '@/services/notice-service'

import type { HomeCardId } from './home-card-order'

const SENSORS = [PointerSensor, KeyboardSensor]

interface HomeSettingsDialogProps {
  onClose: () => void
  homeCards: Record<string, boolean>
  homeCardOrder: HomeCardId[]
}

export const HomeSettingsDialog = ({
  onClose,
  homeCards,
  homeCardOrder,
}: HomeSettingsDialogProps) => {
  const { t } = useTranslation()
  const { patchVerge } = useVerge()
  const [cards, setCards] = useState(homeCards)
  const [order, setOrder] = useState(homeCardOrder)
  const [isSaving, setIsSaving] = useState(false)

  const labels = {
    profile: t('home.page.settings.cards.profile'),
    proxy: t('home.page.settings.cards.currentProxy'),
    network: t('home.page.settings.cards.network'),
    mode: t('home.page.settings.cards.proxyMode'),
    traffic: t('home.page.settings.cards.traffic'),
    test: t('home.page.settings.cards.tests'),
    ip: t('home.page.settings.cards.ip'),
    clashinfo: t('home.page.settings.cards.clashInfo'),
    systeminfo: t('home.page.settings.cards.systemInfo'),
  } satisfies Record<HomeCardId, string>

  const handleDragEnd = ({ operation, canceled }: DragEndEvent) => {
    const { source, target } = operation
    if (isSaving || canceled || !target || !isSortable(source)) return

    const { initialIndex: oldIndex, index: newIndex } = source.sortable
    if (
      oldIndex < 0 ||
      newIndex < 0 ||
      oldIndex >= order.length ||
      newIndex >= order.length ||
      oldIndex === newIndex
    ) {
      return
    }

    setOrder((previous) => arrayMove(previous, oldIndex, newIndex))
  }

  const handleSave = useLockFn(async () => {
    setIsSaving(true)
    try {
      await patchVerge({ home_cards: cards, home_card_order: order })
      onClose()
    } catch (error) {
      showNotice.error(error)
    } finally {
      setIsSaving(false)
    }
  })

  return (
    <Dialog
      open
      onClose={(event) => {
        // The drag sensors prevent Escape's default action when canceling a drag.
        if (
          !isSaving &&
          !('defaultPrevented' in event && event.defaultPrevented)
        ) {
          onClose()
        }
      }}
      maxWidth="xs"
      fullWidth
    >
      <DialogTitle>{t('home.page.settings.title')}</DialogTitle>
      <DialogContent>
        <DragDropProvider sensors={SENSORS} onDragEnd={handleDragEnd}>
          <List disablePadding>
            {order.map((id, index) => (
              <SortableItem key={id} id={id} index={index} disabled={isSaving}>
                {({ ref, handleRef, style }) => (
                  <ListItem
                    ref={ref}
                    style={style}
                    disableGutters
                    disablePadding
                  >
                    <FormControlLabel
                      sx={{ flex: 1, m: 0 }}
                      control={
                        <Checkbox
                          checked={cards[id] || false}
                          disabled={isSaving}
                          onChange={(_, checked) =>
                            setCards((previous) => ({
                              ...previous,
                              [id]: checked,
                            }))
                          }
                        />
                      }
                      label={labels[id]}
                    />
                    <IconButton
                      ref={handleRef}
                      size="small"
                      disabled={isSaving}
                      sx={{ cursor: 'grab', touchAction: 'none' }}
                      aria-label={t('home.page.settings.reorderCard', {
                        card: labels[id],
                      })}
                    >
                      <DragIndicatorRounded fontSize="small" />
                    </IconButton>
                  </ListItem>
                )}
              </SortableItem>
            ))}
          </List>
        </DragDropProvider>
      </DialogContent>
      <DialogActions>
        <Button onClick={onClose} disabled={isSaving}>
          {t('shared.actions.cancel')}
        </Button>
        <Button onClick={handleSave} loading={isSaving} color="primary">
          {t('shared.actions.save')}
        </Button>
      </DialogActions>
    </Dialog>
  )
}
