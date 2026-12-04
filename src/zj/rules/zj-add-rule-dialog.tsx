// ZJ 定制：仿 Surge 的“增加规则”对话框（域名 / 进程两种）
import {
  Alert,
  Box,
  Button,
  Checkbox,
  Chip,
  Dialog,
  DialogActions,
  DialogContent,
  DialogTitle,
  FormControlLabel,
  Radio,
  RadioGroup,
  Tab,
  Tabs,
  TextField,
  Typography,
} from '@mui/material'
import { useLockFn } from 'ahooks'
import { useEffect, useMemo, useState } from 'react'

import { useProxiesData } from '@/providers/app-data-context'
import { showNotice } from '@/services/notice-service'

import { ZjLogicBuilder } from './zj-logic-builder'
import {
  defaultLogicChildren,
  extractConnectionConditions,
  formatLogicValue,
  isLogicRuleType,
  LOGIC_RULE_TYPES,
  type ConnectionConditionOption,
  type ZjLogicOp,
} from './zj-logic-rule'
import { ZjPolicySelect } from './zj-policy-select'
import {
  appBundlePrefix,
  collectPolicies,
  isIP,
  isIPv6,
  registrableDomain,
} from './zj-rule-utils'
import {
  addZjRule,
  errorText,
  getLastRuleGroup,
  type ProcessMode,
  readZjRulesText,
  ruleGroupNamesOf,
  supportsNoResolve,
  validateZjRule,
} from './zjrules-doc'
import { ZjProcessModeHint, ZjRuleGroupPicker, ZjRuleTypeSelect } from './zjrules-fields'
import { ZJ_RULE_TYPE_VALUE_LAYOUT } from './zjrules-fields-layout'

export type ZjRuleTarget =
  | { kind: 'domain'; connection: IConnectionsItem }
  | { kind: 'process'; connection: IConnectionsItem }
  | { kind: 'logic'; connection: IConnectionsItem }

interface Props {
  target: ZjRuleTarget | null
  onClose: () => void
}

const DOMAIN_TYPES = [
  'DOMAIN-SUFFIX',
  'DOMAIN',
  'DOMAIN-KEYWORD',
  'DOMAIN-WILDCARD',
] as const
const IP_TYPES = ['IP-CIDR', 'IP-CIDR6'] as const

const initialState = (
  target: ZjRuleTarget,
  defaultPolicy: string,
  logicOptions: ConnectionConditionOption[],
) => {
  const meta = target.connection.metadata
  if (target.kind === 'logic') {
    const picked = logicOptions.filter((opt) => opt.defaultChecked)
    const active = picked.length > 0 ? picked : logicOptions.slice(0, 2)
    const nodes = active.length > 0 ? active.map((opt) => opt.node()) : defaultLogicChildren('AND')
    return {
      ruleType: 'AND',
      value: formatLogicValue(nodes),
      policy: defaultPolicy,
      checkedKeys: active.map((opt) => opt.key),
    }
  }
  if (target.kind === 'process') {
    return {
      ruleType: 'PROCESS-NAME',
      value:
        appBundlePrefix(meta.processPath) ||
        meta.processPath ||
        meta.process ||
        '',
      policy: defaultPolicy,
      checkedKeys: [] as ConnectionConditionOption['key'][],
    }
  }
  if (meta.host && !isIP(meta.host)) {
    return {
      ruleType: 'DOMAIN-SUFFIX',
      value: registrableDomain(meta.host),
      policy: defaultPolicy,
      checkedKeys: [] as ConnectionConditionOption['key'][],
    }
  }
  const ip = meta.host || meta.destinationIP || ''
  const v6 = isIPv6(ip)
  return {
    ruleType: v6 ? 'IP-CIDR6' : 'IP-CIDR',
    value: `${ip}/${v6 ? 128 : 32}`,
    policy: defaultPolicy,
    checkedKeys: [] as ConnectionConditionOption['key'][],
  }
}

export const ZjAddRuleDialog = ({ target, onClose }: Props) => (
  <Dialog
    open={!!target}
    onClose={onClose}
    maxWidth={target?.kind === 'logic' ? 'md' : 'sm'}
    fullWidth
  >
    {target && (
      <ZjAddRuleForm
        key={`${target.kind}-${target.connection.id}`}
        target={target}
        onClose={onClose}
      />
    )}
  </Dialog>
)

