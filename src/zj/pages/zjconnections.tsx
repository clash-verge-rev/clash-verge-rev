import {
  DeleteForeverRounded,
  AddRounded,
  RuleRounded,
  TableChartRounded,
  TableRowsRounded,
  ViewColumnRounded,
} from '@mui/icons-material'
import {
  Box,
  Button,
  ButtonGroup,
  Fab,
  Divider,
  IconButton,
  Menu,
  MenuItem,
  Tooltip,
  Typography,
  Zoom,
  Dialog, DialogTitle, DialogContent, DialogActions, TextField,
} from '@mui/material'
import { useLockFn } from 'ahooks'
import { useCallback, useMemo, useRef, useState } from 'react'
import { useTranslation } from 'react-i18next'
import {
  closeAllConnections,
  closeConnection,
} from 'tauri-plugin-mihomo-api'

import {
  BaseEmpty,
  BasePage,
  BaseSearchBox,
  BaseStyledSelect,
  VirtualList,
} from '@/components/base'
import { useConnectionData } from '@/hooks/use-connection-data'
import { useTrafficData } from '@/hooks/use-traffic-data'
import { useVisibility } from '@/hooks/use-visibility'
import { mutate } from '@/services/mutate'
import { showNotice } from '@/services/notice-service'
import parseTraffic from '@/utils/parse-traffic'
import {
  ConnectionDetail,
  ConnectionDetailRef,
} from '@/zj/connection/zjconnection-detail'
import { filterZjConnections, filterZjNormallyClosed, partitionZjConnections, ZJ_CONNECTION_TABS, type ZjConnectionsTab } from '@/zj/connection/zjconnection-filter'
import { canDisconnectZjConnection, getZjMerge, getZjMergeCount, mergeZjConnections, ZJ_MERGE_DEFAULT, ZJ_MERGE_KEY, ZJ_MERGE_HELP, ZJ_MERGE_DISCONNECT_HELP } from '@/zj/connection/zjconnection-merge'
import { ConnectionRowItem } from '@/zj/connection/zjconnection-row-item'
import {
  getConnectionChainKind,
  getConnectionStartTime,
  useConnectionRowViews,
} from '@/zj/connection/zjconnection-row-view'
import { zjClearCategoryIds, zjConnectionSequence, zjClearedHistory } from '@/zj/connection/zjconnection-session'
import { ZjConnectionSidebar } from '@/zj/connection/zjconnection-sidebar'
import {
  buildZjFacetCounts, createZjFacetResolver, filterZjFacet, reconcileZjFacetSelection, transitionZjClientGroupingSelection,
  type ZjConnectionFacet, type ZjSidebarMode,
} from '@/zj/connection/zjconnection-sidebar-model'
import { ZjConnectionSplitPane } from '@/zj/connection/zjconnection-split-pane'
import { ZJ_STATUS_LABEL } from '@/zj/connection/zjconnection-status'
import { getZjConnStatus, type ZjStatusOf } from '@/zj/connection/zjconnection-status'
import { ConnectionTable } from '@/zj/connection/zjconnection-table'
import { useZjHidden } from '@/zj/hooks/use-zj-hidden'
import { useZjPageSearch } from '@/zj/hooks/use-zj-page-search'
import {
  mergeRejectedIntoClosed,
  useZjRejectedConnections,
} from '@/zj/hooks/use-zj-reject-log'
import { useZjConnectionSetting } from '@/zj/hooks/use-zjconnection-setting'
import { ZjAddHiddenDialog } from '@/zj/rules/zj-add-hidden-dialog'
import {
  ZjAddRuleDialog,
  type ZjRuleTarget,
} from '@/zj/rules/zj-add-rule-dialog'
import {
  connectionHidden,
  connectionHideValues,
  type ZjHiddenKind,
} from '@/zj/rules/zjhidden'
import { addZjHiddenEntry } from '@/zj/rules/zjrules-doc'
import { ZjRulesEditor } from '@/zj/rules/zjrules-editor'
import { ZjToast, type ZjToastState } from '@/zj/rules/zjrules-toast'
import { useZjSetting } from '@/zj/settings/zj-settings'

