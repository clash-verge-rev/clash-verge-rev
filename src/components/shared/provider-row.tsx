import { RefreshRounded } from '@mui/icons-material'
import {
  Box,
  Divider,
  IconButton,
  ListItem,
  ListItemText,
  Typography,
  alpha,
  type Theme,
} from '@mui/material'
import type { ReactNode } from 'react'

interface Props {
  name: string
  badges: ReactNode
  updatedAt: string
  updatedAtLabel: string
  updating: boolean
  updateLabel: string
  onUpdate: () => void
  hoverBorder?: (theme: Theme) => string
  children: ReactNode
}

export function ProviderRow({
  name,
  badges,
  updatedAt,
  updatedAtLabel,
  updating,
  updateLabel,
  onUpdate,
  hoverBorder,
  children,
}: Props) {
  return (
    <ListItem
      sx={(theme) => {
        const { mode, primary } = theme.palette
        return {
          p: 0,
          mb: '8px',
          borderRadius: 2,
          overflow: 'hidden',
          transition: 'all 0.2s',
          backgroundColor: mode === 'light' ? '#ffffff' : '#24252f',
          '&:hover': {
            backgroundColor: alpha(primary.main, mode === 'light' ? 0.1 : 0.2),
            borderColor: hoverBorder?.(theme),
          },
        }
      }}
    >
      <ListItemText
        sx={{ px: 2, py: 1 }}
        primary={
          <Box
            sx={{
              display: 'flex',
              justifyContent: 'space-between',
              alignItems: 'center',
            }}
          >
            <Typography
              variant="subtitle1"
              component="div"
              noWrap
              title={name}
              sx={{ display: 'flex', alignItems: 'center' }}
            >
              <span style={{ marginRight: '8px' }}>{name}</span>
              {badges}
            </Typography>
            <Typography variant="body2" color="text.secondary" noWrap>
              <small>{updatedAtLabel}: </small>
              {updatedAt}
            </Typography>
          </Box>
        }
        secondary={children}
      />
      <Divider orientation="vertical" flexItem />
      <Box
        sx={{
          width: 40,
          display: 'flex',
          justifyContent: 'center',
          alignItems: 'center',
        }}
      >
        <IconButton
          size="small"
          color="primary"
          onClick={onUpdate}
          disabled={updating}
          aria-label={updateLabel}
          title={updateLabel}
          sx={{
            animation: updating ? 'spin 1s linear infinite' : 'none',
            '@keyframes spin': {
              '0%': { transform: 'rotate(0deg)' },
              '100%': { transform: 'rotate(360deg)' },
            },
          }}
        >
          <RefreshRounded />
        </IconButton>
      </Box>
    </ListItem>
  )
}
