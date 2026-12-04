// ZJ 定制：表格和卡片共用的状态色（蓝进行中、灰正常关闭、黄出错、红拒绝）。
import type { Palette } from '@mui/material/styles'

import type { ZjConnStatus } from './zjconnection-status'

export const zjStatusColor = (palette: Palette, status: ZjConnStatus) => {
  const dark = palette.mode === 'dark'
  return {
    active: dark ? palette.info.light : palette.info.main,
    closed: dark ? palette.grey[400] : palette.grey[600],
    error: dark ? palette.warning.light : palette.warning.main,
    rejected: dark ? palette.error.light : palette.error.main,
  }[status]
}
