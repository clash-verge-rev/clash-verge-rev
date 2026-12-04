// ZJ 定制：仿 Surge for Mac 的 AND / OR / NOT 可视化逻辑规则构建器（支持嵌套、取反、模板与表达式双向切换）
import {
  AddRounded,
  ArrowDownwardRounded,
  ArrowUpwardRounded,
  AutoFixHighRounded,
  CodeRounded,
  DeleteOutlineRounded,
  FlipRounded,
  AccountTreeRounded,
  ViewListRounded,
} from '@mui/icons-material'
import {
  Alert,
  Box,
  Button,
  Checkbox,
  Chip,
  FormControlLabel,
  IconButton,
  MenuItem,
  TextField,
  ToggleButton,
  ToggleButtonGroup,
  Tooltip,
  Typography,
  alpha,
} from '@mui/material'
import { useEffect, useMemo, useRef, useState } from 'react'

import {
  createLogicGroupNode,
  createSimpleNode,
  defaultLogicChildren,
  formatLogicValue,
  isLogicRuleType,
  LOGIC_OP_LABEL,
  LOGIC_RULE_TYPES,
  NO_RESOLVE_TYPE_SET,
  parseLogicValue,
  translateLogicToMihomo,
  validateSimpleConditionValue,
  ZJ_LOGIC_PRESETS,
  type ZjLogicGroupNode,
  type ZjLogicNode,
  type ZjLogicOp,
  type ZjLogicSimpleNode,
} from './zj-logic-rule'
import {
  detectProcessMode,
  PROCESS_MODE_LABEL,
  processChoicesOf,
  ruleTypeInfo,
  ZJ_RULE_TYPES,
  type ProcessMode,
} from './zjrules-doc'

const SIMPLE_RULE_INFOS = ZJ_RULE_TYPES.filter((t) => !isLogicRuleType(t.name))

const OP_DESC: Record<ZjLogicOp, string> = {
  AND: '以下所有条件同时满足时命中',
  OR: '以下任意一个条件满足时命中',
  NOT: '不满足以下条件时命中（仅限 1 个子条件，可嵌套 AND / OR）',
}

interface Props {
  op: ZjLogicOp
  value: string
  policy: string
  onChange: (value: string) => void
  onApplyPreset?: (preset: {
    op: ZjLogicOp
    value: string
    policy?: string
    comment?: string
  }) => void
  showPresets?: boolean
  processChoices?: Record<ProcessMode, string>
  error?: string
  duplicateWarning?: string
}

