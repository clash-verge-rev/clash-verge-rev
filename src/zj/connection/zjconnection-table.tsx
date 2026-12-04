// ZJ 定制：表头可拖动调换列顺序、列宽拖动条可见、规则列按类型上色（域名绿、进程蓝）
import { PointerActivationConstraints } from '@dnd-kit/dom'
import { move } from '@dnd-kit/helpers'
import {
  DragDropProvider,
  type DragEndEvent,
  KeyboardSensor,
  PointerSensor,
} from '@dnd-kit/react'
import { useTheme } from '@mui/material/styles'
import {
  memo,
  useCallback,
  useEffect,
  useMemo,
  useRef,
  useState,
  type MouseEvent as ReactMouseEvent,
  type TouchEvent as ReactTouchEvent,
  type UIEvent as ReactUIEvent,
} from 'react'
import { useTranslation } from 'react-i18next'

import { useZjSetting } from '@/zj/settings/zj-settings'

import {
  useZjConnectionColors,
  type ZjConnectionColors,
} from './zjconnection-colors'
import {
  ConnectionColumnManager,
  type ConnectionColumnOption,
} from './zjconnection-column-manager'
import { ZjConnectionHeaderCell } from './zjconnection-header-cell'
import { ZjHostText } from './zjconnection-host-text'
import { getZjMergeCount, zjMergeDescription } from './zjconnection-merge'
import { RelativeTime } from './zjconnection-relative-time'
import {
  formatConnectionChains,
  formatConnectionTraffic,
  getConnectionDestination,
  getConnectionHost,
  getConnectionProcess,
  getConnectionRule,
  getConnectionChainKind,
  getConnectionHostParts,
  getConnectionRuleKind,
  getConnectionSource,
  getConnectionStartTime,
  getConnectionTypeLabel,
} from './zjconnection-row-view'
import { reconcileZjColumnOrder } from './zjconnection-session'
import {
  ZJ_STATUS_RANK,
  type ZjConnStatus,
  type ZjStatusOf,
} from './zjconnection-status'
import { ZjStatusDot } from './zjconnection-status-dot'

const ROW_HEIGHT = 40
/** 移动超过几像素才算拖动列，单击标题照常排序 */
const HEADER_SENSORS = [
  PointerSensor.configure({
    activationConstraints: [new PointerActivationConstraints.Distance({ value: 6 })],
  }),
  KeyboardSensor,
]
const OVERSCAN_ROWS = 6
const MAX_ROW_SNAPSHOT_CACHE_SIZE = 2_000

type ColumnField =
  | 'count'
  | 'sequence'
  | 'status'
  | 'host'
  | 'download'
  | 'upload'
  | 'dlSpeed'
  | 'ulSpeed'
  | 'chains'
  | 'rule'
  | 'process'
  | 'time'
  | 'source'
  | 'remoteDestination'
  | 'type'

type ColumnSizingState = Record<string, number>
type VisibilityState = Record<string, boolean>

const EMPTY_SIZING: ColumnSizingState = {}
const EMPTY_VISIBILITY: VisibilityState = {}
const EMPTY_ORDER: string[] = []
const isPlainObject = (value: unknown): value is Record<string, unknown> =>
  !!value && typeof value === 'object' && !Array.isArray(value)
const isNumberRecord = (value: unknown): value is ColumnSizingState =>
  isPlainObject(value) && Object.values(value).every((v) => typeof v === 'number')
const isBooleanRecord = (value: unknown): value is VisibilityState =>
  isPlainObject(value) && Object.values(value).every((v) => typeof v === 'boolean')
const isStringArray = (value: unknown): value is string[] =>
  Array.isArray(value) && value.every((v) => typeof v === 'string')

interface BaseColumn {
  field: ColumnField
  headerName: string
  width: number
  minWidth: number
  maxWidth?: number
  align?: 'left' | 'right' | 'center'
  cell?: (row: IConnectionsItem, snapshot: TableRowSnapshot) => string
}

