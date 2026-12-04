// ZJ 定制：连接右键「新增隐藏项」对话框（主机 / 规则 / 进程）
import {
  Alert,
  Box,
  Button,
  Dialog,
  DialogActions,
  DialogContent,
  DialogTitle,
  MenuItem,
  TextField,
  Typography,
} from '@mui/material'
import { useState } from 'react'

import { isIP, registrableDomain } from './zj-rule-utils'
import {
  connectionHideValues,
  normalizedRuleType,
  type ZjHiddenEntry,
  type ZjHiddenKind,
} from './zjhidden'
import { newZjId } from './zjrules-doc'

const KIND_LABEL: Record<ZjHiddenKind, string> = {
  host: '主机',
  rule: '规则',
  process: '进程',
}

interface Props {
  target: IConnectionsItem | null
  preferredKind?: ZjHiddenKind | null
  saving: boolean
  onClose: () => void
  onSubmit: (entry: ZjHiddenEntry) => void
}

export const ZjAddHiddenDialog = ({
  target,
  preferredKind,
  ...rest
}: Props) => (
  <Dialog open={!!target} onClose={rest.onClose} maxWidth="sm" fullWidth>
    {target && (
      <ZjAddHiddenForm
        key={`${target.id}-${preferredKind ?? ''}`}
        target={target}
        preferredKind={preferredKind}
        {...rest}
      />
    )}
  </Dialog>
)

const ZjAddHiddenForm = ({
  target,
  preferredKind,
  saving,
  onClose,
  onSubmit,
}: Props & { target: IConnectionsItem }) => {
  const values = connectionHideValues(target)
  const [kind, setKind] = useState<ZjHiddenKind>(() => {
    const fallback: ZjHiddenKind = values.rule
      ? 'rule'
      : values.host
        ? 'host'
        : 'process'
    return preferredKind && values[preferredKind] ? preferredKind : fallback
  })
  const [host, setHost] = useState(() =>
    values.host && !isIP(values.host)
      ? registrableDomain(values.host)
      : values.host,
  )
  const [process, setProcess] = useState(values.process)
  const [ruleValue, setRuleValue] = useState(values.rule?.value ?? '')

  const ruleType = values.rule?.type ?? ''
  const ruleIsMatch = normalizedRuleType(ruleType) === 'match'
  const error =
    kind === 'host'
      ? host.trim()
        ? ''
        : '主机不能为空'
      : kind === 'process'
        ? process.trim()
          ? ''
          : '进程不能为空'
        : !ruleType
          ? '当前连接没有规则类型，无法隐藏规则'
          : !ruleValue.trim() && !ruleIsMatch
            ? '规则值不能为空'
            : ''

  const submit = () => {
    if (error || saving) return
    if (kind === 'host') onSubmit({ id: newZjId(), host: host.trim() })
    else if (kind === 'process')
      onSubmit({ id: newZjId(), process: process.trim() })
    else onSubmit({ id: newZjId(), type: ruleType, value: ruleValue.trim() })
  }

  return (
    <>
      <DialogTitle>
        新增隐藏项
        <Typography variant="body2" color="text.secondary" noWrap>
          {values.host || values.process || '当前连接'}
        </Typography>
      </DialogTitle>
      <DialogContent>
        <Box sx={{ display: 'flex', flexDirection: 'column', gap: 2, pt: 1 }}>
          <Alert severity="info">
            隐藏只影响 ZJ连接显示，不停用规则、不关闭连接；保存到 ZJ 规则文件的
            hidden 列表。
          </Alert>
          <TextField
            select
            size="small"
            label="隐藏类型"
            value={kind}
            onChange={(e) => setKind(e.target.value as ZjHiddenKind)}
            disabled={saving}
          >
            {(Object.keys(KIND_LABEL) as ZjHiddenKind[]).map((key) => (
              <MenuItem key={key} value={key} disabled={!values[key]}>
                {KIND_LABEL[key]}
              </MenuItem>
            ))}
          </TextField>
          {kind === 'host' && (
            <TextField
              size="small"
              fullWidth
              label="主机"
              value={host}
              onChange={(e) => setHost(e.target.value)}
              disabled={saving}
              error={!!error}
              helperText={
                error ||
                '默认提取主域名；按主域名匹配，包含子域名；IP 精确匹配，忽略大小写'
              }
              autoFocus
            />
          )}
          {kind === 'process' && (
            <TextField
              size="small"
              fullWidth
              label="进程"
              value={process}
              onChange={(e) => setProcess(e.target.value)}
              disabled={saving}
              error={!!error}
              helperText={error || '按进程名或完整路径精确匹配，忽略大小写'}
              autoFocus
            />
          )}
          {kind === 'rule' && (
            <>
              <TextField
                size="small"
                fullWidth
                label="规则类型"
                value={ruleType}
                disabled
                helperText="使用当前连接命中的规则类型"
              />
              <TextField
                size="small"
                fullWidth
                label="规则值"
                value={ruleValue}
                onChange={(e) => setRuleValue(e.target.value)}
                disabled={saving}
                error={!!error}
                helperText={
                  error ||
                  (ruleIsMatch
                    ? 'Match 可以没有规则值'
                    : '按规则类型和规则值精确匹配，不要求该规则来自 ZJ 文件')
                }
                autoFocus
              />
            </>
          )}
        </Box>
      </DialogContent>
      <DialogActions>
        <Button onClick={onClose} disabled={saving}>
          取消
        </Button>
        <Button
          variant="contained"
          onClick={submit}
          disabled={!!error || saving}
        >
          增加
        </Button>
      </DialogActions>
    </>
  )
}
