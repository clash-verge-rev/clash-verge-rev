// ZJ 定制：仿 Surge 分组的“策略”下拉框
import { ListSubheader, MenuItem, TextField } from '@mui/material'

import {
  ADVANCED_POLICIES,
  BUILTIN_POLICIES,
  type PolicyOptions,
} from './zj-rule-utils'

interface Props {
  value: string
  onChange: (value: string) => void
  options: PolicyOptions
  label?: string
}

export const ZjPolicySelect = ({
  value,
  onChange,
  options,
  label = '策略',
}: Props) => {
  const listed = new Set<string>([
    ...BUILTIN_POLICIES,
    ...ADVANCED_POLICIES,
    ...options.proxies,
    ...options.groups,
  ])
  const items = [
    ...BUILTIN_POLICIES.map((name) => (
      <MenuItem key={`b-${name}`} value={name}>
        {name}
      </MenuItem>
    )),
  ]
  if (options.proxies.length > 0) {
    items.push(<ListSubheader key="h-proxies">代理</ListSubheader>)
    options.proxies.forEach((name) =>
      items.push(
        <MenuItem key={`p-${name}`} value={name}>
          {name}
        </MenuItem>,
      ),
    )
  }
  if (options.groups.length > 0) {
    items.push(<ListSubheader key="h-groups">策略组</ListSubheader>)
    options.groups.forEach((name) =>
      items.push(
        <MenuItem key={`g-${name}`} value={name}>
          {name}
        </MenuItem>,
      ),
    )
  }
  items.push(<ListSubheader key="h-adv">高级</ListSubheader>)
  ADVANCED_POLICIES.forEach((name) =>
    items.push(
      <MenuItem key={`a-${name}`} value={name}>
        {name}
      </MenuItem>,
    ),
  )
  // 文件里写的策略在当前配置里不存在时，也要能显示出来
  if (value && !listed.has(value)) {
    items.push(<ListSubheader key="h-missing">当前配置里没有</ListSubheader>)
    items.push(
      <MenuItem key={`m-${value}`} value={value} sx={{ color: 'warning.main' }}>
        {value}
      </MenuItem>,
    )
  }

  return (
    <TextField
      select
      size="small"
      fullWidth
      label={label}
      value={value}
      onChange={(e) => onChange(e.target.value)}
      slotProps={{
        select: {
          MenuProps: { slotProps: { paper: { sx: { maxHeight: 420 } } } },
        },
      }}
    >
      {items}
    </TextField>
  )
}