interface DisplayColumn extends BaseColumn {
  size: number
}

interface SortingState {
  id: ColumnField
  desc: boolean
}

interface TableRowSnapshot {
  row: IConnectionsItem
  host: string
  process: string
  source: string
  destination: string
  chainsText: string
  ruleText: string
  typeLabel: string
  startTime: number
  uploadText: string
  downloadText: string
  uploadSpeedText: string
  downloadSpeedText: string
}

const resolveColumnSize = (
  column: BaseColumn,
  storedSize: number | undefined,
) => {
  if (typeof storedSize !== 'number' || !Number.isFinite(storedSize)) {
    return column.width
  }

  const boundedMin = Math.max(column.minWidth, storedSize)
  return column.maxWidth === undefined
    ? boundedMin
    : Math.min(column.maxWidth, boundedMin)
}

const sameStaticConnection = (
  left: IConnectionsItem,
  right: IConnectionsItem,
) =>
  getZjMergeCount(left) === getZjMergeCount(right) &&
  left.metadata === right.metadata &&
  left.chains === right.chains &&
  left.rule === right.rule &&
  left.rulePayload === right.rulePayload &&
  left.start === right.start

const sameTrafficConnection = (
  left: IConnectionsItem,
  right: IConnectionsItem,
) =>
  left.upload === right.upload &&
  left.download === right.download &&
  left.curUpload === right.curUpload &&
  left.curDownload === right.curDownload

const createTableRowSnapshot = (
  row: IConnectionsItem,
  previous?: TableRowSnapshot,
) => {
  const previousRow = previous?.row
  const sameStatic = previousRow && sameStaticConnection(previousRow, row)
  const sameTraffic = previousRow && sameTrafficConnection(previousRow, row)

  if (sameStatic && sameTraffic && previous) return previous

  const upload = row.upload ?? 0
  const download = row.download ?? 0
  const curUpload = row.curUpload ?? 0
  const curDownload = row.curDownload ?? 0

  return {
    row,
    host: sameStatic && previous ? previous.host : getConnectionHost(row),
    process:
      sameStatic && previous ? previous.process : getConnectionProcess(row),
    source: sameStatic && previous ? previous.source : getConnectionSource(row),
    destination:
      sameStatic && previous
        ? previous.destination
        : getConnectionDestination(row),
    chainsText:
      sameStatic && previous
        ? previous.chainsText
        : formatConnectionChains(row.chains),
    ruleText:
      sameStatic && previous ? previous.ruleText : getConnectionRule(row),
    typeLabel:
      sameStatic && previous ? previous.typeLabel : getConnectionTypeLabel(row),
    startTime:
      sameStatic && previous ? previous.startTime : getConnectionStartTime(row),
    uploadText:
      sameTraffic && previous
        ? previous.uploadText
        : formatConnectionTraffic(upload),
    downloadText:
      sameTraffic && previous
        ? previous.downloadText
        : formatConnectionTraffic(download),
    uploadSpeedText:
      sameTraffic && previous
        ? previous.uploadSpeedText
        : `${formatConnectionTraffic(curUpload)}/s`,
    downloadSpeedText:
      sameTraffic && previous
        ? previous.downloadSpeedText
        : `${formatConnectionTraffic(curDownload)}/s`,
  }
}

const getConnectionCellValue = (
  field: ColumnField,
  snapshot: TableRowSnapshot,
) => {
  switch (field) {
    case 'count':
      return getZjMergeCount(snapshot.row)
    case 'host':
      return snapshot.host
    case 'download':
      return snapshot.row.download ?? 0
    case 'upload':
      return snapshot.row.upload ?? 0
    case 'dlSpeed':
      return snapshot.row.curDownload ?? 0
    case 'ulSpeed':
      return snapshot.row.curUpload ?? 0
    case 'chains':
      return snapshot.chainsText
    case 'rule':
      return snapshot.ruleText
    case 'process':
      return snapshot.process
    case 'time':
      return snapshot.startTime
    case 'source':
      return snapshot.source
    case 'remoteDestination':
      return snapshot.destination
    case 'type':
      return snapshot.typeLabel
    default:
      return ''
  }
}

