// ZJ 定制：Surge 风格的独立客户端/主机名侧栏，颜色跟随 App 主题，不读取官方页面状态。
// 图标为内置程序/主机分类图标，不拉取网站 favicon，也不读取本机 App 图标文件。
import { AppsRounded, ComputerRounded, DevicesRounded, DnsRounded, HelpOutlineRounded, LanguageRounded, SearchRounded } from '@mui/icons-material'
import { alpha, Box, InputAdornment, ListItemButton, TextField, ToggleButton, ToggleButtonGroup, Tooltip, Typography } from '@mui/material'
import { useTheme, type Theme } from '@mui/material/styles'
import { useMemo, useState } from 'react'

import { VirtualList } from '@/components/base'

import { useZjConnectionColors } from './zjconnection-colors'
import { countZjSidebarEntities } from './zjconnection-sidebar-model'
import type { ZjConnectionFacet, ZjConnectionFacetCount, ZjFacetKind, ZjSidebarMode } from './zjconnection-sidebar-model'
import { ZJ_SIDEBAR_PADDING, ZJ_SIDEBAR_SCROLLBAR } from './zjconnection-sidebar-width'

interface Props {
  mode: ZjSidebarMode
  clientGroupByApp: boolean
  facets: ZjConnectionFacetCount[]
  selection: ZjConnectionFacet | null
  onModeChange: (mode: ZjSidebarMode) => void
  onToggleClientGroupByApp: () => void
  onSelect: (facet: ZjConnectionFacet | null) => void
}
// 同时用于所有项和单条项：比 MUI 默认 selected 更深的底色、左侧强调条和可读文字。
const selectedFacetStyles = (theme: Theme) => ({
  borderLeft: '3px solid transparent',
  '&.Mui-selected': {
    bgcolor: alpha(theme.palette.primary.main, theme.palette.mode === 'dark' ? 0.32 : 0.2),
    borderLeftColor: theme.palette.primary.main,
    color: theme.palette.text.primary,
    '& .MuiTypography-root': { color: 'inherit', fontWeight: 600 },
    '& .MuiSvgIcon-root': { color: theme.palette.mode === 'dark' ? theme.palette.primary.light : theme.palette.primary.dark },
    '&:hover': { bgcolor: alpha(theme.palette.primary.main, theme.palette.mode === 'dark' ? 0.42 : 0.28) },
  },
})
const sections: { label: string; kinds: ZjFacetKind[] }[] = [
  { label: '本地程序', kinds: ['process'] },
  { label: '来源设备', kinds: ['source', 'unknownClient'] },
  { label: '主机名', kinds: ['domain'] },
  { label: 'IP 地址', kinds: ['ip', 'unknownHost'] },
]
const FacetIcon = ({ kind }: { kind: ZjFacetKind }) => {
  const sx = { fontSize: 20, color: 'text.secondary', flexShrink: 0 }
  if (kind === 'process') return <AppsRounded sx={sx} />
  if (kind === 'source') return <DevicesRounded sx={sx} />
  if (kind === 'domain') return <LanguageRounded sx={sx} />
  if (kind === 'ip') return <DnsRounded sx={sx} />
  return <HelpOutlineRounded sx={sx} />
}

export const ZjConnectionSidebar = ({ mode, ...rest }: Props) => <ZjSidebarBody key={mode} mode={mode} {...rest} />

