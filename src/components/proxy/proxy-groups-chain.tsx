import { DragDropProvider } from '@dnd-kit/react'
import { ExpandMoreRounded } from '@mui/icons-material'
import {
  Alert,
  Box,
  Chip,
  IconButton,
  Menu,
  MenuItem,
  Snackbar,
  Typography,
} from '@mui/material'
import { useTheme } from '@mui/material/styles'
import {
  type Key,
  type MouseEvent,
  type RefObject,
  useMemo,
  useState,
} from 'react'
import { useTranslation } from 'react-i18next'

import { useProxiesData } from '@/providers/app-data-context'
import type {
  ChainAction,
  ProxyChain_Serialize as SavedChain,
} from '@/services/bindings'
import { setProxyChain } from '@/services/cmds'
import { mutate } from '@/services/mutate'
import {
  chainDraftKey,
  findCurrentGroupMember,
  isChainActive,
  hasDialerChain,
  type ProxyGroupView,
  type ProxyNodeView,
  type ResolvedProxyMember,
} from '@/types/proxy-view'

import { ScrollTopButton } from '../layout/scroll-top-button'

import { ProxyChain } from './proxy-chain'
import { ProxyRender } from './proxy-render'
import type { HeadState } from './use-head-state'
import {
  PROXY_GROUP_HEADER_SENSORS,
  useProxyGroupHeaderLayout,
} from './use-proxy-group-header-layout'
import type { IRenderItem } from './use-render-list'

// ---- Types ----

type VirtualListItem = {
  key: Key
  index: number
  start: number
  end: number
}

type ProxyGroupOption = ProxyGroupView

// ---- Props ----

interface ChainRuleHeaderProps {
  title: string
  selectLabel: string
  currentGroup: ProxyGroupOption | null
  canSelectGroup: boolean
  onMenuOpen: (event: MouseEvent<HTMLElement>) => void
}

interface GroupSelectMenuProps {
  anchorEl: HTMLElement | null
  groups: ProxyGroupOption[]
  selectedGroup: string | null
  emptyText: string
  nodeCountLabel: (count: number) => string
  onClose: () => void
  onSelect: (groupName: string) => void
}

interface ProxyGroupsChainProps {
  mode: string
  profileUid: string
  saved?: SavedChain
  onExitChainMode: () => void
  availableGroups: ProxyGroupView[]
  activeSelectedGroup: string
  showScrollTop: boolean

  // Virtual list data (from parent's virtualizer)
  parentRef: RefObject<HTMLDivElement | null>
  totalSize: number
  virtualItems: VirtualListItem[]
  renderList: IRenderItem[]
  activeStickyIndex: number | null
  measureElement: (node: Element | null) => void

  // Shared callbacks
  onCheckAll: (groupName: string) => void
  onHeadState: (groupName: string, patch: Partial<HeadState>) => void
  onLocation: (groupName: string) => void
  onGroupSelect: (groupName: string) => void
  onScrollToTop: () => void
}

// ---- Sub-components ----

function ChainRuleHeader({
  title,
  selectLabel,
  currentGroup,
  canSelectGroup,
  onMenuOpen,
}: ChainRuleHeaderProps) {
  return (
    <Box sx={{ borderBottom: '1px solid', borderColor: 'divider' }}>
      <Box
        sx={{
          px: 2,
          py: 1.5,
          borderBottom: '1px solid',
          borderColor: 'divider',
          display: 'flex',
          alignItems: 'center',
          justifyContent: 'space-between',
        }}
      >
        <Box sx={{ display: 'flex', alignItems: 'center', gap: 2 }}>
          <Typography variant="h6" sx={{ fontWeight: 600, fontSize: '16px' }}>
            {title}
          </Typography>

          {currentGroup && (
            <Chip
              size="small"
              label={`${currentGroup.name} (${currentGroup.type})`}
              variant="outlined"
              sx={{
                fontSize: '12px',
                maxWidth: '200px',
                '& .MuiChip-label': {
                  overflow: 'hidden',
                  textOverflow: 'ellipsis',
                  whiteSpace: 'nowrap',
                },
              }}
            />
          )}
        </Box>

        {canSelectGroup && (
          <IconButton
            size="small"
            onClick={onMenuOpen}
            sx={{
              border: '1px solid',
              borderColor: 'divider',
              borderRadius: '4px',
              padding: '4px 8px',
            }}
          >
            <Typography variant="body2" sx={{ mr: 0.5, fontSize: '12px' }}>
              {selectLabel}
            </Typography>
            <ExpandMoreRounded fontSize="small" />
          </IconButton>
        )}
      </Box>
    </Box>
  )
}

