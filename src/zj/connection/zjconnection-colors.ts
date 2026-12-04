// ZJ 定制：ZJ连接页的上色和主机显示
// - 规则列：域名类绿色、进程类蓝色（和 ZJ规则编辑器里的格子同色系）
// - 链路列：最终出口 DIRECT 青色、REJECT 红色
// - 隐藏项：开启「显示隐藏项」时，条目使用独立的灰色背景区分
import { cyan } from '@mui/material/colors'
import { alpha, useTheme } from '@mui/material/styles'
import { useMemo } from 'react'

export interface ZjConnectionColors {
  domain: string
  process: string
  direct: string
  reject: string
  hiddenBg: string
  hiddenHoverBg: string
}

export const useZjConnectionColors = (): ZjConnectionColors => {
  const theme = useTheme()
  return useMemo(() => {
    const dark = theme.palette.mode === 'dark'
    const neutral = dark ? theme.palette.common.white : theme.palette.common.black
    return {
      domain: dark ? theme.palette.success.light : theme.palette.success.dark,
      process: dark ? theme.palette.info.light : theme.palette.info.dark,
      direct: dark ? cyan[300] : cyan[800],
      reject: dark ? theme.palette.error.light : theme.palette.error.main,
      hiddenBg: alpha(neutral, dark ? 0.06 : 0.045),
      hiddenHoverBg: alpha(neutral, dark ? 0.1 : 0.08),
    }
  }, [theme])
}