export const ZjLogicBuilder = ({
  op,
  value,
  policy,
  onChange,
  onApplyPreset,
  showPresets = false,
  processChoices,
  error,
  duplicateWarning,
}: Props) => {
  const [editMode, setEditMode] = useState<'visual' | 'expr'>(() => {
    if (!value.trim()) return 'visual'
    return parseLogicValue(op, value).ok ? 'visual' : 'expr'
  })

  const [nodes, setNodes] = useState<ZjLogicNode[]>(() => {
    if (!value.trim()) return defaultLogicChildren(op)
    const parsed = parseLogicValue(op, value)
    return parsed.ok ? parsed.children : defaultLogicChildren(op)
  })
  const [prevSync, setPrevSync] = useState({ op, value, emitted: '' })

  // 外部更新 value 或切换逻辑算子时同步可视化节点（沿用 zjrules-fields 的渲染期同步写法，避免 effect 内 setState）
  if (prevSync.op !== op || prevSync.value !== value) {
    const trimmed = value.trim()
    const opChanged = prevSync.op !== op
    let nextNodes = nodes
    let nextMode = editMode
    let nextEmitted = prevSync.emitted

    if (trimmed !== prevSync.emitted) {
      if (!trimmed) {
        nextNodes = defaultLogicChildren(op)
        nextEmitted = formatLogicValue(nextNodes)
      } else {
        const parsed = parseLogicValue(op, trimmed)
        if (parsed.ok) {
          nextNodes = parsed.children
          nextEmitted = trimmed
        } else {
          nextMode = 'expr'
        }
      }
    }

    if (opChanged && nextMode === 'visual') {
      if (op === 'NOT' && nextNodes.length > 1) {
        nextNodes = [nextNodes[0]]
        nextEmitted = formatLogicValue(nextNodes)
      } else if (op !== 'NOT' && nextNodes.length === 0) {
        nextNodes = defaultLogicChildren(op)
        nextEmitted = formatLogicValue(nextNodes)
      }
    }

    setPrevSync({ op, value, emitted: nextEmitted })
    if (nextNodes !== nodes) setNodes(nextNodes)
    if (nextMode !== editMode) setEditMode(nextMode)
  }

  // 当空值初始化或切换为 NOT 裁剪了多余子条件时，把规范化后的值回写给父表单
  const pendingSyncRef = useRef<string | null>(null)
  const expectedVisualValue = editMode === 'visual' ? formatLogicValue(nodes) : null
  useEffect(() => {
    if (
      editMode === 'visual' &&
      expectedVisualValue &&
      (!value.trim() || (op === 'NOT' && !parseLogicValue('NOT', value).ok)) &&
      pendingSyncRef.current !== expectedVisualValue
    ) {
      pendingSyncRef.current = expectedVisualValue
      onChange(expectedVisualValue)
    }
  }, [editMode, expectedVisualValue, op, value, onChange])

  const commitNodes = (next: ZjLogicNode[]) => {
    setNodes(next)
    const formatted = formatLogicValue(next)
    pendingSyncRef.current = formatted
    setPrevSync({ op, value: formatted, emitted: formatted })
    onChange(formatted)
  }

  const parsedExpr = useMemo(() => parseLogicValue(op, value), [op, value])
  const mihomoPreview = useMemo(() => {
    const translated = translateLogicToMihomo(op, value)
    if (!translated.ok) return ''
    return `${op},${translated.payload},${policy || '<策略>'}`
  }, [op, value, policy])

  const switchMode = (nextMode: 'visual' | 'expr') => {
    if (nextMode === editMode) return
    if (nextMode === 'visual') {
      const parsed = parseLogicValue(op, value)
      if (!parsed.ok) return
      setNodes(parsed.children)
      setEditMode('visual')
    } else {
      setEditMode('expr')
    }
  }

  const applyPreset = (presetIndex: number) => {
    const preset = ZJ_LOGIC_PRESETS[presetIndex]
    if (!preset) return
    const built = preset.children()
    const formatted = formatLogicValue(built)
    setNodes(built)
    setEditMode('visual')
    pendingSyncRef.current = formatted
    setPrevSync({ op: preset.op, value: formatted, emitted: formatted })
    if (onApplyPreset) {
      onApplyPreset({
        op: preset.op,
        value: formatted,
        policy: preset.suggestedPolicy,
        comment: preset.suggestedComment,
      })
    } else {
      onChange(formatted)
    }
  }

  return (
    <Box
      sx={(theme) => ({
        border: '1px solid',
        borderColor: error ? 'error.main' : 'divider',
        borderRadius: 1.5,
        p: 1.25,
        bgcolor: alpha(theme.palette.primary.main, theme.palette.mode === 'dark' ? 0.05 : 0.025),
        display: 'flex',
        flexDirection: 'column',
        gap: 1.25,
        minWidth: 0,
      })}
    >
      {/* 顶栏：逻辑说明 + 模式切换 */}
      <Box sx={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: 1, flexWrap: 'wrap' }}>
        <Box sx={{ display: 'flex', alignItems: 'center', gap: 0.75, minWidth: 0 }}>
          <Chip size="small" color="primary" label={op} sx={{ height: 20, fontWeight: 700, fontSize: 11 }} />
          <Typography variant="caption" color="text.secondary" noWrap>
            {OP_DESC[op]}
          </Typography>
        </Box>
        <ToggleButtonGroup
          size="small"
          exclusive
          value={editMode}
          onChange={(_, next: 'visual' | 'expr' | null) => next && switchMode(next)}
          sx={{ '& .MuiToggleButton-root': { py: 0.25, px: 1, fontSize: 12 } }}
        >
          <ToggleButton
            value="visual"
            disabled={editMode === 'expr' && !!value.trim() && !parsedExpr.ok}
            title={editMode === 'expr' && !parsedExpr.ok ? '表达式语法修正后可切回可视化' : '可视化子条件编辑'}
          >
            <ViewListRounded sx={{ fontSize: 15, mr: 0.4 }} />
            可视化
          </ToggleButton>
          <ToggleButton value="expr" title="直接编辑 Mihomo/Surge 逻辑表达式">
            <CodeRounded sx={{ fontSize: 15, mr: 0.4 }} />
            表达式
          </ToggleButton>
        </ToggleButtonGroup>
      </Box>

      {/* 常用模板（新建表单时展示） */}
      {showPresets && (
        <Box sx={{ display: 'flex', alignItems: 'center', gap: 0.75, flexWrap: 'wrap' }}>
          <Typography variant="caption" color="text.secondary" sx={{ display: 'inline-flex', alignItems: 'center', gap: 0.35 }}>
            <AutoFixHighRounded sx={{ fontSize: 14 }} />
            常用模板：
          </Typography>
          {ZJ_LOGIC_PRESETS.map((preset, idx) => (
            <Tooltip key={preset.label} title={preset.description}>
              <Chip
                size="small"
                variant="outlined"
                label={preset.label}
                onClick={() => applyPreset(idx)}
                sx={{ height: 22, fontSize: 12, cursor: 'pointer' }}
              />
            </Tooltip>
          ))}
        </Box>
      )}

      {editMode === 'visual' ? (
        <LogicGroupBody
          op={op}
          nodes={nodes}
          depth={0}
          processChoices={processChoices}
          onChange={commitNodes}
        />
      ) : (
        <TextField
          size="small"
          multiline
          minRows={2}
          maxRows={5}
          fullWidth
          label="逻辑表达式（自动翻译子条件中的 Surge 进程写法）"
          placeholder="例如 ((PROCESS-NAME,/Applications/Google Chrome.app/),(NETWORK,udp))"
          value={value}
          onChange={(e) => {
            pendingSyncRef.current = null
            setPrevSync((prev) => ({ ...prev, emitted: '' }))
            onChange(e.target.value)
          }}
          error={!!error}
          helperText={error || '格式：((条件1),(条件2))；支持嵌套 AND / OR / NOT 及 IP 类子条件的 ,no-resolve'}
          slotProps={{
            htmlInput: {
              style: { fontFamily: 'ui-monospace, SFMono-Regular, Menlo, monospace', fontSize: 12.5 },
              autoCorrect: 'off',
              autoCapitalize: 'off',
              spellCheck: false,
            },
          }}
        />
      )}

      {editMode === 'visual' && op !== 'NOT' && nodes.length === 1 && !error && (
        <Typography variant="caption" color="warning.main">
          提示：{op} 规则当前只有 1 个子条件，通常需要添加至少 2 个条件组合使用。
        </Typography>
      )}

      {duplicateWarning && (
        <Typography variant="caption" color="warning.main">
          {duplicateWarning}
        </Typography>
      )}

      {error && editMode === 'visual' && (
        <Alert severity="error" sx={{ py: 0, px: 1, fontSize: 12 }}>
          {error}
        </Alert>
      )}

      {/* 实时 Mihomo 输出预览 */}
      {mihomoPreview && (
        <Box
          sx={(theme) => ({
            px: 1,
            py: 0.5,
            borderRadius: 1,
            bgcolor: alpha(theme.palette.text.primary, theme.palette.mode === 'dark' ? 0.08 : 0.045),
            fontFamily: 'ui-monospace, SFMono-Regular, Menlo, monospace',
            fontSize: 11.5,
            color: 'text.secondary',
            wordBreak: 'break-all',
            userSelect: 'text',
          })}
        >
          <Typography component="span" variant="caption" color="text.secondary" sx={{ mr: 0.75, fontFamily: 'inherit', fontWeight: 700 }}>
            Mihomo:
          </Typography>
          {mihomoPreview}
        </Box>
      )}
    </Box>
  )
}

