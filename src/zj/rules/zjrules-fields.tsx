// ZJ 定制：ZJ 规则表单里共用的小组件（分组选择、类型选择、进程写法说明）
import { HelpOutlineRounded } from '@mui/icons-material'
import {
  Autocomplete,
  Box,
  MenuItem,
  TextField,
  ToggleButton,
  ToggleButtonGroup,
  Typography,
  Tooltip,
  InputAdornment,
} from '@mui/material'
import { useState } from 'react'

import {
  detectProcessMode,
  PROCESS_HELP,
  PROCESS_MODE_LABEL,
  ruleTypeInfo,
  type ProcessMode,
  UNGROUPED_LABEL,
  ZJ_RULE_TYPES,
} from './zjrules-doc'
import { ZJ_RULE_TYPE_WIDTH } from './zjrules-fields-layout'

const normalizeGroup = (text: string) =>
  text.trim() === UNGROUPED_LABEL ? '' : text

/** 分组：可选“未分组”、已有分组，也可以直接输入新分组名 */
export const ZjRuleGroupPicker = ({
  value,
  onChange,
  groups,
  label = '分组',
}: {
  value: string
  onChange: (value: string) => void
  groups: string[]
  label?: string
}) => {
  const [input, setInput] = useState(value)
  const [prevValue, setPrevValue] = useState(value)
  // 外面改了值（比如分组改名后跟着改），输入框也同步
  if (value !== prevValue) {
    setPrevValue(value)
    if (normalizeGroup(input).trim() !== value.trim()) setInput(value)
  }
  const trimmed = value.trim()
  const isNew = !!trimmed && !groups.includes(trimmed)
  return (
    <Autocomplete
      freeSolo
      size="small"
      fullWidth
      options={['', ...groups]}
      getOptionLabel={(option) => (option === '' ? UNGROUPED_LABEL : option)}
      value={trimmed}
      inputValue={input}
      onChange={(_, next) => {
        const name = normalizeGroup(next ?? '')
        onChange(name)
      }}
      onInputChange={(_, next) => {
        setInput(next)
        onChange(normalizeGroup(next))
      }}
      renderInput={(params) => (
        <TextField
          {...params}
          label={label}
          placeholder={UNGROUPED_LABEL}
          helperText={isNew ? `将新建分组「${trimmed}」` : ' '}
        />
      )}
    />
  )
}

/** 选中值和下拉选项共用已有 ZJ_RULE_TYPES 的中文，不另写翻译；未知类型只显示原值。 */
export const ZjRuleTypeLabel = ({ name }: { name: string }) => {
  const label = ruleTypeInfo(name)?.label
  return <Box component="span" title={label ? `${name} · ${label}` : name} sx={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', width: '100%', minWidth: 0, gap: 1 }}>
    <Box component="span" sx={{ minWidth: 0, overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>{name}</Box>
    {label && <Typography component="span" variant="caption" color="text.secondary" sx={{ flexShrink: 0, maxWidth: '48%', overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>{label}</Typography>}
  </Box>
}

/** 规则类型下拉 */
export const ZjRuleTypeSelect = ({
  value,
  onChange,
  types,
  disabled,
}: {
  value: string
  onChange: (value: string) => void
  types?: readonly string[]
  disabled?: boolean
}) => {
  const list = types
    ? ZJ_RULE_TYPES.filter((info) => types.includes(info.name))
    : ZJ_RULE_TYPES
  const known = list.some((info) => info.name === value)
  return (
    <TextField
      select
      size="small"
      label="规则类型"
      value={value}
      onChange={(e) => onChange(e.target.value)}
      disabled={disabled}
      sx={{ width: ZJ_RULE_TYPE_WIDTH, minWidth: 0, maxWidth: '100%', justifySelf: 'start' }}
      slotProps={{
        input: value === 'PROCESS-NAME' ? {
          endAdornment: <InputAdornment position="end" sx={{ mr: 2, ml: 0 }}><Tooltip title="ZJ 扩展：普通名称按 PROCESS-NAME；完整路径转 PROCESS-PATH；以 / 结尾的 App 包及 * ? 通配转对应正则规则。并非把路径/通配直接交给原生 PROCESS-NAME。">
            <HelpOutlineRounded tabIndex={0} titleAccess="ZJ 进程规则扩展说明" aria-label="ZJ 进程规则扩展说明" sx={{ fontSize: 15, cursor: 'help' }} />
          </Tooltip></InputAdornment>,
        } : undefined,
        select: {
          renderValue: (selected) => <ZjRuleTypeLabel name={String(selected)} />,
          MenuProps: { slotProps: { paper: { sx: { maxHeight: 420 } } } },
        },
      }}
    >
      {list.map((info) => (
        <MenuItem key={info.name} value={info.name}>
          <ZjRuleTypeLabel name={info.name} />
        </MenuItem>
      ))}
      {!known && value && (
        <MenuItem value={value} sx={{ color: 'warning.main' }}>
          <ZjRuleTypeLabel name={value} />
        </MenuItem>
      )}
    </TextField>
  )
}

/** PROCESS-NAME（Surge 写法）的三种模式切换 + 说明 */
export const ZjProcessModeHint = ({
  value,
  choices,
  onPick,
}: {
  value: string
  choices: Record<ProcessMode, string>
  onPick: (value: string) => void
}) => {
  const mode = detectProcessMode(value)
  return (
    <Box>
      <ToggleButtonGroup
        size="small"
        exclusive
        value={mode}
        onChange={(_, next: ProcessMode | null) => {
          if (next && choices[next]) onPick(choices[next])
        }}
      >
        {(Object.keys(PROCESS_MODE_LABEL) as ProcessMode[]).map((key) => (
          <ToggleButton key={key} value={key} disabled={!choices[key] && key !== mode}>
            {PROCESS_MODE_LABEL[key]}
          </ToggleButton>
        ))}
      </ToggleButtonGroup>
      <Typography
        variant="caption"
        color="text.secondary"
        sx={{ display: 'block', mt: 0.5 }}
      >
        {PROCESS_HELP[mode]} 区分大小写。
      </Typography>
    </Box>
  )
}