function GroupSelectMenu({
  anchorEl,
  groups,
  selectedGroup,
  emptyText,
  nodeCountLabel,
  onClose,
  onSelect,
}: GroupSelectMenuProps) {
  return (
    <Menu
      anchorEl={anchorEl}
      open={Boolean(anchorEl)}
      onClose={onClose}
      slotProps={{
        paper: {
          sx: {
            maxHeight: 300,
            minWidth: 200,
          },
        },
      }}
    >
      {groups.map((group) => (
        <MenuItem
          key={group.name}
          onClick={() => onSelect(group.name)}
          selected={selectedGroup === group.name}
          sx={{ fontSize: '14px', py: 1 }}
        >
          <Box
            sx={{
              display: 'flex',
              flexDirection: 'column',
              alignItems: 'flex-start',
            }}
          >
            <Typography variant="body2" sx={{ fontWeight: 500 }}>
              {group.name}
            </Typography>
            <Typography variant="caption" color="text.secondary">
              {group.type} · {nodeCountLabel(group.members.length)}
            </Typography>
          </Box>
        </MenuItem>
      ))}

      {groups.length === 0 && (
        <MenuItem disabled>
          <Typography variant="body2" color="text.secondary">
            {emptyText}
          </Typography>
        </MenuItem>
      )}
    </Menu>
  )
}

function ProxyVirtualList({
  parentRef,
  height,
  totalSize,
  virtualItems,
  renderList,
  activeStickyIndex,
  isChainMode,
  measureElement,
  onLocation,
  onCheckAll,
  onHeadState,
  onChangeProxy,
}: {
  parentRef: RefObject<HTMLDivElement | null>
  height: string
  totalSize: number
  virtualItems: VirtualListItem[]
  renderList: IRenderItem[]
  activeStickyIndex: number | null
  isChainMode?: boolean
  measureElement: (node: Element | null) => void
  onLocation: (groupName: string) => void
  onCheckAll: (groupName: string) => void
  onHeadState: (groupName: string, patch: Partial<HeadState>) => void
  onChangeProxy: (group: ProxyGroupView, member: ResolvedProxyMember) => void
}) {
  const theme = useTheme()
  const stickyBackground =
    theme.palette.mode === 'dark' ? '#1e1f27' : 'var(--background-color)'

  return (
    <div ref={parentRef} style={{ height, overflow: 'auto' }}>
      <div style={{ height: totalSize, position: 'relative' }}>
        {virtualItems.map((virtualItem) => (
          <div
            key={virtualItem.key}
            data-index={virtualItem.index}
            ref={measureElement}
            style={{
              position:
                virtualItem.index === activeStickyIndex ? 'sticky' : 'absolute',
              top: 0,
              left: 0,
              zIndex: virtualItem.index === activeStickyIndex ? 5 : undefined,
              display:
                virtualItem.index === activeStickyIndex
                  ? 'flow-root'
                  : undefined,
              backgroundColor:
                virtualItem.index === activeStickyIndex
                  ? stickyBackground
                  : undefined,
              width: '100%',
              transform:
                virtualItem.index === activeStickyIndex
                  ? undefined
                  : `translateY(${virtualItem.start}px)`,
            }}
          >
            <ProxyRender
              item={renderList[virtualItem.index]}
              onLocation={onLocation}
              onCheckAll={onCheckAll}
              onHeadState={onHeadState}
              onChangeProxy={onChangeProxy}
              isChainMode={isChainMode}
            />
          </div>
        ))}
        <div style={{ height: 8 }} />
      </div>
    </div>
  )
}

// ---- Main Chain Component ----

