import { Box, Dialog, DialogContent, DialogTitle } from '@mui/material'
import { QRCodeSVG } from 'qrcode.react'
import { useTranslation } from 'react-i18next'

interface Props {
  value: string
  onClose: () => void
}

export const QrViewer = ({ value, onClose }: Props) => {
  const { t } = useTranslation()

  return (
    <Dialog open onClose={onClose} maxWidth="xs">
      <DialogTitle>{t('profiles.modals.qrViewer.title')}</DialogTitle>
      <DialogContent sx={{ pb: 3 }}>
        <Box
          sx={{
            display: 'flex',
            justifyContent: 'center',
            p: 2,
            bgcolor: '#fff',
            borderRadius: 1,
          }}
        >
          <QRCodeSVG value={value} size={256} level="M" />
        </Box>
      </DialogContent>
    </Dialog>
  )
}