const LogicGroupBody = ({
  op,
  nodes,
  depth,
  processChoices,
  onChange,
}: {
  op: ZjLogicOp
  nodes: ZjLogicNode[]
  depth: number
  processChoices?: Record<ProcessMode, string>
  onChange: (next: ZjLogicNode[]) => void
}) => {
  const canAdd = op !== 'NOT' || nodes.length === 0
  const canDelete = nodes.length > 1

  const updateAt = (index: number, nextNode: ZjLogicNode) => {
    const copy = [...nodes]
    copy[index] = nextNode
    onChange(copy)
  }

  const removeAt = (index: number) => {
    if (!canDelete) return
    onChange(nodes.filter((_, i) => i !== index))
  }

  const moveAt = (index: number, delta: number) => {
    const target = index + delta
    if (target < 0 || target >= nodes.length) return
    const copy = [...nodes]
    const [item] = copy.splice(index, 1)
    copy.splice(target, 0, item)
    onChange(copy)
  }

  const toggleNotAt = (index: number) => {
    const current = nodes[index]
    if (current.kind === 'logic' && current.op === 'NOT' && current.children.length === 1) {
      updateAt(index, current.children[0])
    } else {
      updateAt(index, createLogicGroupNode('NOT', [current]))
    }
  }

  return (
    <Box sx={{ display: 'flex', flexDirection: 'column', gap: 1, minWidth: 0 }}>
      {nodes.map((node, index) => (
        <Box key={node.id} sx={{ display: 'flex', flexDirection: 'column', gap: 0.5, minWidth: 0 }}>
          {index > 0 && (
            <Box sx={{ display: 'flex', alignItems: 'center', gap: 0.75, px: 0.5 }}>
              <Box sx={{ flex: 1, height: '1px', bgcolor: 'divider' }} />
              <Typography variant="caption" color="primary.main" sx={{ fontWeight: 700, fontSize: 11 }}>
                {op === 'AND' ? '且 (AND)' : '或 (OR)'}
              </Typography>
              <Box sx={{ flex: 1, height: '1px', bgcolor: 'divider' }} />
            </Box>
          )}
          {node.kind === 'simple' ? (
            <SimpleConditionRow
              node={node}
              index={index}
              total={nodes.length}
              canDelete={canDelete}
              canToggleNot={op !== 'NOT' && depth < 4}
              processChoices={processChoices}
              onChange={(next) => updateAt(index, next)}
              onMove={(delta) => moveAt(index, delta)}
              onToggleNot={() => toggleNotAt(index)}
              onDelete={() => removeAt(index)}
            />
          ) : (
            <NestedLogicCard
              node={node}
              index={index}
              total={nodes.length}
              depth={depth + 1}
              canDelete={canDelete}
              canUnwrap={node.op === 'NOT' && node.children.length === 1}
              processChoices={processChoices}
              onChange={(next) => updateAt(index, next)}
              onMove={(delta) => moveAt(index, delta)}
              onUnwrap={() => toggleNotAt(index)}
              onDelete={() => removeAt(index)}
            />
          )}
        </Box>
      ))}

      {canAdd && (
        <Box sx={{ display: 'flex', gap: 1, flexWrap: 'wrap', pt: 0.25 }}>
          <Button
            size="small"
            variant="outlined"
            startIcon={<AddRounded />}
            onClick={() => onChange([...nodes, createSimpleNode('DST-PORT', '')])}
            sx={{ textTransform: 'none', py: 0.25 }}
          >
            添加子条件
          </Button>
          {depth < 3 && (
            <Button
              size="small"
              variant="outlined"
              color="secondary"
              startIcon={<AccountTreeRounded />}
              onClick={() =>
                onChange([
                  ...nodes,
                  createLogicGroupNode(op === 'AND' ? 'OR' : 'AND'),
                ])
              }
              sx={{ textTransform: 'none', py: 0.25 }}
            >
              添加嵌套组 ({op === 'AND' ? 'OR' : 'AND'})
            </Button>
          )}
        </Box>
      )}
    </Box>
  )
}

