import { Close, CropSquare, FilterNone, Minimize } from '@mui/icons-material'
import { Box, IconButton } from '@mui/material'

import { useWindowControls } from '@/hooks/use-window'

export const WindowControls = () => {
  const { maximized, minimize, close, toggleMaximize } = useWindowControls()

  return (
    <Box
      sx={{
        display: 'flex',
        gap: 1,
        alignItems: 'center',
        '> button': {
          cursor: 'default',
        },
      }}
    >
      <IconButton size="small" sx={{ fontSize: 14 }} onClick={close}>
        <Close fontSize="inherit" color="inherit" />
      </IconButton>
      <IconButton size="small" sx={{ fontSize: 14 }} onClick={minimize}>
        <Minimize fontSize="inherit" color="inherit" />
      </IconButton>
      <IconButton size="small" sx={{ fontSize: 14 }} onClick={toggleMaximize}>
        {maximized ? (
          <FilterNone fontSize="inherit" color="inherit" />
        ) : (
          <CropSquare fontSize="inherit" color="inherit" />
        )}
      </IconButton>
    </Box>
  )
}