type OrderFunc = (list: IConnectionsItem[]) => IConnectionsItem[]

const ORDER_OPTIONS = [
  {
    id: 'default',
    labelKey: 'connections.components.order.default',
    fn: (list: IConnectionsItem[]) =>
      list.sort(
        (a, b) => getConnectionStartTime(b) - getConnectionStartTime(a),
      ),
  },
  {
    id: 'uploadSpeed',
    labelKey: 'connections.components.order.uploadSpeed',
    fn: (list: IConnectionsItem[]) =>
      list.sort((a, b) => (b.curUpload ?? 0) - (a.curUpload ?? 0)),
  },
  {
    id: 'downloadSpeed',
    labelKey: 'connections.components.order.downloadSpeed',
    fn: (list: IConnectionsItem[]) =>
      list.sort((a, b) => (b.curDownload ?? 0) - (a.curDownload ?? 0)),
  },
] as const

type OrderKey = (typeof ORDER_OPTIONS)[number]['id']

type NetworkFilter = 'all' | 'tcp' | 'udp'

type ConnectionsType = ZjConnectionsTab

const startOf = (c: IConnectionsItem) => Date.parse(c.start || '') || 0

let savedNetworkFilter: NetworkFilter = 'all'

const orderFunctionMap = ORDER_OPTIONS.reduce<Record<OrderKey, OrderFunc>>(
  (acc, option) => {
    acc[option.id] = option.fn
    return acc
  },
  {} as Record<OrderKey, OrderFunc>,
)

const isSidebarMode = (value: unknown): value is ZjSidebarMode => value === 'client' || value === 'host'

const isBoolean = (value: unknown): value is boolean => typeof value === 'boolean'

