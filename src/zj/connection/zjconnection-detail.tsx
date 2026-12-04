import { Alert, Box, Button, Snackbar, Tooltip, useTheme } from '@mui/material'
import { useLockFn } from 'ahooks'
import dayjs from 'dayjs'
import { useCallback, useImperativeHandle, useState, type Ref } from 'react'
import { useTranslation } from 'react-i18next'
import { closeConnection } from 'tauri-plugin-mihomo-api'

import parseTraffic from '@/utils/parse-traffic'

import { canDisconnectZjConnection, getZjMerge, ZJ_MERGE_DISCONNECT_HELP } from './zjconnection-merge'

export interface ConnectionDetailRef {
  open: (detail: IConnectionsItem, closed: boolean) => void
  close: () => void
}

export function ConnectionDetail({ ref }: { ref?: Ref<ConnectionDetailRef> }) {
  const [open, setOpen] = useState(false)
  const [detail, setDetail] = useState<IConnectionsItem | null>(null)
  const [closed, setClosed] = useState(false)
  const theme = useTheme()

  const onClose = useCallback(() => {
    setOpen(false)
    setDetail(null)
    setClosed(false)
  }, [])

  useImperativeHandle(ref, () => ({
    open: (detail: IConnectionsItem, closed: boolean) => {
      if (open) return
      setOpen(true)
      setDetail(detail)
      setClosed(closed)
    },
    close: onClose,
  }))

  return (
    <Snackbar
      anchorOrigin={{ vertical: 'bottom', horizontal: 'right' }}
      open={open}
      onClose={onClose}
      sx={{
        '.MuiSnackbarContent-root': {
          maxWidth: '520px',
          maxHeight: '480px',
          overflowY: 'auto',
          backgroundColor: theme.palette.background.paper,
          color: theme.palette.text.primary,
        },
      }}
      message={
        detail ? (
          <InnerConnectionDetail
            data={detail}
            closed={closed}
            onClose={onClose}
          />
        ) : null
      }
    />
  )
}

interface InnerProps {
  data: IConnectionsItem
  closed: boolean
  onClose?: () => void
}

const InnerConnectionDetail = ({ data, closed, onClose }: InnerProps) => {
  const { t } = useTranslation()
  const merge = getZjMerge(data)
  const representative = merge?.representative ?? data
  const { metadata, rulePayload } = representative
  const theme = useTheme()
  const chains = [...representative.chains].reverse().join(' / ')
  const rule = rulePayload ? `${representative.rule}(${rulePayload})` : representative.rule
  const hostAddress =
    metadata.host || metadata.destinationIP || metadata.remoteDestination
  const host = `${hostAddress}:${metadata.destinationPort}`
  const Destination = metadata.destinationIP
    ? metadata.destinationIP
    : metadata.remoteDestination

  const information = [
    { label: t('connections.components.fields.host'), value: host },
    {
      label: t('shared.labels.downloaded'),
      value: parseTraffic(representative.download).join(' '),
    },
    {
      label: t('shared.labels.uploaded'),
      value: parseTraffic(representative.upload).join(' '),
    },
    {
      label: t('connections.components.fields.dlSpeed'),
      value: parseTraffic(representative.curDownload ?? -1).join(' ') + '/s',
    },
    {
      label: t('connections.components.fields.ulSpeed'),
      value: parseTraffic(representative.curUpload ?? -1).join(' ') + '/s',
    },
    {
      label: t('connections.components.fields.chains'),
      value: chains,
    },
    { label: t('connections.components.fields.rule'), value: rule },
    {
      label: t('connections.components.fields.process'),
      value: `${metadata.process}${metadata.processPath ? `(${metadata.processPath})` : ''}`,
    },
    {
      label: t('connections.components.fields.time'),
      value: dayjs(representative.start).fromNow(),
    },
    {
      label: t('connections.components.fields.source'),
      value: `${metadata.sourceIP}:${metadata.sourcePort}`,
    },
    {
      label: t('connections.components.fields.destination'),
      value: Destination,
    },
    {
      label: t('connections.components.fields.destinationPort'),
      value: `${metadata.destinationPort}`,
    },
    {
      label: t('connections.components.fields.type'),
      value: `${metadata.type}(${metadata.network})`,
    },
  ]

  const onDelete = useLockFn(async () => { if (canDisconnectZjConnection(data)) await closeConnection(data.id) })

  return (
    <Box sx={{ userSelect: 'text', color: theme.palette.text.secondary }}>
      {merge && <Alert severity="info" sx={{ mb: 1 }}>
        合并 {merge.members.length} 条。列表流量/速度为合计、时间为最新；以下仅代表连接 #{merge.sequence}（{merge.representative.id}）的数据，不代表所有成员。{ZJ_MERGE_DISCONNECT_HELP}。
        <details><summary>成员 ID（最多显示 20 个）</summary>{merge.members.slice(0, 20).map((member) => <div key={member.id}>{member.id}</div>)}{merge.members.length > 20 && <div>其余 {merge.members.length - 20} 条请取消合并后查看</div>}</details>
      </Alert>}
      {information.map((each) => (
        <div key={each.label}>
          <b>{each.label}</b>
          <span
            style={{
              wordBreak: 'break-all',
              color: theme.palette.text.primary,
            }}
          >
            : {each.value}
          </span>
        </div>
      ))}

      {!closed && (
        <Box sx={{ textAlign: 'right' }}>
          <Tooltip title={merge ? ZJ_MERGE_DISCONNECT_HELP : ''}><span><Button
            disabled={!!merge}
            variant="contained"
            title={merge ? ZJ_MERGE_DISCONNECT_HELP : t('connections.components.actions.closeConnection')}
            onClick={() => {
              if (!canDisconnectZjConnection(data)) return
              onDelete()
              onClose?.()
            }}
          >
            {t('connections.components.actions.closeConnection')}
          </Button></span></Tooltip>
        </Box>
      )}
    </Box>
  )
}
