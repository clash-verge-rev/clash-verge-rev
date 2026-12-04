// ZJ 定制：ZJ规则编辑器自己的提示条，显示在窗口顶部正中。
// 不用全局 showNotice（它的位置是全局设置，会影响官方页面），只在这个编辑器里用。
import { Alert, Snackbar } from '@mui/material'

export type ZjToastType = 'success' | 'error' | 'info' | 'warning'

export interface ZjToastState {
  id: number
  type: ZjToastType
  text: string
}

export const ZjToast = ({
  toast,
  onClose,
}: {
  toast: ZjToastState | null
  onClose: () => void
}) => {
  if (!toast) return null
  return (
    <Snackbar
      key={toast.id}
      open
      anchorOrigin={{ vertical: 'top', horizontal: 'center' }}
      autoHideDuration={toast.type === 'error' ? 6000 : 2500}
      onClose={(_, reason) => {
        if (reason !== 'clickaway') onClose()
      }}
    >
      <Alert
        severity={toast.type}
        variant="filled"
        onClose={onClose}
        sx={{ maxWidth: 560, whiteSpace: 'pre-wrap', wordBreak: 'break-word' }}
      >
        {toast.text}
      </Alert>
    </Snackbar>
  )
}