const compareConnectionCellValue = (
  field: ColumnField,
  left: IConnectionsItem,
  right: IConnectionsItem,
  getSnapshot: (row: IConnectionsItem) => TableRowSnapshot,
) => {
  const leftValue = getConnectionCellValue(field, getSnapshot(left))
  const rightValue = getConnectionCellValue(field, getSnapshot(right))

  if (typeof leftValue === 'number' || typeof rightValue === 'number') {
    return (Number(leftValue) || 0) - (Number(rightValue) || 0)
  }

  return String(leftValue ?? '').localeCompare(String(rightValue ?? ''))
}

const renderCell = (
  column: DisplayColumn,
  row: IConnectionsItem,
  snapshot: TableRowSnapshot,
) => {
  if (column.cell) return column.cell(row, snapshot)
  if (column.field === 'time')
    return <RelativeTime start={snapshot.row.start} />
  return getConnectionCellValue(column.field, snapshot)
}

interface RowComponentProps {
  row: IConnectionsItem
  columns: DisplayColumn[]
  onShowDetail: (id: string) => void
  onRowContextMenu: (id: string, event: React.MouseEvent) => void
  getSnapshot: (row: IConnectionsItem) => TableRowSnapshot
  borderColor: string
  colors: ZjConnectionColors
  textSecondary: string
  status: ZjConnStatus
  statusMessage?: string
  hidden: boolean
  sequence: number
  virtualTop: number
}


const RowComponent = memo(
  function RowComponent({
    row,
    columns,
    onShowDetail,
    onRowContextMenu,
    getSnapshot,
    borderColor,
    colors,
    textSecondary,
    status,
    statusMessage,
    hidden,
    sequence,
    virtualTop,
  }: RowComponentProps) {
    const handleClick = useCallback(
      () => onShowDetail(row.id),
      [onShowDetail, row.id],
    )
    const handleContextMenu = useCallback(
      (event: React.MouseEvent) => onRowContextMenu(row.id, event),
      [onRowContextMenu, row.id],
    )
    const snapshot = getSnapshot(row)
    const closedColor = status === 'closed' ? textSecondary : undefined
    const ruleKind = getConnectionRuleKind(row.rule)
    const ruleColor = ruleKind ? colors[ruleKind] : undefined
    const chainKind = getConnectionChainKind(row.chains)
    const chainColor = chainKind ? colors[chainKind] : undefined
    const cellColor = (field: ColumnField) =>
      closedColor ??
      (field === 'rule' ? ruleColor : field === 'chains' ? chainColor : undefined)

    return (
      <div
        style={{
          display: 'flex',
          position: 'absolute',
          top: virtualTop,
          left: 0,
          right: 0,
          height: ROW_HEIGHT,
          cursor: 'pointer',
          borderBottom: `1px solid ${borderColor}`,
          backgroundColor: hidden ? colors.hiddenBg : undefined,
        }}
        title={zjMergeDescription(row)}
        onClick={handleClick}
        onContextMenu={handleContextMenu}
      >
        {columns.map((column) => (
          <div
            key={column.field}
            data-zj-hidden-kind={
              column.field === 'host' ||
              column.field === 'rule' ||
              column.field === 'process'
                ? column.field
                : undefined
            }
            style={{
              boxSizing: 'border-box',
              flex: `0 0 ${column.size}px`,
              minWidth: column.minWidth,
              maxWidth: column.maxWidth,
              padding: '8px',
              fontSize: 13,
              display: 'flex',
              alignItems: 'center',
              justifyContent:
                column.align === 'right'
                  ? 'flex-end'
                  : column.align === 'center'
                    ? 'center'
                    : 'flex-start',
              whiteSpace: 'nowrap',
              overflow: 'hidden',
              textOverflow: 'ellipsis',
              color: cellColor(column.field),
            }}
          >
            {column.field === 'sequence' ? sequence : column.field === 'status' ? (
              <ZjStatusDot status={status} message={statusMessage} />
            ) : column.field === 'host' ? (
              <ZjHostText {...getConnectionHostParts(row)} />
            ) : (
              renderCell(column, row, snapshot)
            )}
          </div>
        ))}
      </div>
    )
  },
  (prev, next) =>
    prev.row === next.row &&
    prev.columns === next.columns &&
    prev.virtualTop === next.virtualTop &&
    prev.onShowDetail === next.onShowDetail &&
    prev.onRowContextMenu === next.onRowContextMenu &&
    prev.getSnapshot === next.getSnapshot &&
    prev.borderColor === next.borderColor &&
    prev.colors === next.colors &&
    prev.textSecondary === next.textSecondary &&
    prev.status === next.status &&
    prev.statusMessage === next.statusMessage &&
    prev.hidden === next.hidden &&
    prev.sequence === next.sequence,
)