const EMPTY_CONNECTIONS: IConnectionsItem[] = []
const ZjConnectionsPage = () => {
  const { t } = useTranslation()
  const pageVisible = useVisibility()
  const { searchState, match, onSearch } = useZjPageSearch('zjconnections')
  const hiddenModel = useZjHidden()
  const [sidebarMode, setSidebarMode] = useZjSetting<ZjSidebarMode>('zjconnections.sidebar.mode', 'client', isSidebarMode)
  const [clientGroupByApp, setClientGroupByApp] = useZjSetting('zjconnections.sidebar.groupByApp', false, isBoolean)
  // 只记住视图方式；每次打开默认“所有”，防止上次选中的程序退出后看起来没有连接。
  const [sidebarSelection, setSidebarSelection] = useState<ZjConnectionFacet | null>(null)
  const [showHidden, setShowHidden] = useState(false)
  const [customOpen, setCustomOpen] = useState(false)
  const [customText, setCustomText] = useState('')
  const [hiddenTarget, setHiddenTarget] = useState<{
    connection: IConnectionsItem
    kind: ZjHiddenKind | null
  } | null>(null)
  const [savingHidden, setSavingHidden] = useState(false)
  const [toast, setToast] = useState<ZjToastState | null>(null)
  const [clearedIds, setClearedIds] = useState(() => new Set(zjClearedHistory))
  const hasSearch = searchState.text.length > 0
  const [curOrderOpt, setCurOrderOpt] = useState<OrderKey>('default')
  const [networkFilter, setNetworkFilter] =
    useState<NetworkFilter>(savedNetworkFilter)
  const [hideClosed, setHideClosed] = useZjSetting('zjconnections.hideClosed', false, isBoolean)
  const [mergeSame, setMergeSame] = useZjSetting(ZJ_MERGE_KEY, ZJ_MERGE_DEFAULT, isBoolean)
  const [onlyMatch, setOnlyMatch] = useZjSetting('zjconnections.onlyMatch', false, isBoolean)
  // ZJ 定制：多了「全部」，每次打开默认选「全部」（不保存上次的选择）
  const [connectionsType, setConnectionsType] = useState<ConnectionsType>('all')

  const {
    response: { data: connections },
  } = useConnectionData({ enabled: pageVisible })
  const {
    response: { data: traffic },
  } = useTrafficData({ enabled: pageVisible })
  // ZJ 定制：REJECT 的请求太短命，连接快照抓不到，从 mihomo 日志里补进「已关闭」
  const rejectedConnections = useZjRejectedConnections(pageVisible)
  const closedConnections = useMemo(
    () =>
      mergeRejectedIntoClosed(
        connections?.closedConnections ?? EMPTY_CONNECTIONS,
        rejectedConnections,
        connections?.activeConnections,
      ),
    [connections?.closedConnections, connections?.activeConnections, rejectedConnections],
  )

  const [setting, setSetting] = useZjConnectionSetting()

  const isTableLayout = setting.layout === 'table'

  const [isColumnManagerOpen, setIsColumnManagerOpen] = useState(false)

  const activeConnections = connections?.activeConnections ?? EMPTY_CONNECTIONS
  const activeIds = useMemo(
    () => new Set(activeConnections.map((c) => c.id)),
    [activeConnections],
  )
  // 全部 = 活跃 + 已关闭（含日志补出来的 REJECT / 出错），按 id 去重，新的在前
  const rawAllConnections = useMemo(() => {
    const extra = closedConnections.filter((c) => !activeIds.has(c.id))
    return [...activeConnections, ...extra].sort((a, b) => startOf(b) - startOf(a))
  }, [activeConnections, closedConnections, activeIds])
  const statusOf = useCallback<ZjStatusOf>(
    (c) => getZjConnStatus(c.id, getConnectionChainKind(c.chains), activeIds),
    [activeIds],
  )

  // 编号在过滤之前分配；隐藏、清空、标签切换不会让幸存记录换号。
  zjConnectionSequence.assign([
    ...activeConnections,
    ...(connections?.closedConnections ?? []),
    ...rejectedConnections,
  ])
  const sequenceOf = zjConnectionSequence.get
  const allConnections = useMemo(
    () => rawAllConnections.filter((c) => activeIds.has(c.id) || !clearedIds.has(c.id)),
    [rawAllConnections, activeIds, clearedIds],
  )
  const clearCurrentCategory = () => {
    // 使用未经过任何显示过滤的完整记录，清理类别而不是当前屏幕上的子集。
    const ids = zjClearCategoryIds(connectionsType,
      [...(connections?.closedConnections ?? []), ...rejectedConnections], activeIds, statusOf)
    ids.forEach((id) => zjClearedHistory.add(id))
    setClearedIds(new Set(zjClearedHistory))
  }
  const saveHidden = async (entry: Parameters<typeof addZjHiddenEntry>[0]) => {
    setSavingHidden(true)
    try {
      await addZjHiddenEntry(entry)
      setToast({ id: Date.now(), type: 'success', text: '隐藏项已保存，仅影响 ZJ连接显示' })
      setCustomOpen(false)
      setCustomText('')
      setHiddenTarget(null)
    } catch (err) {
      setToast({ id: Date.now(), type: 'error', text: err instanceof Error ? err.message : String(err) })
    } finally { setSavingHidden(false) }
  }

  const isConnectionHidden = useCallback(
    (c: IConnectionsItem) =>
      !!hiddenModel &&
      connectionHidden(
        hiddenModel,
        c,
        `${ZJ_STATUS_LABEL[statusOf(c).status]} ${statusOf(c).message ?? ''} ${sequenceOf(c.id)}`,
      ),
    [hiddenModel, statusOf, sequenceOf],
  )
  const isRowHidden = useCallback(
    (c: IConnectionsItem) => {
      if (!showHidden || !hiddenModel) return false
      const merge = getZjMerge(c)
      return merge ? merge.members.every(isConnectionHidden) : isConnectionHidden(c)
    },
    [showHidden, hiddenModel, isConnectionHidden],
  )

  const baseCategories = useMemo(
    () => partitionZjConnections(
      filterZjConnections(filterZjNormallyClosed(allConnections, hideClosed, statusOf).filter((c) => showHidden || (!!hiddenModel && !isConnectionHidden(c))), {
        onlyMatch,
        network: networkFilter,
        search: hasSearch ? match : undefined,
      }),
      statusOf,
    ),
    [allConnections, onlyMatch, hideClosed, networkFilter, hasSearch, match, statusOf, showHidden, hiddenModel, isConnectionHidden],
  )
  // 分面列表从其它显示筛选 + 当前类别中生成，不先套自己的选择，避免只剩选中项。
  // 进程身份解析用完整集合，Match/隐藏/搜索不会改变同名进程的路径归属。
  const facetResolver = useMemo(
    () => createZjFacetResolver(allConnections, { groupByApp: clientGroupByApp }),
    [allConnections, clientGroupByApp],
  )
  const identityFacets = useMemo(
    () => buildZjFacetCounts(allConnections, sidebarMode, facetResolver),
    [allConnections, sidebarMode, facetResolver],
  )
  const effectiveSidebarSelection = reconcileZjFacetSelection(sidebarSelection, identityFacets)
  const sidebarFacets = useMemo(
    () => buildZjFacetCounts(
      baseCategories[connectionsType],
      sidebarMode,
      facetResolver,
      (row) => statusOf(row).status === 'closed',
      (row) => showHidden && isConnectionHidden(row),
    ),
    [baseCategories, connectionsType, sidebarMode, facetResolver, statusOf, showHidden, isConnectionHidden],
  )
  const filteredCategories = useMemo(
    () => partitionZjConnections(
      filterZjFacet(baseCategories.all, sidebarMode, effectiveSidebarSelection, facetResolver), statusOf,
    ),
    [baseCategories, sidebarMode, effectiveSidebarSelection, facetResolver, statusOf],
  )
  const filterConn = useMemo(
    () => orderFunctionMap[curOrderOpt]([...mergeZjConnections(filteredCategories[connectionsType], mergeSame, statusOf, sequenceOf)]),
    [filteredCategories, connectionsType, curOrderOpt, mergeSame, statusOf, sequenceOf],
  )

  const displayRows = useConnectionRowViews(
    isTableLayout ? EMPTY_CONNECTIONS : filterConn,
  )

  const detailRef = useRef<ConnectionDetailRef>(null!)

  const selectConnectionsType = useCallback(
    (type: ConnectionsType) => {
      if (type === connectionsType) return
      detailRef.current?.close()
      setIsColumnManagerOpen(false)
      setConnectionsType(type)
    },
    [connectionsType],
  )

  const showDetailById = useCallback(
    (id: string) => {
      const connection = filterConn.find((item) => item.id === id)
      if (connection) {
        detailRef.current?.open(connection, !activeIds.has(id))
      }
    },
    [activeIds, filterConn],
  )

  // 右键菜单
  const [contextMenu, setContextMenu] = useState<{
    x: number
    y: number
    connection: IConnectionsItem
    hiddenKind: ZjHiddenKind | null
  } | null>(null)
  const [ruleTarget, setRuleTarget] = useState<ZjRuleTarget | null>(null)
  const [zjRulesOpen, setZjRulesOpen] = useState(false)

  const openContextMenu = useCallback(
    (id: string, event: React.MouseEvent) => {
      event.preventDefault()
      event.stopPropagation()
      const connection = filterConn.find((item) => item.id === id)
      if (!connection) return
      const kind = (event.target as Element | null)
        ?.closest?.('[data-zj-hidden-kind]')
        ?.getAttribute('data-zj-hidden-kind')
      setContextMenu({
        x: event.clientX,
        y: event.clientY,
        connection,
        hiddenKind:
          kind === 'host' || kind === 'rule' || kind === 'process'
            ? kind
            : null,
      })
    },
    [filterConn],
  )
  const closeContextMenu = () => setContextMenu(null)

  const menuMeta = contextMenu?.connection.metadata
  const menuHost = menuMeta?.host || menuMeta?.destinationIP || ''
  const menuProcess = menuMeta?.process || menuMeta?.processPath || ''
  const menuHideValues = contextMenu
    ? connectionHideValues(contextMenu.connection)
    : null
  const canAddHidden =
    !!menuHideValues &&
    !!(menuHideValues.host || menuHideValues.process || menuHideValues.rule)

  const copyText = async (text: string) => {
    closeContextMenu()
    try {
      await navigator.clipboard.writeText(text)
      showNotice.success(`已复制：${text}`)
    } catch (err) {
      showNotice.error(err instanceof Error ? err.message : String(err))
    }
  }

  const onCloseAll = useLockFn(() =>
    mutate(() => closeAllConnections(), {
      id: 'close-all-connections',
      errorNotice: false,
    }),
  )

  const hasTableData = filterConn.length > 0

  return (
    <BasePage
      full
      title={
        <Box
          component="span"
          sx={{ display: 'inline-flex', alignItems: 'center', flexWrap: 'wrap', gap: 1 }}
        >
          <span style={{ whiteSpace: 'nowrap' }}>
            {t('layout.components.navigation.tabs.zjConnections')}
          </span>
          <Button
            size="small"
            variant="contained"
            color="primary"
            startIcon={<RuleRounded />}
            onClick={() => setZjRulesOpen(true)}
            sx={{ whiteSpace: 'nowrap' }}
          >
            ZJ规则
          </Button>
          <Button
            size="small"
            variant={onlyMatch ? 'contained' : 'outlined'}
            aria-pressed={onlyMatch}
            onClick={() => setOnlyMatch((prev) => !prev)}
            sx={{ whiteSpace: 'nowrap' }}
          >
            只显示 Match
          </Button>
          <Tooltip title="仅隐藏正常关闭（灰点）的记录；进行中、被拒绝和出错不受影响。不删除历史。">
            <Button size="small" variant={hideClosed ? 'contained' : 'outlined'} aria-pressed={hideClosed}
              onClick={() => setHideClosed((prev) => !prev)} sx={{ whiteSpace: 'nowrap' }}>隐藏已关闭</Button>
          </Tooltip>
          <Button size="small" variant={showHidden ? 'contained' : 'outlined'} aria-pressed={showHidden}
            onClick={() => setShowHidden((prev) => !prev)} sx={{ whiteSpace: 'nowrap' }}>显示隐藏项</Button>
          <Button size="small" variant="outlined" color="inherit" startIcon={<AddRounded />} onClick={() => setCustomOpen(true)} sx={{ whiteSpace: 'nowrap' }}>添加自定义隐藏</Button>
          <Tooltip title={ZJ_MERGE_HELP}>
            <Button size="small" variant={mergeSame ? 'contained' : 'outlined'} aria-pressed={mergeSame}
              onClick={() => { detailRef.current?.close(); closeContextMenu(); setMergeSame((prev) => !prev) }} sx={{ whiteSpace: 'nowrap' }}>合并相同连接</Button>
          </Tooltip>
        </Box>
      }
      contentStyle={{
        height: '100%',
        display: 'flex',
        flexDirection: 'column',
        overflow: 'hidden',
        borderRadius: '8px',
        minHeight: 0,
      }}
      header={
        <Box sx={{ display: 'flex', alignItems: 'center', gap: 2 }}>
          <Box sx={{ mx: 1 }}>
            {t('shared.labels.downloaded')}:{' '}
            {parseTraffic(traffic?.downTotal || 0)}
          </Box>
          <Box sx={{ mx: 1 }}>
            {t('shared.labels.uploaded')}: {parseTraffic(traffic?.upTotal || 0)}
          </Box>
          <IconButton
            color="inherit"
            size="small"
            onClick={() =>
              setSetting((o) =>
                o?.layout !== 'table'
                  ? { ...o, layout: 'table' }
                  : { ...o, layout: 'list' },
              )
            }
          >
            {isTableLayout ? (
              <TableRowsRounded titleAccess={t('shared.actions.listView')} />
            ) : (
              <TableChartRounded titleAccess={t('shared.actions.tableView')} />
            )}
          </IconButton>
          <Button size="small" variant="contained" onClick={onCloseAll}>
            <span style={{ whiteSpace: 'nowrap' }}>
              {t('shared.actions.closeAll')}
            </span>
          </Button>
        </Box>
      }
    >
      <ZjConnectionSplitPane sidebar={
        <ZjConnectionSidebar
          mode={sidebarMode}
          clientGroupByApp={clientGroupByApp}
          facets={sidebarFacets}
          selection={effectiveSidebarSelection}
          onModeChange={(mode) => {
            setSidebarMode(mode)
            setSidebarSelection(null)
            detailRef.current?.close()
            closeContextMenu()
          }}
          onToggleClientGroupByApp={() => {
            const next = !clientGroupByApp
            setClientGroupByApp(next)
            setSidebarSelection(transitionZjClientGroupingSelection(effectiveSidebarSelection, next, allConnections))
            detailRef.current?.close()
            closeContextMenu()
          }}
          onSelect={(facet) => {
            setSidebarSelection(facet)
            detailRef.current?.close()
            closeContextMenu()
          }}
        />
      }>
      <Box
        sx={{
          flexWrap: 'wrap',
          pt: 1,
          mb: 0.5,
          mx: '10px',
          minHeight: '36px',
          display: 'flex',
          alignItems: 'center',
          gap: 1,
          userSelect: 'text',
          position: 'sticky',
          top: 0,
          zIndex: 2,
        }}
      >
        <ButtonGroup sx={{ mr: 1, flexBasis: 'content' }}>
          {ZJ_CONNECTION_TABS.map((tab) => (
            <Button
              key={tab.id}
              size="small"
              variant={connectionsType === tab.id ? 'contained' : 'outlined'}
              onClick={() => selectConnectionsType(tab.id)}
              sx={{ whiteSpace: 'nowrap' }}
            >
              {tab.label} {filteredCategories[tab.id].length}
            </Button>
          ))}
        </ButtonGroup>
        {!isTableLayout && (
          <BaseStyledSelect
            value={curOrderOpt}
            onChange={(e) => setCurOrderOpt(e.target.value as OrderKey)}
          >
            {ORDER_OPTIONS.map((option) => (
              <MenuItem key={option.id} value={option.id}>
                <span style={{ fontSize: 14 }}>{t(option.labelKey)}</span>
              </MenuItem>
            ))}
          </BaseStyledSelect>
        )}
        <BaseStyledSelect
          style={{ width: 80 }}
          value={networkFilter}
          onChange={(e) => {
            savedNetworkFilter = e.target.value as NetworkFilter
            setNetworkFilter(savedNetworkFilter)
          }}
        >
          <MenuItem value="all">
            <span style={{ fontSize: 14 }}>All</span>
          </MenuItem>
          <MenuItem value="tcp">
            <span style={{ fontSize: 14 }}>TCP</span>
          </MenuItem>
          <MenuItem value="udp">
            <span style={{ fontSize: 14 }}>UDP</span>
          </MenuItem>
        </BaseStyledSelect>
        <Box
          sx={{
            flex: 1,
            minWidth: 160,
            display: 'flex',
            alignItems: 'center',
            '& > *': {
              flex: 1,
            },
          }}
        >
          <BaseSearchBox
            defaultValue={searchState.text}
            {...searchState}
            onSearch={onSearch}
          />
        </Box>
        {isTableLayout && hasTableData && (
          <Tooltip title={t('connections.components.columnManager.title')}>
            <IconButton
              size="small"
              aria-label={t('connections.components.columnManager.title')}
              onClick={() => setIsColumnManagerOpen(true)}
              sx={{ flex: '0 0 auto' }}
            >
              <ViewColumnRounded fontSize="small" />
            </IconButton>
          </Tooltip>
        )}
      </Box>

      {mergeSame && <Typography variant="caption" color="text.secondary" sx={{ px: 1.25 }}>
        显示 {filterConn.length} 项 / {filteredCategories[connectionsType].length} 条连接（标签与侧栏按原始连接计数；合并详情仅为代表记录）
      </Typography>}
      {isTableLayout ? (
        <ConnectionTable
          connections={filterConn}
          onShowDetail={showDetailById}
          onRowContextMenu={openContextMenu}
          columnManagerOpen={isColumnManagerOpen}
          onCloseColumnManager={() => setIsColumnManagerOpen(false)}
          statusOf={statusOf}
          sequenceOf={sequenceOf}
          hiddenOf={isRowHidden}
        />
      ) : !hasTableData ? (
        <BaseEmpty />
      ) : (
        <VirtualList
          key={connectionsType}
          count={displayRows.length}
          estimateSize={56}
          renderItem={(i) => (
            <ConnectionRowItem
              row={displayRows[i]}
              sequence={sequenceOf(displayRows[i].id)}
              closed={!activeIds.has(displayRows[i].id)}
              hidden={isRowHidden(filterConn[i])}
              status={statusOf(filterConn[i])}
              onShowDetail={showDetailById}
              onContextMenu={openContextMenu}
            />
          )}
          style={{
            flex: 1,
            borderRadius: '8px',
            WebkitOverflowScrolling: 'touch',
            overscrollBehavior: 'contain',
          }}
        />
      )}
      </ZjConnectionSplitPane>
      <ConnectionDetail ref={detailRef} />
      <Menu
        open={!!contextMenu}
        onClose={closeContextMenu}
        anchorReference="anchorPosition"
        anchorPosition={
          contextMenu ? { top: contextMenu.y, left: contextMenu.x } : undefined
        }
        onContextMenu={(event) => {
          event.preventDefault()
          closeContextMenu()
        }}
        slotProps={{ paper: { sx: { minWidth: 240, maxWidth: 420 } } }}
      >
        {contextMenu && getZjMergeCount(contextMenu.connection) > 1 && <MenuItem disabled>合并 {getZjMergeCount(contextMenu.connection)} 条；详情仅查看代表记录</MenuItem>}
        <MenuItem
          disabled={!menuHost}
          onClick={() => {
            if (contextMenu)
              setRuleTarget({ kind: 'domain', connection: contextMenu.connection })
            closeContextMenu()
          }}
        >
          <span style={{ overflow: 'hidden', textOverflow: 'ellipsis' }}>
            为 {menuHost || '未知主机'} 增加规则
          </span>
        </MenuItem>
        <MenuItem
          disabled={!menuProcess}
          onClick={() => {
            if (contextMenu)
              setRuleTarget({ kind: 'process', connection: contextMenu.connection })
            closeContextMenu()
          }}
        >
          <span style={{ overflow: 'hidden', textOverflow: 'ellipsis' }}>
            为 {menuMeta?.process || menuProcess || '未知进程'} 增加规则
          </span>
        </MenuItem>
        <MenuItem
          disabled={!contextMenu}
          onClick={() => {
            if (contextMenu)
              setRuleTarget({ kind: 'logic', connection: contextMenu.connection })
            closeContextMenu()
          }}
        >
          新增组合规则（AND / OR / NOT）…
        </MenuItem>
        <MenuItem disabled>增加临时规则…（暂待开发）</MenuItem>
        <Tooltip title={canAddHidden ? '按主机、规则或进程新增隐藏项，仅影响 ZJ连接显示' : '当前连接缺少可隐藏的主机、规则或进程'}>
          <span><MenuItem disabled={savingHidden || !canAddHidden} onClick={() => {
            if (!contextMenu) return
            setHiddenTarget({
              connection: contextMenu.connection,
              kind: contextMenu.hiddenKind,
            })
            closeContextMenu()
          }}>新增隐藏项…</MenuItem></span>
        </Tooltip>
        <Divider />
        <MenuItem disabled={!menuHost} onClick={() => copyText(menuHost)}>
          复制主机
        </MenuItem>
        <MenuItem
          disabled={!menuMeta?.processPath}
          onClick={() => copyText(menuMeta?.processPath ?? '')}
        >
          复制进程路径
        </MenuItem>
        {contextMenu && activeIds.has(contextMenu.connection.id) && <Divider />}
        {contextMenu && activeIds.has(contextMenu.connection.id) && (
          <Tooltip title={canDisconnectZjConnection(contextMenu.connection) ? '' : ZJ_MERGE_DISCONNECT_HELP}><span><MenuItem
            disabled={!canDisconnectZjConnection(contextMenu.connection)}
            onClick={() => {
              if (!contextMenu || !canDisconnectZjConnection(contextMenu.connection)) return
              const id = contextMenu.connection.id
              closeContextMenu()
              if (id) void closeConnection(id)
            }}
          >
            {canDisconnectZjConnection(contextMenu.connection) ? '断开这条连接' : ZJ_MERGE_DISCONNECT_HELP}
          </MenuItem></span></Tooltip>
        )}
      </Menu>
      <ZjAddRuleDialog target={ruleTarget} onClose={() => setRuleTarget(null)} />
      <ZjAddHiddenDialog
        target={hiddenTarget?.connection ?? null}
        preferredKind={hiddenTarget?.kind ?? null}
        saving={savingHidden}
        onClose={() => {
          if (!savingHidden) setHiddenTarget(null)
        }}
        onSubmit={(entry) => void saveHidden(entry)}
      />
      <ZjRulesEditor open={zjRulesOpen} onClose={() => setZjRulesOpen(false)} />
      <Zoom
        in={connectionsType !== 'active' && rawAllConnections.some((c) => !activeIds.has(c.id) && !clearedIds.has(c.id) && (connectionsType === 'all' || statusOf(c).status === connectionsType))}
        unmountOnExit
      >
        <Fab
          size="medium"
          variant="extended"
          sx={{
            position: 'absolute',
            right: 16,
            bottom: isTableLayout ? 70 : 16,
          }}
          color="primary"
          title={connectionsType === 'all' ? '清空全部非活跃历史；不受侧栏、搜索、Match、隐藏项和隐藏已关闭筛选影响；保留进行中连接' : `仅清空「${ZJ_CONNECTION_TABS.find((t) => t.id === connectionsType)?.label}」类别历史，不受侧栏、搜索、Match、隐藏项和隐藏已关闭筛选影响`}
          onClick={clearCurrentCategory}
        >
          <DeleteForeverRounded sx={{ mr: 1 }} fontSize="small" />
          {t('shared.actions.clear')}
        </Fab>
      </Zoom>
      <Dialog open={customOpen} onClose={() => !savingHidden && setCustomOpen(false)} fullWidth maxWidth="sm">
        <DialogTitle>添加自定义隐藏</DialogTitle>
        <DialogContent><TextField autoFocus fullWidth label="包含的文本（忽略大小写，非正则）" value={customText}
          onChange={(e) => setCustomText(e.target.value)} sx={{ mt: 1 }} helperText="匹配主机、IP、端口、来源、进程/路径、规则/值、链路、状态和界面编号；不停止采集。" /></DialogContent>
        <DialogActions><Button disabled={savingHidden} onClick={() => setCustomOpen(false)}>取消</Button>
          <Button disabled={savingHidden || !customText.trim()} onClick={() => void saveHidden({ id: `custom-${Date.now()}`, custom: customText.trim() })}>确定</Button>
        </DialogActions>
      </Dialog>
      <ZjToast toast={toast} onClose={() => setToast(null)} />
    </BasePage>
  )
}

export default ZjConnectionsPage