export function ProxyGroupsChain(props: ProxyGroupsChainProps) {
  const { t } = useTranslation()
  const {
    mode,
    profileUid,
    saved,
    onExitChainMode,
    availableGroups,
    activeSelectedGroup,
    showScrollTop,
    parentRef,
    totalSize,
    virtualItems,
    renderList,
    activeStickyIndex,
    measureElement,
    onCheckAll,
    onHeadState,
    onLocation,
    onGroupSelect,
    onScrollToTop,
  } = props
  const { proxyView } = useProxiesData()
  const { onDragEnd: onHeaderDragEnd } = useProxyGroupHeaderLayout()

  const draftKey = chainDraftKey(profileUid, activeSelectedGroup, saved)
  const [nodes, setNodes] = useState<string[]>(() => {
    try {
      const draft = localStorage.getItem(draftKey)
      return draft ? JSON.parse(draft) : (saved?.nodes ?? [])
    } catch {
      return saved?.nodes ?? []
    }
  })
  const [pending, setPending] = useState(false)
  const candidates = useMemo(() => {
    const result = new Map<string, ProxyNodeView>()
    for (const item of renderList) {
      for (const { member } of item.memberCol ??
        (item.member ? [item.member] : [])) {
        if (member.kind === 'node') result.set(member.node.name, member.node)
      }
    }
    return result
  }, [renderList])
  const group =
    mode === 'global'
      ? proxyView?.global
      : availableGroups.find((group) => group.name === activeSelectedGroup)
  const selected =
    proxyView && group && findCurrentGroupMember(proxyView, group)?.member
  const active = !!saved && isChainActive(group ?? undefined, saved)
  const matchesSaved = (draft: string[]) =>
    saved?.nodes.length === draft.length &&
    saved.nodes.every((name, index) => name === draft[index])
  const unchanged = matchesSaved(nodes)
  const unavailable =
    nodes.some((name) => !candidates.has(name)) ||
    (!!proxyView &&
      active &&
      unchanged &&
      selected?.kind === 'node' &&
      !hasDialerChain(proxyView, selected.node, nodes))

  const edit = (next: string[]) => {
    if (pending) return
    setNodes(next)
    if (matchesSaved(next)) localStorage.removeItem(draftKey)
    else localStorage.setItem(draftKey, JSON.stringify(next))
  }
  const apply = async (action: ChainAction) => {
    if (pending) return
    if (!saved && action === 'delete') {
      setNodes([])
      localStorage.removeItem(draftKey)
      return
    }
    setPending(true)
    try {
      await mutate(
        () => setProxyChain(profileUid, [activeSelectedGroup], action),
        {
          id: `select-proxy-node:${activeSelectedGroup}`,
          onFulfilled: () => {
            if (action !== 'disconnect') localStorage.removeItem(draftKey)
            if (action === 'delete') setNodes([])
            else if (typeof action === 'object') setNodes(action.connect)
          },
        },
      )
    } finally {
      setPending(false)
    }
  }

  const [ruleMenuAnchor, setRuleMenuAnchor] = useState<null | HTMLElement>(null)
  const [duplicateWarning, setDuplicateWarning] = useState(false)

  const handleChangeProxy = (
    _group: ProxyGroupView,
    member: ResolvedProxyMember,
  ) => {
    if (member.kind !== 'node') return
    if (nodes.includes(member.node.name)) {
      setDuplicateWarning(true)
      return
    }
    edit([...nodes, member.node.name])
  }

  const handleCloseDuplicateWarning = () => setDuplicateWarning(false)
  const handleGroupMenuClose = () => setRuleMenuAnchor(null)

  // Render virtual list for chain mode
  const renderProxyList = (height: string) => (
    <DragDropProvider
      sensors={PROXY_GROUP_HEADER_SENSORS}
      onDragEnd={onHeaderDragEnd}
    >
      <ProxyVirtualList
        parentRef={parentRef}
        height={height}
        totalSize={totalSize}
        virtualItems={virtualItems}
        renderList={renderList}
        activeStickyIndex={activeStickyIndex}
        isChainMode
        measureElement={measureElement}
        onLocation={onLocation}
        onCheckAll={onCheckAll}
        onHeadState={onHeadState}
        onChangeProxy={handleChangeProxy}
      />
    </DragDropProvider>
  )

  const showGroupHeader = !!group

  return (
    <>
      <Box sx={{ display: 'flex', height: '100%', gap: 2 }}>
        <Box sx={{ flex: 1, position: 'relative' }}>
          {showGroupHeader && (
            <ChainRuleHeader
              title={t('proxies.page.rules.title')}
              selectLabel={t('proxies.page.rules.select')}
              currentGroup={group ?? null}
              canSelectGroup={mode === 'rule'}
              onMenuOpen={(event) => setRuleMenuAnchor(event.currentTarget)}
            />
          )}

          {renderList.length === 0 ? (
            <Typography color="text.secondary" sx={{ p: 2 }}>
              {t('proxies.page.empty.noProxies')}
            </Typography>
          ) : (
            renderProxyList(
              showGroupHeader ? 'calc(100% - 80px)' : 'calc(100% - 14px)',
            )
          )}
          <ScrollTopButton show={showScrollTop} onClick={onScrollToTop} />
        </Box>

        <Box sx={{ width: '400px', minWidth: '300px' }}>
          <ProxyChain
            nodes={nodes}
            candidates={candidates}
            onUpdateChain={edit}
            onApply={(action) => {
              apply(action).catch(() => {})
            }}
            pending={pending}
            saved={!!saved}
            activeNodes={active ? saved.nodes : undefined}
            changed={!unchanged}
            unavailable={unavailable}
            onExitChainMode={onExitChainMode}
          />
        </Box>
      </Box>

      <Snackbar
        open={duplicateWarning}
        autoHideDuration={3000}
        onClose={handleCloseDuplicateWarning}
        anchorOrigin={{ vertical: 'top', horizontal: 'center' }}
      >
        <Alert
          onClose={handleCloseDuplicateWarning}
          severity="warning"
          variant="filled"
        >
          {t('proxies.page.chain.duplicateNode')}
        </Alert>
      </Snackbar>

      <GroupSelectMenu
        anchorEl={ruleMenuAnchor}
        groups={availableGroups}
        selectedGroup={activeSelectedGroup}
        emptyText={t('proxies.page.empty.noAvailableGroups')}
        nodeCountLabel={(count) =>
          t('proxies.page.labels.nodeCount', { count })
        }
        onClose={handleGroupMenuClose}
        onSelect={(name) => {
          onGroupSelect(name)
          handleGroupMenuClose()
        }}
      />
    </>
  )
}