/** ZJ 定制：算出状态后交给 RowComponent（状态是字符串，行的 memo 比较照样有效） */
const ZjStatusRow = ({
  statusOf,
  hiddenOf,
  ...rest
}: Omit<RowComponentProps, 'status' | 'statusMessage' | 'hidden'> & {
  statusOf: ZjStatusOf
  hiddenOf?: (row: IConnectionsItem) => boolean
}) => {
  const info = statusOf(rest.row)
  return (
    <RowComponent
      {...rest}
      status={info.status}
      statusMessage={info.message}
      hidden={hiddenOf ? hiddenOf(rest.row) : false}
    />
  )
}

interface Props {
  connections: IConnectionsItem[]
  onShowDetail: (id: string) => void
  onRowContextMenu: (id: string, event: React.MouseEvent) => void
  columnManagerOpen: boolean
  onCloseColumnManager: () => void
  /** ZJ 定制：每行的状态（进行中 / 已关闭 / 出错 / 已拒绝） */
  statusOf: ZjStatusOf
  sequenceOf: (id: string) => number
  hiddenOf?: (row: IConnectionsItem) => boolean
}

export const ConnectionTable = (props: Props) => {
  const {
    connections,
    onShowDetail: rawOnShowDetail,
    onRowContextMenu: rawOnRowContextMenu,
    columnManagerOpen,
    onCloseColumnManager,
    statusOf,
    sequenceOf,
    hiddenOf,
  } = props
  const onShowDetailRef = useRef(rawOnShowDetail)
  onShowDetailRef.current = rawOnShowDetail
  const onShowDetail = useCallback(
    (id: string) => onShowDetailRef.current(id),
    [],
  )
  const onRowContextMenuRef = useRef(rawOnRowContextMenu)
  onRowContextMenuRef.current = rawOnRowContextMenu
  const onRowContextMenu = useCallback(
    (id: string, event: React.MouseEvent) =>
      onRowContextMenuRef.current(id, event),
    [],
  )
  const { t } = useTranslation()
  const theme = useTheme()
  // ZJ 定制：列宽、显示哪些列、列顺序都存在 profiles/zj-settings.json
  const [columnWidths, setColumnWidths] = useZjSetting(
    'zjconnection.table.widths',
    EMPTY_SIZING,
    isNumberRecord,
  )
  const [columnVisibilityModel, setColumnVisibilityModel] = useZjSetting(
    'zjconnection.table.visibility',
    EMPTY_VISIBILITY,
    isBooleanRecord,
  )
  const [columnOrder, setColumnOrder] = useZjSetting(
    'zjconnection.table.order',
    EMPTY_ORDER,
    isStringArray,
  )

  const baseColumns = useMemo<BaseColumn[]>(() => {
    return [
      {
        field: 'status',
        headerName: '状态',
        width: 56,
        minWidth: 44,
        align: 'center',
      },
      {
        field: 'sequence',
        headerName: 'ID',
        width: 64,
        minWidth: 44,
      },
      {
        field: 'count', headerName: '数量', width: 64, minWidth: 48, align: 'right',
      },
      {
        field: 'host',
        headerName: t('connections.components.fields.host'),
        width: 180,
        minWidth: 140,
      },
      {
        field: 'download',
        headerName: t('shared.labels.downloaded'),
        width: 76,
        minWidth: 60,
        align: 'right',
        cell: (_, snapshot) => snapshot.downloadText,
      },
      {
        field: 'upload',
        headerName: t('shared.labels.uploaded'),
        width: 76,
        minWidth: 60,
        align: 'right',
        cell: (_, snapshot) => snapshot.uploadText,
      },
      {
        field: 'dlSpeed',
        headerName: t('connections.components.fields.dlSpeed'),
        width: 76,
        minWidth: 60,
        align: 'right',
        cell: (_, snapshot) => snapshot.downloadSpeedText,
      },
      {
        field: 'ulSpeed',
        headerName: t('connections.components.fields.ulSpeed'),
        width: 76,
        minWidth: 60,
        align: 'right',
        cell: (_, snapshot) => snapshot.uploadSpeedText,
      },
      {
        field: 'chains',
        headerName: t('connections.components.fields.chains'),
        width: 280,
        minWidth: 160,
      },
      {
        field: 'rule',
        headerName: t('connections.components.fields.rule'),
        width: 220,
        minWidth: 160,
      },
      {
        field: 'process',
        headerName: t('connections.components.fields.process'),
        width: 180,
        minWidth: 140,
      },
      {
        field: 'time',
        headerName: t('connections.components.fields.time'),
        width: 100,
        minWidth: 80,
        align: 'right',
      },
      {
        field: 'source',
        headerName: t('connections.components.fields.source'),
        width: 160,
        minWidth: 120,
      },
      {
        field: 'remoteDestination',
        headerName: t('connections.components.fields.destination'),
        width: 160,
        minWidth: 120,
      },
      {
        field: 'type',
        headerName: t('connections.components.fields.type'),
        width: 120,
        minWidth: 80,
      },
    ]
  }, [t])

  const orderedColumns = useMemo(() => {
    const baseFields = baseColumns.map((column) => column.field)
    const reconciledOrder = reconcileZjColumnOrder(columnOrder, baseFields)
    const byField: Partial<Record<ColumnField, BaseColumn>> = {}
    baseColumns.forEach((column) => {
      byField[column.field] = column
    })

    return reconciledOrder
      .map((field) => byField[field as ColumnField])
      .filter((column): column is BaseColumn => Boolean(column))
  }, [baseColumns, columnOrder])

  const visibleColumns = useMemo<DisplayColumn[]>(() => {
    return orderedColumns
      .filter(
        (column) => (columnVisibilityModel?.[column.field] ?? true) !== false,
      )
      .map((column) => ({
        ...column,
        size: resolveColumnSize(column, columnWidths?.[column.field]),
      }))
  }, [columnVisibilityModel, columnWidths, orderedColumns])

  const [sorting, setSorting] = useState<SortingState | null>(null)
  const [viewport, setViewport] = useState({ scrollTop: 0, height: 0 })
  const scrollContainerRef = useRef<HTMLDivElement | null>(null)
  const rowSnapshotCacheRef = useRef(new Map<string, TableRowSnapshot>())
  const getRowSnapshot = useCallback((row: IConnectionsItem) => {
    const cache = rowSnapshotCacheRef.current
    const snapshot = createTableRowSnapshot(row, cache.get(row.id))
    cache.set(row.id, snapshot)
    if (cache.size > MAX_ROW_SNAPSHOT_CACHE_SIZE) {
      const oldestKey = cache.keys().next().value
      if (oldestKey && oldestKey !== row.id) cache.delete(oldestKey)
    }
    return snapshot
  }, [])
  const updateViewport = useCallback((element: HTMLDivElement) => {
    setViewport((current) => {
      const next = {
        scrollTop: element.scrollTop,
        height: element.clientHeight,
      }
      return current.scrollTop === next.scrollTop &&
        current.height === next.height
        ? current
        : next
    })
  }, [])

  const setScrollContainer = useCallback(
    (element: HTMLDivElement | null) => {
      scrollContainerRef.current = element
      if (element) updateViewport(element)
    },
    [updateViewport],
  )

  useEffect(() => {
    const element = scrollContainerRef.current
    if (!element) return

    if (typeof ResizeObserver === 'undefined') {
      const handleResize = () => updateViewport(element)
      window.addEventListener('resize', handleResize)
      return () => window.removeEventListener('resize', handleResize)
    }

    const observer = new ResizeObserver(() => updateViewport(element))
    observer.observe(element)
    return () => observer.disconnect()
  }, [updateViewport])

  useEffect(() => {
    const element = scrollContainerRef.current
    if (!element) return

    const maxScrollTop = Math.max(
      0,
      element.scrollHeight - element.clientHeight,
    )
    if (element.scrollTop <= maxScrollTop) return

    element.scrollTop = maxScrollTop
  }, [connections.length])

  useEffect(() => {
    const cache = rowSnapshotCacheRef.current
    if (cache.size <= connections.length + OVERSCAN_ROWS * 4) return

    const activeIds = new Set<string>()
    for (let i = 0; i < connections.length; i++) {
      activeIds.add(connections[i].id)
    }
    cache.forEach((_, id) => {
      if (!activeIds.has(id)) cache.delete(id)
    })
  }, [connections])

  const sortedConnections = useMemo(() => {
    if (!sorting) return connections

    const direction = sorting.desc ? -1 : 1
    if (sorting.id === 'count') return [...connections].sort((a, b) => (getZjMergeCount(a) - getZjMergeCount(b)) * direction)
    if (sorting.id === 'sequence') return [...connections].sort((a, b) => (sequenceOf(a.id) - sequenceOf(b.id)) * direction)
    if (sorting.id === 'status') {
      const rank = (row: IConnectionsItem) => ZJ_STATUS_RANK[statusOf(row).status]
      return [...connections].sort((left, right) => (rank(left) - rank(right)) * direction)
    }
    return [...connections].sort(
      (left, right) =>
        compareConnectionCellValue(sorting.id, left, right, getRowSnapshot) *
        direction,
    )
  }, [connections, sorting, getRowSnapshot, statusOf, sequenceOf])

  const tableWidth = useMemo(
    () => visibleColumns.reduce((total, column) => total + column.size, 0),
    [visibleColumns],
  )
  const handleScroll = useCallback(
    (event: ReactUIEvent<HTMLDivElement>) => {
      updateViewport(event.currentTarget)
    },
    [updateViewport],
  )

  const bodyScrollTop = Math.max(0, viewport.scrollTop - ROW_HEIGHT)
  const firstVisibleRow = Math.min(
    sortedConnections.length,
    Math.max(0, Math.floor(bodyScrollTop / ROW_HEIGHT) - OVERSCAN_ROWS),
  )
  const lastVisibleRow = Math.max(
    firstVisibleRow,
    Math.min(
      sortedConnections.length,
      Math.ceil((bodyScrollTop + viewport.height) / ROW_HEIGHT) + OVERSCAN_ROWS,
    ),
  )
  const totalRowsHeight = sortedConnections.length * ROW_HEIGHT

  const toggleSorting = useCallback((field: ColumnField) => {
    setSorting((current) => {
      if (!current || current.id !== field) return { id: field, desc: false }
      if (!current.desc) return { id: field, desc: true }
      return null
    })
  }, [])

  const setColumnVisibility = useCallback(
    (field: ColumnField, visible: boolean) => {
      setColumnVisibilityModel((prev) => {
        const current = prev ?? {}
        const visibleCount = baseColumns.reduce((count, column) => {
          if (column.field === field) return count + (visible ? 1 : 0)
          return count + ((current[column.field] ?? true) !== false ? 1 : 0)
        }, 0)
        if (visibleCount === 0) return current

        const next: VisibilityState = {}
        baseColumns.forEach((column) => {
          if (column.field === field) {
            if (!visible) next[column.field] = false
          } else if (current[column.field] === false) {
            next[column.field] = false
          }
        })
        return next
      })
    },
    [baseColumns, setColumnVisibilityModel],
  )

  const handleManagerOrderChange = useCallback(
    (order: string[]) => {
      const baseFields = baseColumns.map((col) => col.field)
      setColumnOrder(reconcileZjColumnOrder(order, baseFields))
    },
    [baseColumns, setColumnOrder],
  )

  // 拖动表头调换列顺序：只换可见列的位置，隐藏的列留在原来的位置
  const lastHeaderDragRef = useRef(0)
  const handleHeaderDragEnd = useCallback(
    (event: DragEndEvent) => {
      lastHeaderDragRef.current = Date.now()
      if (event.canceled) return
      const visibleFields = visibleColumns.map((column) => column.field as string)
      const nextVisible = move(visibleFields, event)
      if (nextVisible === visibleFields) return
      const visibleSet = new Set(visibleFields)
      const queue = [...nextVisible]
      const fullOrder = orderedColumns.map((column) => column.field as string)
      setColumnOrder(
        fullOrder.map((field) => (visibleSet.has(field) ? (queue.shift() ?? field) : field)),
      )
    },
    [orderedColumns, setColumnOrder, visibleColumns],
  )
  const handleHeaderSortClick = useCallback(
    (field: ColumnField) => {
      // 刚拖完列时浏览器可能补发一次 click，忽略掉
      if (Date.now() - lastHeaderDragRef.current < 300) return
      toggleSorting(field)
    },
    [toggleSorting],
  )

  const handleResetColumns = useCallback(() => {
    setColumnVisibilityModel({})
    setColumnOrder(baseColumns.map((column) => column.field))
    setColumnWidths({})
    setSorting(null)
  }, [baseColumns, setColumnOrder, setColumnVisibilityModel, setColumnWidths])

  const managerColumns = useMemo<ConnectionColumnOption[]>(() => {
    return orderedColumns.map((column) => ({
      id: column.field,
      label: column.headerName,
      visible: (columnVisibilityModel?.[column.field] ?? true) !== false,
      toggleVisibility: (visible) => setColumnVisibility(column.field, visible),
    }))
  }, [columnVisibilityModel, orderedColumns, setColumnVisibility])

  const startResize = useCallback(
    (
      field: ColumnField,
      startClientX: number,
      startWidth: number,
      minWidth: number,
      maxWidth: number | undefined,
    ) => {
      const handleMove = (clientX: number) => {
        const nextWidth = Math.max(
          minWidth,
          startWidth + clientX - startClientX,
        )
        setColumnWidths((prev) => ({
          ...(prev ?? {}),
          [field]: maxWidth ? Math.min(maxWidth, nextWidth) : nextWidth,
        }))
      }

      const handleMouseMove = (event: MouseEvent) => handleMove(event.clientX)
      const handleTouchMove = (event: TouchEvent) => {
        const touch = event.touches[0]
        if (touch) handleMove(touch.clientX)
      }
      const cleanup = () => {
        window.removeEventListener('mousemove', handleMouseMove)
        window.removeEventListener('mouseup', cleanup)
        window.removeEventListener('touchmove', handleTouchMove)
        window.removeEventListener('touchend', cleanup)
        window.removeEventListener('touchcancel', cleanup)
      }

      window.addEventListener('mousemove', handleMouseMove)
      window.addEventListener('mouseup', cleanup)
      window.addEventListener('touchmove', handleTouchMove, { passive: true })
      window.addEventListener('touchend', cleanup)
      window.addEventListener('touchcancel', cleanup)
    },
    [setColumnWidths],
  )

  const handleResizeMouseDown = useCallback(
    (column: DisplayColumn, event: ReactMouseEvent<HTMLDivElement>) => {
      event.preventDefault()
      event.stopPropagation()
      startResize(
        column.field,
        event.clientX,
        column.size,
        column.minWidth,
        column.maxWidth,
      )
    },
    [startResize],
  )

  const handleResizeTouchStart = useCallback(
    (column: DisplayColumn, event: ReactTouchEvent<HTMLDivElement>) => {
      event.stopPropagation()
      const touch = event.touches[0]
      if (!touch) return
      startResize(
        column.field,
        touch.clientX,
        column.size,
        column.minWidth,
        column.maxWidth,
      )
    },
    [startResize],
  )

  const borderColor = theme.palette.divider
  const colors = useZjConnectionColors()
  const headerBackground = theme.palette.background.paper
  const textSecondary = theme.palette.text.secondary

  return (
    <>
      <div
        style={{
          display: 'flex',
          flexDirection: 'column',
          flex: 1,
          minHeight: 0,
          position: 'relative',
          fontFamily: theme.typography.fontFamily,
        }}
      >
        <div
          ref={setScrollContainer}
          onScroll={handleScroll}
          style={{
            flex: 1,
            minHeight: 0,
            overflow: 'auto',
            WebkitOverflowScrolling: 'touch',
            overscrollBehavior: 'contain',
            borderRadius: 8,
          }}
        >
          <div
            style={{
              minWidth: '100%',
              width: tableWidth,
            }}
          >
            <div
              style={{
                position: 'sticky',
                top: 0,
                zIndex: 2,
              }}
            >
              <div
                style={{
                  display: 'flex',
                  borderBottom: `1px solid ${borderColor}`,
                  backgroundColor: headerBackground,
                }}
              >
                <DragDropProvider
                  sensors={HEADER_SENSORS}
                  onDragEnd={handleHeaderDragEnd}
                >
                  {visibleColumns.map((column, index) => (
                    <ZjConnectionHeaderCell
                      key={column.field}
                      id={column.field}
                      index={index}
                      size={column.size}
                      minWidth={column.minWidth}
                      maxWidth={column.maxWidth}
                      align={column.align}
                      color={textSecondary}
                      onSortClick={() => handleHeaderSortClick(column.field)}
                      onResizeMouseDown={(event) =>
                        handleResizeMouseDown(column, event)
                      }
                      onResizeTouchStart={(event) =>
                        handleResizeTouchStart(column, event)
                      }
                    >
                      {column.headerName}
                      {sorting?.id === column.field
                        ? sorting.desc
                          ? '▼'
                          : '▲'
                        : null}
                    </ZjConnectionHeaderCell>
                  ))}
                </DragDropProvider>
              </div>
            </div>
            <div
              style={{
                position: 'relative',
                height: totalRowsHeight,
              }}
            >
              {Array.from(
                { length: lastVisibleRow - firstVisibleRow },
                (_, offset) => {
                  const index = firstVisibleRow + offset
                  const row = sortedConnections[index]
                  if (!row) return null

                  return (
                    <ZjStatusRow
                      key={row.id}
                      row={row}
                      statusOf={statusOf}
                      hiddenOf={hiddenOf}
                      sequence={sequenceOf(row.id)}
                      columns={visibleColumns}
                      onShowDetail={onShowDetail}
                      onRowContextMenu={onRowContextMenu}
                      getSnapshot={getRowSnapshot}
                      borderColor={borderColor}
                      colors={colors}
                      textSecondary={textSecondary}
                      virtualTop={index * ROW_HEIGHT}
                    />
                  )
                },
              )}
            </div>
          </div>
        </div>
      </div>
      <ConnectionColumnManager
        open={columnManagerOpen}
        columns={managerColumns}
        onClose={onCloseColumnManager}
        onOrderChange={handleManagerOrderChange}
        onReset={handleResetColumns}
      />
    </>
  )
}