const ZjAddRuleForm = ({
  target,
  onClose,
}: {
  target: ZjRuleTarget
  onClose: () => void
}) => {
  const { proxyView } = useProxiesData()
  const policies = useMemo(() => collectPolicies(proxyView), [proxyView])
  const logicOptions = useMemo(
    () => (target.kind === 'logic' ? extractConnectionConditions(target.connection) : []),
    [target],
  )
  const [initial] = useState(() =>
    initialState(target, policies.groups[0] ?? 'DIRECT', logicOptions),
  )

  const [tab, setTab] = useState<'new' | 'ruleset'>('new')
  const [ruleType, setRuleType] = useState(initial.ruleType)
  const [value, setValue] = useState(initial.value)
  const [checkedKeys, setCheckedKeys] = useState<ConnectionConditionOption['key'][]>(
    initial.checkedKeys,
  )
  const [policy, setPolicy] = useState(initial.policy)
  const [noResolve, setNoResolve] = useState(true)
  const [comment, setComment] = useState('')
  const [group, setGroup] = useState('')
  const [groups, setGroups] = useState<string[] | null>(null)

  useEffect(() => {
    let alive = true
    readZjRulesText()
      .then((text) => {
        if (!alive) return
        const names = ruleGroupNamesOf(text)
        const last = getLastRuleGroup()
        setGroup(names.includes(last) ? last : '')
        setGroups(names)
      })
      .catch(() => {
        if (alive) setGroups([])
      })
    return () => {
      alive = false
    }
  }, [])

  const meta = target.connection.metadata
  const isProcess = target.kind === 'process'
  const isLogic = target.kind === 'logic'
  const ipTarget = !isProcess && !isLogic && !meta.host && !!meta.destinationIP

  const domainHost = meta.host || meta.destinationIP || ''
  const typeOptions: readonly string[] = isLogic
    ? LOGIC_RULE_TYPES
    : isProcess
      ? ['PROCESS-NAME']
      : ipTarget || isIP(meta.host)
        ? IP_TYPES
        : DOMAIN_TYPES

  const processChoices: Record<ProcessMode, string> = {
    name: meta.process ?? '',
    path: meta.processPath ?? '',
    bundle: appBundlePrefix(meta.processPath),
  }

  const rebuildFromKeys = (nextKeys: ConnectionConditionOption['key'][], op: ZjLogicOp) => {
    const keys = op === 'NOT' ? nextKeys.slice(0, 1) : nextKeys
    setCheckedKeys(keys)
    const nodes = logicOptions
      .filter((opt) => keys.includes(opt.key))
      .map((opt) => opt.node())
    if (nodes.length > 0) {
      setValue(formatLogicValue(nodes))
    }
  }

  const toggleConditionChip = (key: ConnectionConditionOption['key']) => {
    if (!isLogicRuleType(ruleType)) return
    if (ruleType === 'NOT') {
      rebuildFromKeys([key], 'NOT')
      return
    }
    const exists = checkedKeys.includes(key)
    if (exists && checkedKeys.length <= 1) return
    const nextKeys = exists
      ? checkedKeys.filter((k) => k !== key)
      : [...checkedKeys, key]
    rebuildFromKeys(nextKeys, ruleType)
  }

  const onTypeChange = (next: string) => {
    setRuleType(next)
    if (isLogic && isLogicRuleType(next)) {
      if (next === 'NOT' && checkedKeys.length > 1) {
        rebuildFromKeys(checkedKeys.slice(0, 1), 'NOT')
      }
      return
    }
    if (!meta.host || isIP(meta.host)) return
    if (next === 'DOMAIN-SUFFIX') setValue(registrableDomain(meta.host))
    else if (next === 'DOMAIN') setValue(meta.host)
    else if (next === 'DOMAIN-KEYWORD')
      setValue(registrableDomain(meta.host).split('.')[0])
    else if (next === 'DOMAIN-WILDCARD')
      setValue(`*.${registrableDomain(meta.host)}`)
  }

  const trimmed = value.trim()
  const error = validateZjRule(ruleType, trimmed, policy)

  const onSubmit = useLockFn(async () => {
    if (error || tab !== 'new') return
    try {
      const { replaced } = await addZjRule(
        {
          type: ruleType,
          value: trimmed,
          policy,
          comment: comment.trim(),
          enabled: true,
          noResolve: supportsNoResolve(ruleType) && noResolve,
        },
        group,
      )
      showNotice.success(
        `${replaced ? '规则已更新' : '规则已添加'}：${ruleType} → ${policy}`,
      )
      onClose()
    } catch (err) {
      showNotice.error(errorText(err))
    }
  })

  return (
    <>
      <DialogTitle>
        {isLogic
          ? '为当前连接增加组合规则（AND / OR / NOT）'
          : isProcess
            ? '为进程添加规则'
            : '为当前连接设置规则'}
        <Typography variant="body2" color="text.secondary" noWrap>
          {isLogic
            ? `${meta.process || meta.processPath || '未知进程'} · ${domainHost || '未知主机'}${meta.destinationPort ? `:${meta.destinationPort}` : ''} (${meta.network.toUpperCase()})`
            : isProcess
              ? meta.processPath || meta.process
              : domainHost}
        </Typography>
      </DialogTitle>
      <DialogContent>
        <Box sx={{ display: 'flex', flexDirection: 'column', gap: 2, pt: 1 }}>
          <Box sx={ZJ_RULE_TYPE_VALUE_LAYOUT}>
            <ZjRuleTypeSelect value={ruleType} onChange={onTypeChange} types={typeOptions} disabled={isProcess} />
            {!isLogic && (
              <TextField
                size="small"
                label="值"
                sx={{ minWidth: 0 }}
                fullWidth
                value={value}
                onChange={(e) => setValue(e.target.value)}
                error={!!error}
                helperText={error || ' '}
                autoFocus
              />
            )}
          </Box>

          {isLogic && isLogicRuleType(ruleType) && (
            <>
              {logicOptions.length > 0 && (
                <Box sx={{ display: 'flex', alignItems: 'center', gap: 0.75, flexWrap: 'wrap' }}>
                  <Typography variant="caption" color="text.secondary">
                    从当前连接勾选条件：
                  </Typography>
                  {logicOptions.map((opt) => {
                    const selected = checkedKeys.includes(opt.key)
                    return (
                      <Chip
                        key={opt.key}
                        size="small"
                        label={opt.label}
                        color={selected ? 'primary' : 'default'}
                        variant={selected ? 'filled' : 'outlined'}
                        onClick={() => toggleConditionChip(opt.key)}
                        sx={{ cursor: 'pointer' }}
                      />
                    )
                  })}
                </Box>
              )}
              <ZjLogicBuilder
                op={ruleType}
                value={value}
                policy={policy}
                onChange={setValue}
                processChoices={processChoices}
                error={error}
              />
            </>
          )}

          {isProcess && (
            <ZjProcessModeHint
              value={value}
              choices={processChoices}
              onPick={setValue}
            />
          )}

          <Tabs
            value={tab}
            onChange={(_, next) => setTab(next)}
            variant="fullWidth"
            sx={{ minHeight: 36, '& .MuiTab-root': { minHeight: 36 } }}
          >
            <Tab value="new" label="增加新规则" />
            <Tab value="ruleset" label="增加到规则集" />
          </Tabs>

          {tab === 'new' ? (
            <>
              <ZjPolicySelect
                value={policy}
                onChange={setPolicy}
                options={policies}
              />
              <RadioGroup row value="permanent">
                <FormControlLabel
                  value="temporary"
                  control={<Radio size="small" />}
                  label="临时规则（暂待开发）"
                  disabled
                />
                <FormControlLabel
                  value="permanent"
                  control={<Radio size="small" />}
                  label="永久规则"
                />
              </RadioGroup>
              {supportsNoResolve(ruleType) && (
                <FormControlLabel
                  control={
                    <Checkbox
                      size="small"
                      checked={noResolve}
                      onChange={(e) => setNoResolve(e.target.checked)}
                    />
                  }
                  label="不为域名连接做 DNS 解析（no-resolve）"
                />
              )}
              <Box sx={{ display: 'flex', gap: 1.5 }}>
                {groups === null ? (
                  <TextField size="small" label="分组" fullWidth disabled />
                ) : (
                  <ZjRuleGroupPicker
                    value={group}
                    onChange={setGroup}
                    groups={groups}
                  />
                )}
                <TextField
                  size="small"
                  label="备注"
                  fullWidth
                  value={comment}
                  onChange={(e) => setComment(e.target.value)}
                  helperText=" "
                />
              </Box>
              <Typography variant="caption" color="text.secondary">
                保存在 ZJ 规则文件（profiles/zj-rules.yaml）里，生成配置时放到所有规则最前面，可在「ZJ规则」里管理。
              </Typography>
            </>
          ) : (
            <Alert severity="info">规则集功能暂待开发。</Alert>
          )}
        </Box>
      </DialogContent>
      <DialogActions>
        <Button onClick={onClose}>取消</Button>
        <Button
          variant="contained"
          onClick={onSubmit}
          disabled={!!error || tab !== 'new'}
        >
          增加
        </Button>
      </DialogActions>
    </>
  )
}