const SimpleConditionRow = ({
  node,
  index,
  total,
  canDelete,
  canToggleNot,
  processChoices,
  onChange,
  onMove,
  onToggleNot,
  onDelete,
}: {
  node: ZjLogicSimpleNode
  index: number
  total: number
  canDelete: boolean
  canToggleNot: boolean
  processChoices?: Record<ProcessMode, string>
  onChange: (next: ZjLogicSimpleNode) => void
  onMove: (delta: number) => void
  onToggleNot: () => void
  onDelete: () => void
}) => {
  const info = ruleTypeInfo(node.type)
  const valError = node.value.trim() ? validateSimpleConditionValue(node.type, node.value) : ''
  const supportsNoRes = NO_RESOLVE_TYPE_SET.has(node.type)
  const isNetwork = node.type === 'NETWORK'
  const isProcess = node.type === 'PROCESS-NAME'

  const mergedProcessChoices = useMemo(() => {
    if (!isProcess) return null
    const derived = processChoicesOf(node.value)
    const combined: Record<ProcessMode, string> = {
      name: processChoices?.name || derived.name,
      path: processChoices?.path || derived.path,
      bundle: processChoices?.bundle || derived.bundle,
    }
    const availableCount = Object.values(combined).filter(Boolean).length
    return availableCount > 1 ? combined : null
  }, [isProcess, node.value, processChoices])

  return (
    <Box
      sx={{
        p: 1,
        borderRadius: 1,
        border: '1px solid',
        borderColor: valError ? 'error.main' : 'divider',
        bgcolor: 'background.paper',
        display: 'flex',
        flexDirection: 'column',
        gap: 0.75,
        minWidth: 0,
      }}
    >
      <Box sx={{ display: 'flex', alignItems: 'center', gap: 0.75, flexWrap: 'wrap' }}>
        <TextField
          select
          size="small"
          label="条件类型"
          value={node.type}
          onChange={(e) => {
            const nextType = e.target.value
            const nextVal =
              nextType === 'NETWORK' && !['tcp', 'udp'].includes(node.value.toLowerCase())
                ? 'udp'
                : node.value
            onChange({
              ...node,
              type: nextType,
              value: nextVal,
              noResolve: NO_RESOLVE_TYPE_SET.has(nextType) ? node.noResolve || nextType.startsWith('IP-') : false,
            })
          }}
          sx={{ width: 215, maxWidth: '100%', flex: '0 1 215px' }}
          slotProps={{
            select: {
              MenuProps: { slotProps: { paper: { sx: { maxHeight: 360 } } } },
            },
          }}
        >
          {SIMPLE_RULE_INFOS.map((item) => (
            <MenuItem key={item.name} value={item.name}>
              <Box sx={{ display: 'flex', justifyContent: 'space-between', width: '100%', gap: 1 }}>
                <span>{item.name}</span>
                <Typography component="span" variant="caption" color="text.secondary">
                  {item.label}
                </Typography>
              </Box>
            </MenuItem>
          ))}
        </TextField>

        <Box sx={{ flex: 1 }} />

        {canToggleNot && (
          <Tooltip title="对此条件取反（包成 NOT）">
            <IconButton size="small" onClick={onToggleNot} aria-label="取反">
              <FlipRounded sx={{ fontSize: 16 }} />
            </IconButton>
          </Tooltip>
        )}
        {total > 1 && (
          <>
            <IconButton size="small" disabled={index === 0} onClick={() => onMove(-1)} title="上移">
              <ArrowUpwardRounded sx={{ fontSize: 16 }} />
            </IconButton>
            <IconButton size="small" disabled={index === total - 1} onClick={() => onMove(1)} title="下移">
              <ArrowDownwardRounded sx={{ fontSize: 16 }} />
            </IconButton>
          </>
        )}
        {canDelete && (
          <IconButton size="small" color="error" onClick={onDelete} title="删除条件">
            <DeleteOutlineRounded sx={{ fontSize: 16 }} />
          </IconButton>
        )}
      </Box>

      {isNetwork ? (
        <ToggleButtonGroup
          size="small"
          exclusive
          value={node.value.toLowerCase() === 'tcp' ? 'tcp' : 'udp'}
          onChange={(_, next: string | null) => next && onChange({ ...node, value: next })}
          sx={{ alignSelf: 'flex-start' }}
        >
          <ToggleButton value="udp" sx={{ px: 2, py: 0.25 }}>UDP</ToggleButton>
          <ToggleButton value="tcp" sx={{ px: 2, py: 0.25 }}>TCP</ToggleButton>
        </ToggleButtonGroup>
      ) : (
        <TextField
          size="small"
          fullWidth
          label="条件值"
          placeholder={info?.example}
          value={node.value}
          onChange={(e) => onChange({ ...node, value: e.target.value })}
          error={!!valError}
          helperText={
            valError ||
            (isProcess
              ? '支持 Surge 写法：进程名 / 完整路径 / .app/ 整包，可用 * ? 通配'
              : undefined)
          }
          slotProps={{
            htmlInput: {
              autoCorrect: 'off',
              autoCapitalize: 'off',
              spellCheck: false,
            },
          }}
        />
      )}

      {mergedProcessChoices && (
        <ToggleButtonGroup
          size="small"
          exclusive
          value={detectProcessMode(node.value)}
          onChange={(_, next: ProcessMode | null) =>
            next && mergedProcessChoices[next] && onChange({ ...node, value: mergedProcessChoices[next] })
          }
          sx={{ alignSelf: 'flex-start', '& .MuiToggleButton-root': { py: 0.15, px: 1, fontSize: 11.5 } }}
        >
          {(Object.keys(PROCESS_MODE_LABEL) as ProcessMode[]).map((mode) => (
            <ToggleButton key={mode} value={mode} disabled={!mergedProcessChoices[mode]}>
              {PROCESS_MODE_LABEL[mode]}
            </ToggleButton>
          ))}
        </ToggleButtonGroup>
      )}

      {supportsNoRes && (
        <FormControlLabel
          sx={{ m: 0, '& .MuiFormControlLabel-label': { fontSize: 12 } }}
          control={
            <Checkbox
              size="small"
              sx={{ p: 0.25, mr: 0.5 }}
              checked={node.noResolve}
              onChange={(e) => onChange({ ...node, noResolve: e.target.checked })}
            />
          }
          label="no-resolve（不为域名连接做 DNS 解析）"
        />
      )}
    </Box>
  )
}

