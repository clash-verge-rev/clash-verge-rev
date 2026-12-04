// ZJ 定制：点击 ZJ 规则后弹出的编辑框
import {
  Box,
  Button,
  Checkbox,
  Dialog,
  DialogActions,
  DialogContent,
  DialogTitle,
  FormControlLabel,
  Switch,
  TextField,
  Typography,
} from '@mui/material'
import { useState } from 'react'

import { ZjLogicBuilder } from './zj-logic-builder'
import {
  createSimpleNode,
  defaultLogicChildren,
  formatLogicValue,
  isLogicRuleType,
} from './zj-logic-rule'
import { ZjPolicySelect } from './zj-policy-select'
import type { PolicyOptions } from './zj-rule-utils'
import {
  processChoicesOf,
  ruleTypeInfo,
  supportsNoResolve,
  validateZjRule,
  type ZjRuleItem,
} from './zjrules-doc'
import {
  ZjProcessModeHint,
  ZjRuleTypeSelect,
  ZjRuleGroupPicker,
} from './zjrules-fields'
import { ZJ_RULE_TYPE_VALUE_LAYOUT } from './zjrules-fields-layout'

export interface ZjRuleEditTarget {
  rule: ZjRuleItem
  groupName: string
  hidden?: boolean
  inheritedHidden?: boolean
}

interface Props {
  target: ZjRuleEditTarget | null
  groups: string[]
  policies: PolicyOptions
  duplicateOf: (rule: ZjRuleItem) => string
  onClose: () => void
  onSave: (rule: ZjRuleItem, groupName: string, hidden: boolean) => void
  onDelete: (rule: ZjRuleItem) => void
}

export const ZjRuleEditDialog = ({ target, onClose, ...rest }: Props) => (
  <Dialog
    open={!!target}
    onClose={onClose}
    maxWidth={target && isLogicRuleType(target.rule.type) ? 'md' : 'sm'}
    fullWidth
  >
    {target && (
      <ZjRuleEditForm
        key={target.rule.id}
        {...rest}
        onClose={onClose}
        target={target}
      />
    )}
  </Dialog>
)

const ZjRuleEditForm = ({
  target,
  groups,
  policies,
  duplicateOf,
  onClose,
  onSave,
  onDelete,
}: Props & { target: ZjRuleEditTarget }) => {
  const original = target.rule
  const [hidden, setHidden] = useState(target.hidden ?? false)
  const [type, setType] = useState(original.type)
  const [value, setValue] = useState(original.value)
  const [policy, setPolicy] = useState(original.policy)
  const [comment, setComment] = useState(original.comment)
  const [enabled, setEnabled] = useState(original.enabled)
  const [noResolve, setNoResolve] = useState(original.noResolve)
  const [group, setGroup] = useState(target.groupName)
  const [choices] = useState(() => processChoicesOf(original.value))

  const isLogic = isLogicRuleType(type)

  const handleTypeChange = (nextType: string) => {
    const wasLogic = isLogicRuleType(type)
    const willBeLogic = isLogicRuleType(nextType)
    setType(nextType)
    if (!wasLogic && willBeLogic) {
      const trimmedVal = value.trim()
      if (trimmedVal) {
        const first = createSimpleNode(type, trimmedVal, supportsNoResolve(type) && noResolve)
        const children =
          nextType === 'NOT'
            ? [first]
            : [first, createSimpleNode('NETWORK', 'udp')]
        setValue(formatLogicValue(children))
      } else {
        setValue(formatLogicValue(defaultLogicChildren(nextType)))
      }
    } else if (wasLogic && !willBeLogic) {
      setValue('')
    }
  }

  const error = validateZjRule(type, value, policy)
  const next: ZjRuleItem = {
    ...original,
    type,
    value: value.trim(),
    policy,
    comment,
    enabled,
    noResolve: supportsNoResolve(type) && noResolve,
  }
  const duplicate = error ? '' : duplicateOf(next)

  return (
    <>
      <DialogTitle>编辑规则</DialogTitle>
      <DialogContent>
        <Box sx={{ display: 'flex', flexDirection: 'column', gap: 2, pt: 1 }}>
          <Box sx={ZJ_RULE_TYPE_VALUE_LAYOUT}>
            <ZjRuleTypeSelect value={type} onChange={handleTypeChange} />
            {!isLogic && (
              <TextField
                size="small"
                label="值"
                sx={{ minWidth: 0 }}
                fullWidth
                value={value}
                placeholder={ruleTypeInfo(type)?.example}
                onChange={(e) => setValue(e.target.value)}
                error={!!error}
                helperText={
                  error || (duplicate ? `与「${duplicate}」里的规则重复` : ' ')
                }
                slotProps={{
                  htmlInput: {
                    autoCorrect: 'off',
                    autoCapitalize: 'off',
                    spellCheck: false,
                  },
                }}
                autoFocus
              />
            )}
          </Box>
          {isLogic && (
            <ZjLogicBuilder
              op={type}
              value={value}
              policy={policy}
              onChange={setValue}
              error={error}
              duplicateWarning={duplicate ? `与「${duplicate}」里的规则重复` : ''}
            />
          )}
          {type === 'PROCESS-NAME' && (
            <ZjProcessModeHint
              value={value}
              choices={choices}
              onPick={setValue}
            />
          )}
          <ZjPolicySelect value={policy} onChange={setPolicy} options={policies} />
          <Box sx={{ display: 'flex', gap: 1.5 }}>
            <ZjRuleGroupPicker
              value={group}
              onChange={setGroup}
              groups={groups}
            />
            <TextField
              size="small"
              label="备注"
              fullWidth
              value={comment}
              onChange={(e) => setComment(e.target.value)}
              helperText=" "
            />
          </Box>
          <Box sx={{ display: 'flex', gap: 3, flexWrap: 'wrap' }}>
            <FormControlLabel
              control={
                <Switch
                  checked={enabled}
                  onChange={(e) => setEnabled(e.target.checked)}
                />
              }
              label={enabled ? '启用' : '已停用（保留在文件里，但不生效）'}
            />
            <FormControlLabel
              control={<Switch checked={!hidden} disabled={target.inheritedHidden} onChange={(e) => setHidden(!e.target.checked)} />}
              label={target.inheritedHidden ? '被分组隐藏（请在组头取消）' : hidden ? '连接列表隐藏' : '连接列表显示'}
            />
            {supportsNoResolve(type) && (
              <FormControlLabel
                control={
                  <Checkbox
                    checked={noResolve}
                    onChange={(e) => setNoResolve(e.target.checked)}
                  />
                }
                label="不做 DNS 解析（no-resolve）"
              />
            )}
          </Box>
          {group.trim() !== target.groupName.trim() && (
            <Typography variant="caption" color="text.secondary">
              换分组后，这条规则会放到新分组的最上面。
            </Typography>
          )}
        </Box>
      </DialogContent>
      <DialogActions>
        <Button color="error" onClick={() => onDelete(original)}>
          删除
        </Button>
        <Box sx={{ flex: 1 }} />
        <Button onClick={onClose}>取消</Button>
        <Button
          variant="contained"
          disabled={!!error}
          onClick={() => onSave(next, group, hidden)}
        >
          确定
        </Button>
      </DialogActions>
    </>
  )
}
