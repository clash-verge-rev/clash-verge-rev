// ZJ 定制：ZJ 规则分组的新建/编辑（组名 + 备注）、删除确认
import {
  Button,
  Dialog,
  DialogActions,
  DialogContent,
  DialogContentText,
  DialogTitle,
  TextField,
} from '@mui/material'
import { useState } from 'react'

export interface ZjRuleGroupTarget {
  mode: 'add' | 'edit'
  id?: string
  name: string
  comment: string
}

interface GroupDialogProps {
  validate: (name: string, selfId?: string) => string
  onClose: () => void
  onSubmit: (target: ZjRuleGroupTarget, name: string, comment: string) => void
}

export const ZjRuleGroupDialog = ({
  target,
  ...rest
}: GroupDialogProps & { target: ZjRuleGroupTarget | null }) => (
  <Dialog open={!!target} onClose={rest.onClose} maxWidth="xs" fullWidth>
    {target && (
      <ZjRuleGroupForm
        key={`${target.mode}-${target.id ?? ''}`}
        target={target}
        {...rest}
      />
    )}
  </Dialog>
)

const ZjRuleGroupForm = ({
  target,
  validate,
  onClose,
  onSubmit,
}: GroupDialogProps & { target: ZjRuleGroupTarget }) => {
  const [name, setName] = useState(target.name)
  const [comment, setComment] = useState(target.comment)
  const error = validate(name, target.id)
  const submit = () => {
    if (!error) onSubmit(target, name.trim(), comment.trim())
  }
  const onKeyDown = (e: React.KeyboardEvent) => {
    if (e.key === 'Enter' && !e.nativeEvent.isComposing) submit()
  }
  return (
    <>
      <DialogTitle>{target.mode === 'add' ? '新建分组' : '编辑分组'}</DialogTitle>
      <DialogContent>
        <TextField
          autoFocus
          fullWidth
          size="small"
          label="分组名"
          placeholder="例如 Apple、Google"
          value={name}
          onChange={(e) => setName(e.target.value)}
          onKeyDown={onKeyDown}
          error={!!name && !!error}
          helperText={(name && error) || ' '}
          sx={{ mt: 1 }}
        />
        <TextField
          fullWidth
          size="small"
          label="备注（可不填）"
          placeholder="例如 苹果全家桶，走代理"
          value={comment}
          onChange={(e) => setComment(e.target.value)}
          onKeyDown={onKeyDown}
          helperText="显示在分组标题右边"
          sx={{ mt: 1 }}
        />
      </DialogContent>
      <DialogActions>
        <Button onClick={onClose}>取消</Button>
        <Button variant="contained" disabled={!!error} onClick={submit}>
          确定
        </Button>
      </DialogActions>
    </>
  )
}

export const ZjRuleGroupDeleteDialog = ({
  target,
  onClose,
  onConfirm,
}: {
  target: { id: string; name: string; count: number } | null
  onClose: () => void
  onConfirm: (id: string, keepRules: boolean) => void
}) => (
  <Dialog open={!!target} onClose={onClose} maxWidth="xs" fullWidth>
    {target && (
      <>
        <DialogTitle>删除分组「{target.name}」</DialogTitle>
        <DialogContent>
          <DialogContentText>
            {target.count > 0
              ? `这个分组里有 ${target.count} 条规则，要怎么处理？`
              : '这个分组是空的，确定删除吗？'}
          </DialogContentText>
        </DialogContent>
        <DialogActions>
          <Button onClick={onClose}>取消</Button>
          {target.count > 0 && (
            <Button onClick={() => onConfirm(target.id, true)}>
              规则移到未分组
            </Button>
          )}
          <Button color="error" onClick={() => onConfirm(target.id, false)}>
            {target.count > 0 ? '连同规则一起删除' : '删除'}
          </Button>
        </DialogActions>
      </>
    )}
  </Dialog>
)

export const ZjConfirmDialog = ({
  open,
  title,
  text,
  confirmText,
  onClose,
  onConfirm,
}: {
  open: boolean
  title: string
  text: string
  confirmText: string
  onClose: () => void
  onConfirm: () => void
}) => (
  <Dialog open={open} onClose={onClose} maxWidth="xs" fullWidth>
    <DialogTitle>{title}</DialogTitle>
    <DialogContent>
      <DialogContentText>{text}</DialogContentText>
    </DialogContent>
    <DialogActions>
      <Button onClick={onClose}>取消</Button>
      <Button color="error" onClick={onConfirm}>
        {confirmText}
      </Button>
    </DialogActions>
  </Dialog>
)
