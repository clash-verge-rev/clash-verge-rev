// ZJ 定制：查看/移除所有隐藏引用（含自定义文本），保存编辑器后生效。
import { DeleteOutlineRounded } from '@mui/icons-material'
import { Alert, Button, Dialog, DialogActions, DialogContent, DialogTitle, IconButton, List, ListItem, ListItemText } from '@mui/material'

import type { ZjHiddenEntry } from './zjhidden'

export const ZjHiddenDialog = ({ open, entries, onDelete, onClose }: {
  open: boolean
  entries: ZjHiddenEntry[]
  onDelete: (id: string) => void
  onClose: () => void
}) => (
  <Dialog open={open} onClose={onClose} fullWidth maxWidth="sm">
    <DialogTitle>隐藏列表</DialogTitle>
    <DialogContent>
      <Alert severity="info">仅影响 ZJ连接显示，不停用规则。删除引用后点编辑器的「保存」。分组隐藏优先，单条无法覆盖；value 同名时先按分组解释。</Alert>
      <List>
        {entries.map((h) => (
          <ListItem key={h.id} secondaryAction={<IconButton onClick={() => onDelete(h.id)} title="移除隐藏"><DeleteOutlineRounded /></IconButton>}>
            <ListItemText primary={h.custom !== undefined ? `自定义：${h.custom}` : h.host !== undefined ? `主机：${h.host}` : h.process !== undefined ? `进程：${h.process}` : h.group !== undefined ? `分组：${h.group}` : `${h.type ? `${h.type}：` : '值/分组：'}${h.value ?? '（未知条目，可删除或原文编辑）'}`} />
          </ListItem>
        ))}
      </List>
      {!entries.length && '暂无隐藏项'}
    </DialogContent>
    <DialogActions><Button onClick={onClose}>返回</Button></DialogActions>
  </Dialog>
)
