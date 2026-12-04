// ZJ 定制：状态小圆点（蓝 进行中 / 灰 已关闭 / 黄 出错 / 红 已拒绝），悬停显示文字和错误说明
import { Tooltip } from '@mui/material'
import { useTheme } from '@mui/material/styles'

import { ZJ_STATUS_LABEL, type ZjConnStatus } from './zjconnection-status'
import { zjStatusColor } from './zjconnection-status-color'

export const ZjStatusDot = ({
  status,
  message,
  size = 9,
}: {
  status: ZjConnStatus
  message?: string
  size?: number
}) => {
  const { palette } = useTheme()
  const color = zjStatusColor(palette, status)
  const label = ZJ_STATUS_LABEL[status]
  return (
    <Tooltip title={message ? `${label}：${message}` : label} placement="right">
      <span
        aria-label={label}
        style={{
          display: 'inline-block',
          flexShrink: 0,
          width: size,
          height: size,
          borderRadius: '50%',
          backgroundColor: color,
          boxShadow: `0 0 0 2px ${palette.background.paper}`,
        }}
      />
    </Tooltip>
  )
}
