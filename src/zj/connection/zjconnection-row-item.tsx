import { CloseRounded } from '@mui/icons-material'
import { IconButton, Tooltip } from '@mui/material'
import { useTheme } from '@mui/material/styles'
import { useLockFn } from 'ahooks'
import { memo, useCallback } from 'react'
import { useTranslation } from 'react-i18next'
import { closeConnection } from 'tauri-plugin-mihomo-api'

import { useZjConnectionColors } from './zjconnection-colors'
import { ZjHostText } from './zjconnection-host-text'
import { ZJ_MERGE_DISCONNECT_HELP } from './zjconnection-merge'
import { RelativeTime } from './zjconnection-relative-time'
import type { ConnectionRowView } from './zjconnection-row-view'
import type { ZjConnStatusInfo } from './zjconnection-status'
import { ZjStatusDot } from './zjconnection-status-dot'

interface Props {
  row: ConnectionRowView
  closed: boolean
  hidden?: boolean
  sequence?: number
  /** ZJ 定制：状态小圆点 */
  status?: ZjConnStatusInfo
  onShowDetail: (id: string) => void
  onContextMenu?: (id: string, event: React.MouseEvent) => void
}

const tagStyle = {
  boxSizing: 'border-box',
  maxWidth: '100%',
  padding: '0 4px',
  border: '1px solid rgba(128,128,128,0.35)',
  borderRadius: 4,
  fontSize: 10,
  lineHeight: 1.375,
  overflow: 'hidden',
  textOverflow: 'ellipsis',
  whiteSpace: 'nowrap',
} as const

const itemStyle = {
  boxSizing: 'border-box',
  minHeight: 56,
  display: 'flex',
  alignItems: 'center',
  gap: 8,
  padding: '6px 48px 6px 12px',
  borderBottom: '1px solid var(--divider-color)',
  position: 'relative',
  overflow: 'hidden',
} as const

const contentStyle = {
  minWidth: 0,
  flex: 1,
  cursor: 'pointer',
  userSelect: 'text',
} as const

const primaryStyle = {
  fontSize: 14,
  lineHeight: 1.4,
  overflow: 'hidden',
  textOverflow: 'ellipsis',
  whiteSpace: 'nowrap',
} as const

const tagsStyle = {
  display: 'flex',
  flexWrap: 'wrap',
  gap: 4,
  marginTop: 4,
  overflow: 'hidden',
} as const

const actionStyle = {
  position: 'absolute',
  right: 8,
  top: '50%',
  transform: 'translateY(-50%)',
} as const

export const ConnectionRowItem = memo(
  function ConnectionRowItem({
    row,
    closed,
    hidden,
    sequence,
    status,
    onShowDetail,
    onContextMenu,
  }: Props) {
    const { t } = useTranslation()
    const onDelete = useLockFn(async () => { if (row.mergeCount === 1) await closeConnection(row.id) })
    const handleShowDetail = useCallback(
      () => onShowDetail(row.id),
      [onShowDetail, row.id],
    )
    const showTraffic = row.uploadSpeed >= 100 || row.downloadSpeed >= 100
    const colors = useZjConnectionColors()
    const theme = useTheme()
    const closedStatus = status?.status === 'closed'
    // ZJ 定制：已关闭的历史记录整行用次要文字色，和进行中的记录区分开。
    const closedColor = closedStatus ? theme.palette.text.secondary : undefined
    const chainColor =
      row.chainKind && !closedStatus ? colors[row.chainKind] : undefined

    return (
      <div
        style={{
          ...itemStyle,
          color: closedColor,
          backgroundColor: hidden ? colors.hiddenBg : undefined,
        }}
        title={row.mergeDescription}
        onContextMenu={(event) => onContextMenu?.(row.id, event)}
      >
        {sequence !== undefined && <span style={{ fontSize: 12, color: 'var(--text-secondary)' }}>#{sequence}</span>}
        <span style={{ fontSize: 12 }} title={row.mergeDescription}>数量 {row.mergeCount}</span>
        {status && <ZjStatusDot status={status.status} message={status.message} />}
        <div style={contentStyle} onClick={handleShowDetail}>
          <div style={primaryStyle} data-zj-hidden-kind="host">
            <ZjHostText
              prefix={row.hostPrefix}
              core={row.hostCore}
              suffix={row.hostSuffix}
            />
          </div>
          <div style={tagsStyle}>
            <span style={tagStyle}>{row.network}</span>
            <span style={tagStyle}>{row.type}</span>
            {row.process && (
              <span style={tagStyle} data-zj-hidden-kind="process">
                {row.process}
              </span>
            )}
            {row.chains && (
              <span
                style={
                  chainColor
                    ? { ...tagStyle, color: chainColor, borderColor: chainColor }
                    : tagStyle
                }
              >
                {row.chains}
              </span>
            )}
            <span style={tagStyle}>
              <RelativeTime start={row.time} />
            </span>
            {showTraffic && (
              <span style={tagStyle}>
                {row.uploadSpeedText} / {row.downloadSpeedText}
              </span>
            )}
          </div>
        </div>
        {!closed && (
          <Tooltip title={row.mergeCount > 1 ? ZJ_MERGE_DISCONNECT_HELP : t('connections.components.actions.closeConnection')}><span style={actionStyle}><IconButton
            disabled={row.mergeCount > 1}
            size="small"
            color="inherit"
            onClick={onDelete}
            title={row.mergeCount > 1 ? ZJ_MERGE_DISCONNECT_HELP : t('connections.components.actions.closeConnection')}
            aria-label={t('connections.components.actions.closeConnection')}
          >
            <CloseRounded fontSize="small" />
          </IconButton></span></Tooltip>
        )}
      </div>
    )
  },
  (prev, next) =>
    prev.row === next.row &&
    prev.closed === next.closed &&
    prev.hidden === next.hidden &&
    prev.sequence === next.sequence &&
    prev.status?.status === next.status?.status &&
    prev.status?.message === next.status?.message &&
    prev.onShowDetail === next.onShowDetail &&
    prev.onContextMenu === next.onContextMenu,
)
