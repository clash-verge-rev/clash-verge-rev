import {
  DragDropProvider,
  PointerSensor,
  type DragEndEvent,
} from '@dnd-kit/react'
import { isSortable } from '@dnd-kit/react/sortable'
import { Add, NetworkCheck, ViewCompact } from '@mui/icons-material'
import { Box, IconButton, Tooltip, alpha, styled } from '@mui/material'
import { nanoid } from 'nanoid'
import { useEffect, useRef, useMemo, useCallback } from 'react'
import { useTranslation } from 'react-i18next'

import apple from '@/assets/image/test/apple.svg?raw'
import github from '@/assets/image/test/github.svg?raw'
import google from '@/assets/image/test/google.svg?raw'
import youtube from '@/assets/image/test/youtube.svg?raw'
import { SortableItem } from '@/components/base'
import { TestItem } from '@/components/test/test-item'
import { TestViewer, type TestViewerRef } from '@/components/test/test-viewer'
import { useLocalStorage } from '@/hooks/use-local-storage'
import { useVerge } from '@/hooks/use-verge'
import { emitTestAll } from '@/services/bus'
import { showNotice } from '@/services/notice-service'

import { EnhancedCard } from './enhanced-card'

const TEST_LIST_SENSORS = [PointerSensor]

const ScrollBox = styled(Box)(({ theme }) => ({
  maxHeight: '180px',
  overflowY: 'auto',
  overflowX: 'hidden',
  '&::-webkit-scrollbar': {
    width: '6px',
  },
  '&::-webkit-scrollbar-thumb': {
    backgroundColor: alpha(theme.palette.text.primary, 0.2),
    borderRadius: '3px',
  },
}))

const DEFAULT_TEST_LIST = [
  {
    uid: nanoid(),
    name: 'Apple',
    url: 'https://www.apple.com',
    icon: apple,
  },
  {
    uid: nanoid(),
    name: 'GitHub',
    url: 'https://www.github.com',
    icon: github,
  },
  {
    uid: nanoid(),
    name: 'Google',
    url: 'https://www.google.com',
    icon: google,
  },
  {
    uid: nanoid(),
    name: 'YouTube',
    url: 'https://www.youtube.com',
    icon: youtube,
  },
]

export const TestCard = () => {
  const { t } = useTranslation()
  const { verge, mutateVerge, patchVerge } = useVerge()
  const [compact, setCompact] = useLocalStorage('test-card-compact', false)
  const viewerRef = useRef<TestViewerRef>(null)

  const testList = useMemo(() => {
    return verge?.test_list ?? DEFAULT_TEST_LIST
  }, [verge?.test_list])

  const onTestListItemChange = useCallback(
    (uid: string, patch?: Partial<IVergeTestItem>) => {
      if (!patch) {
        mutateVerge()
        return
      }

      const newList = testList.map((x) =>
        x.uid === uid ? { ...x, ...patch } : x,
      )

      mutateVerge((prev) => ({ ...prev, test_list: newList }))
    },
    [testList, mutateVerge],
  )

  const onDeleteTestListItem = useCallback(
    (uid: string) => {
      const newList = testList.filter((x) => x.uid !== uid)
      patchVerge({ test_list: newList }).catch(showNotice.error)
      mutateVerge((prev) => ({ ...prev, test_list: newList }))
    },
    [testList, patchVerge, mutateVerge],
  )

  const onDragEnd = useCallback(
    async (event: DragEndEvent) => {
      const { operation, canceled } = event
      const { source, target } = operation

      if (canceled || !target || !isSortable(source)) return

      const { index: newIndex, initialIndex: oldIndex } = source.sortable
      if (
        oldIndex < 0 ||
        newIndex < 0 ||
        oldIndex >= testList.length ||
        newIndex >= testList.length ||
        oldIndex === newIndex
      ) {
        return
      }

      const activeId = testList[oldIndex].uid
      const overId = testList[newIndex].uid

      if (activeId == null || overId == null || activeId === overId) return

      const newList = [...testList]
      const [removed] = newList.splice(oldIndex, 1)
      newList.splice(newIndex, 0, removed)

      mutateVerge((prev) => ({ ...prev, test_list: newList }))
      const patchFn = () => {
        patchVerge({ test_list: newList }).catch(showNotice.error)
      }
      if (window.requestIdleCallback) {
        window.requestIdleCallback(patchFn)
      } else {
        setTimeout(patchFn, 0)
      }
    },
    [testList, mutateVerge, patchVerge],
  )

  useEffect(() => {
    if (verge && !verge.test_list) {
      patchVerge({ test_list: DEFAULT_TEST_LIST }).catch(showNotice.error)
    }
  }, [verge, patchVerge])

  const renderTestItems = useMemo(
    () => (
      <Box
        sx={{
          mb: compact ? 0 : 1.5,
          display: 'grid',
          gridTemplateColumns: `repeat(auto-fill, minmax(${compact ? 68 : 80}px, 1fr))`,
          gap: compact ? 0.5 : 1,
          px: 1,
        }}
      >
        {testList.map((item, index) => (
          <SortableItem key={item.uid} id={item.uid!} index={index}>
            <TestItem
              compact={compact}
              itemData={item}
              onEdit={() => viewerRef.current?.edit(item)}
              onDelete={onDeleteTestListItem}
            />
          </SortableItem>
        ))}
      </Box>
    ),
    [compact, testList, onDeleteTestListItem],
  )

  const handleTestAll = useCallback(() => {
    emitTestAll()
  }, [])

  const handleCreateTest = useCallback(() => {
    viewerRef.current?.create()
  }, [])

  return (
    <EnhancedCard
      title={t('home.components.tests.title')}
      icon={<NetworkCheck />}
      action={
        <Box sx={{ display: 'flex', gap: 1 }}>
          <Tooltip title={t('home.components.tests.compactView')} arrow>
            <IconButton
              size="small"
              aria-pressed={compact}
              color={compact ? 'primary' : 'default'}
              onClick={() => setCompact((current) => !current)}
            >
              <ViewCompact fontSize="small" />
            </IconButton>
          </Tooltip>
          <Tooltip title={t('tests.page.actions.testAll')} arrow>
            <IconButton size="small" onClick={handleTestAll}>
              <NetworkCheck fontSize="small" />
            </IconButton>
          </Tooltip>
          <Tooltip title={t('tests.modals.test.title.create')} arrow>
            <IconButton size="small" onClick={handleCreateTest}>
              <Add fontSize="small" />
            </IconButton>
          </Tooltip>
        </Box>
      }
    >
      <ScrollBox>
        <DragDropProvider sensors={TEST_LIST_SENSORS} onDragEnd={onDragEnd}>
          {renderTestItems}
        </DragDropProvider>
      </ScrollBox>

      <TestViewer ref={viewerRef} onChange={onTestListItemChange} />
    </EnhancedCard>
  )
}