const NestedLogicCard = ({
  node,
  index,
  total,
  depth,
  canDelete,
  canUnwrap,
  processChoices,
  onChange,
  onMove,
  onUnwrap,
  onDelete,
}: {
  node: ZjLogicGroupNode
  index: number
  total: number
  depth: number
  canDelete: boolean
  canUnwrap: boolean
  processChoices?: Record<ProcessMode, string>
  onChange: (next: ZjLogicGroupNode) => void
  onMove: (delta: number) => void
  onUnwrap: () => void
  onDelete: () => void
}) => (
  <Box
    sx={(theme) => ({
      pl: 1.25,
      pr: 1,
      py: 1,
      borderRadius: 1,
      border: '1px solid',
      borderLeft: '3px solid',
      borderColor: 'divider',
      borderLeftColor: node.op === 'NOT' ? 'warning.main' : 'secondary.main',
      bgcolor: alpha(
        node.op === 'NOT' ? theme.palette.warning.main : theme.palette.secondary.main,
        theme.palette.mode === 'dark' ? 0.08 : 0.04,
      ),
      display: 'flex',
      flexDirection: 'column',
      gap: 0.75,
      minWidth: 0,
    })}
  >
    <Box sx={{ display: 'flex', alignItems: 'center', gap: 0.75, flexWrap: 'wrap' }}>
      <ToggleButtonGroup
        size="small"
        exclusive
        value={node.op}
        onChange={(_, next: ZjLogicOp | null) => {
          if (!next) return
          const nextChildren =
            next === 'NOT' && node.children.length > 1
              ? [node.children[0]]
              : node.children.length === 0
                ? defaultLogicChildren(next)
                : node.children
          onChange({ ...node, op: next, children: nextChildren })
        }}
        sx={{ '& .MuiToggleButton-root': { py: 0.15, px: 0.85, fontSize: 11.5, fontWeight: 700 } }}
      >
        {LOGIC_RULE_TYPES.map((op) => (
          <ToggleButton key={op} value={op}>
            {op}
          </ToggleButton>
        ))}
      </ToggleButtonGroup>
      <Typography variant="caption" color="text.secondary">
        {LOGIC_OP_LABEL[node.op]}
      </Typography>
      <Box sx={{ flex: 1 }} />
      {canUnwrap && (
        <Tooltip title="取消取反（还原为内部条件）">
          <Button size="small" onClick={onUnwrap} sx={{ minWidth: 0, py: 0, px: 0.75, fontSize: 11.5 }}>
            取消取反
          </Button>
        </Tooltip>
      )}
      {total > 1 && (
        <>
          <IconButton size="small" disabled={index === 0} onClick={() => onMove(-1)} title="上移">
            <ArrowUpwardRounded sx={{ fontSize: 16 }} />
          </IconButton>
          <IconButton size="small" disabled={index === total - 1} onClick={() => onMove(1)} title="下移">
            <ArrowDownwardRounded sx={{ fontSize: 16 }} />
          </IconButton>
        </>
      )}
      {canDelete && (
        <IconButton size="small" color="error" onClick={onDelete} title="删除嵌套组">
          <DeleteOutlineRounded sx={{ fontSize: 16 }} />
        </IconButton>
      )}
    </Box>
    <LogicGroupBody
      op={node.op}
      nodes={node.children}
      depth={depth}
      processChoices={processChoices}
      onChange={(children) => onChange({ ...node, children })}
    />
  </Box>
)