const ZjSidebarBody = ({ mode, clientGroupByApp, facets, selection, onModeChange, onToggleClientGroupByApp, onSelect }: Props) => {
  const theme = useTheme()
  const colors = useZjConnectionColors()
  // 本地搜索仅用于找侧栏条目，不改变右边的主列表筛选，也不保存到官方搜索状态。
  const [find, setFind] = useState('')
  const entityCount = countZjSidebarEntities(facets)
  const entityUnit = mode === 'client' ? '个客户端' : '个主机名'
  const rows = useMemo(() => {
    const needle = find.trim().toLowerCase()
    const list = facets.filter((f) => !needle || `${f.label} ${f.detail}`.toLowerCase().includes(needle))
    const result: ({ label: string; key: string; heading: true } | (ZjConnectionFacetCount & { heading: false }))[] = []
    // 即使其它筛选使选中项暂时没有记录，也显示一条 0，避免让筛选无声改变。
    if (selection && !facets.some((f) => f.key === selection.key) &&
      (!needle || `${selection.label} ${selection.detail}`.toLowerCase().includes(needle))) {
      result.push({ heading: true, key: 'selected', label: '当前选择（此筛选下无记录）' })
      result.push({ ...selection, count: 0, allClosed: false, allHidden: false, heading: false })
    }
    for (const section of sections) {
      const group = list.filter((f) => section.kinds.includes(f.kind))
      if (!group.length) continue
      const label = section.label === '本地程序' && clientGroupByApp ? '本地程序（.app 聚合）' : section.label
      result.push({ heading: true, key: `heading:${section.label}`, label })
      result.push(...group.map((f) => ({ ...f, heading: false as const })))
    }
    return result
  }, [facets, selection, find, clientGroupByApp])
  const clientButtonTooltip = mode === 'client'
    ? (clientGroupByApp ? '当前按 .app 应用聚合；再次点击切回按进程分开' : '当前按进程分开；再次点击切换为按 .app 应用聚合')
    : (clientGroupByApp ? '按客户端（当前：按 .app 应用聚合）' : '按客户端（当前：按进程分开）')
  return (
    <Box component="aside" aria-label="连接客户端或主机名筛选" sx={(theme) => ({
      width: '100%', maxWidth: '100%', boxSizing: 'border-box', minWidth: 0, minHeight: 0, flex: '1 1 auto', containerType: 'inline-size',
      display: 'flex', flexDirection: 'column', overflow: 'hidden',
      p: `${ZJ_SIDEBAR_PADDING}px`, gap: 1,
      '& *, & *::before, & *::after': { boxSizing: 'border-box' },
      '& ::-webkit-scrollbar': { width: `${ZJ_SIDEBAR_SCROLLBAR}px` },
      bgcolor: alpha(theme.palette.text.primary, theme.palette.mode === 'dark' ? 0.035 : 0.025),
    })}>
      <ToggleButtonGroup value={mode} exclusive fullWidth size="small" color="primary" aria-label="侧栏分组方式"
        onChange={(_, next: ZjSidebarMode | null) => {
          if (next === null) {
            if (mode === 'client') onToggleClientGroupByApp()
            return
          }
          if (next !== mode) onModeChange(next)
        }}
        sx={{ width: '100%', minWidth: 0, flexShrink: 0,
          '& .MuiToggleButton-root': { flex: '1 1 0', minWidth: 0, whiteSpace: 'nowrap', px: 0.25, fontSize: 12 },
          '@container (max-width: 145px)': {
            flexDirection: 'column', gap: 0.5,
            '& .MuiToggleButton-root': { width: '100%', m: 0, border: '1px solid', borderColor: 'divider', borderRadius: 1 },
          },
        }}>
        <ToggleButton value="client">
          <Tooltip title={clientButtonTooltip} placement="bottom">
            <span style={{ display: 'inline-flex', alignItems: 'center', justifyContent: 'center', width: '100%', height: '100%' }}>
              {clientGroupByApp ? '按客户端·合' : '按客户端'}
            </span>
          </Tooltip>
        </ToggleButton>
        <ToggleButton value="host">按主机名</ToggleButton>
      </ToggleButtonGroup>
      <Typography variant="caption" color="text.secondary" sx={{ px: 1 }}>请求</Typography>
      <Tooltip title={`${entityCount} ${entityUnit}；取消侧栏筛选，仍保留类别、搜索、Match 和隐藏设置；不受侧栏内搜索影响`} placement="right">
        <ListItemButton selected={!selection} onClick={() => onSelect(null)} sx={(theme) => ({ ...selectedFacetStyles(theme), borderRadius: 1.5, minHeight: 40, flex: '0 0 auto', width: '100%', minWidth: 0, px: 1, gap: 1 })}>
          {mode === 'client' ? <ComputerRounded color="action" fontSize="small" /> : <LanguageRounded color="action" fontSize="small" />}
          <Typography variant="body2" noWrap sx={{ flex: 1, minWidth: 0 }}>{mode === 'client' ? '所有客户端' : '所有主机名'}</Typography>
          <Typography variant="caption" color="text.secondary" sx={{ flexShrink: 0 }} aria-label={`${entityCount} ${entityUnit}`}>{entityCount}</Typography>
        </ListItemButton>
      </Tooltip>
      <TextField size="small" sx={{ minWidth: 0, width: '100%', flexShrink: 0, '& .MuiInputBase-root, & input': { minWidth: 0 } }} value={find} onChange={(e) => setFind(e.target.value)}
        placeholder={mode === 'client' ? '查找客户端' : '查找主机名'}
        slotProps={{ htmlInput: { 'aria-label': '查找侧栏条目' }, input: { startAdornment: <InputAdornment position="start"><SearchRounded fontSize="small" /></InputAdornment> } }} />
      {rows.length ? <VirtualList count={rows.length} estimateSize={40} overscan={8}
        getItemKey={(i) => rows[i].key}
        style={{ flex: 1, minHeight: 0, minWidth: 0, width: '100%', boxSizing: 'border-box', scrollbarGutter: 'stable' }}
        renderItem={(i) => {
          const row = rows[i]
          if (row.heading) return <Typography variant="caption" color="text.secondary" noWrap title={row.label} sx={{ display: 'block', width: '100%', minWidth: 0, height: 30, px: 1, pt: 1 }}>{row.label}</Typography>
          return <Tooltip title={`${row.detail}${row.count === 0 ? '；当前其它筛选下无记录' : ''}${row.allHidden ? '；全部为隐藏项' : ''}`} placement="right">
            <ListItemButton selected={selection?.key === row.key} onClick={() => onSelect(row)}
              sx={(theme) => ({
                height: 42, width: '100%', minWidth: 0, borderRadius: 1.5, px: 1, gap: 1, my: 0.25,
                ...(row.allHidden && {
                  bgcolor: colors.hiddenBg,
                  '&:hover': { bgcolor: colors.hiddenHoverBg },
                }),
                ...selectedFacetStyles(theme),
              })}>
              <FacetIcon kind={row.kind} />
              <Typography variant="body2" noWrap sx={{ flex: 1, minWidth: 0 }}>
                <span style={row.allClosed ? { color: theme.palette.text.secondary } : undefined}>{row.label}</span>
              </Typography>
              <Typography variant="caption" color="text.secondary" sx={{ flexShrink: 0 }}>{row.count}</Typography>
            </ListItemButton>
          </Tooltip>
        }} /> : <Typography variant="caption" color="text.secondary" sx={{ px: 1 }}>{find.trim() ? '没有匹配条目' : '当前筛选下没有请求'}</Typography>}
    </Box>
  )
}
