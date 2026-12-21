import {
  ArrowForwardRounded,
  CloseRounded,
  InfoOutlined,
} from '@mui/icons-material'
import {
  Box,
  Button,
  IconButton,
  Popover,
  Stack,
  Typography,
} from '@mui/material'
import { useId, useState } from 'react'
import { useTranslation } from 'react-i18next'

type Props = {
  settings: NonNullable<IVergeConfig['tailscale']>
  hasRoutes: boolean
}

export function TailscaleRoutingHelp({ settings, hasRoutes }: Props) {
  const { t } = useTranslation()
  const [anchor, setAnchor] = useState<HTMLButtonElement | null>(null)
  const id = useId()
  const close = () => setAnchor(null)
  const label = t('settings.modals.tailscale.routing.title')
  const exit = settings.exit_node_mode
  const targets = [
    settings.default_ranges && t('settings.modals.tailscale.routing.devices'),
    settings.magic_dns.trim() && t('settings.modals.tailscale.routing.domains'),
    hasRoutes && t('settings.modals.tailscale.routing.networks'),
  ].filter(Boolean)
  const rows: [string, string][] = []
  if (targets.length) {
    rows.push([targets.join('\n'), t('settings.modals.tailscale.title')])
  }
  if (exit !== 'all') {
    rows.push([
      exit === 'off'
        ? t('settings.modals.tailscale.routing.other')
        : t('settings.modals.tailscale.routing.matched'),
      t('settings.modals.tailscale.routing.original'),
    ])
  }
  if (exit !== 'off') {
    if (settings.exit_node_allow_lan_access) {
      rows.push([
        t('settings.modals.tailscale.routing.lan'),
        t('proxies.page.modes.direct'),
      ])
    }
    rows.push([
      t('settings.modals.tailscale.routing.other'),
      t('settings.modals.tailscale.routing.exit'),
    ])
  }

  return (
    <>
      <Button
        size="small"
        startIcon={<InfoOutlined />}
        aria-label={label}
        aria-haspopup="dialog"
        aria-expanded={!!anchor}
        aria-controls={anchor ? id : undefined}
        onClick={(event) => setAnchor(event.currentTarget)}
        sx={{ textTransform: 'none' }}
      >
        {label}
      </Button>
      <Popover
        open={!!anchor}
        anchorEl={anchor}
        onClose={close}
        anchorOrigin={{ vertical: 'bottom', horizontal: 'right' }}
        transformOrigin={{ vertical: 'top', horizontal: 'right' }}
        slotProps={{
          paper: {
            id,
            role: 'dialog',
            'aria-label': label,
            sx: { width: 400, p: 2, boxSizing: 'border-box', borderRadius: 2 },
          },
        }}
      >
        <Stack spacing={1.25}>
          <Stack
            direction="row"
            sx={{ alignItems: 'center', justifyContent: 'space-between' }}
          >
            <Typography variant="subtitle2">
              {!settings.enabled
                ? label
                : {
                    off: t('settings.modals.tailscale.exitOff'),
                    fallback: t('settings.modals.tailscale.exitFallback'),
                    all: t('settings.modals.tailscale.exitAll'),
                  }[exit]}
            </Typography>
            <IconButton
              size="small"
              aria-label={t('shared.actions.close')}
              onClick={close}
            >
              <CloseRounded fontSize="small" />
            </IconButton>
          </Stack>
          {settings.enabled ? (
            <>
              <Typography variant="body2">
                {t('settings.modals.tailscale.routing.order')}
              </Typography>
              <Stack
                component="ol"
                sx={{ m: 0, px: 1.5, bgcolor: 'action.hover', borderRadius: 1 }}
              >
                {rows.map(([target, route]) => (
                  <Box
                    key={target}
                    component="li"
                    sx={{
                      display: 'grid',
                      gridTemplateColumns: '1fr auto 1fr',
                      alignItems: 'center',
                      gap: 1,
                      py: 1.25,
                      whiteSpace: 'pre-line',
                      overflowWrap: 'anywhere',
                      '& + li': { borderTop: 1, borderColor: 'divider' },
                    }}
                  >
                    <Typography variant="body2">{target}</Typography>
                    <ArrowForwardRounded fontSize="small" color="action" />
                    <Typography
                      variant="body2"
                      color="primary"
                      sx={{ textAlign: 'end', fontWeight: 500 }}
                    >
                      {route}
                    </Typography>
                  </Box>
                ))}
              </Stack>
              {exit === 'all' && (
                <Typography variant="body2" color="warning.main">
                  {t('settings.modals.tailscale.routing.skip')}
                </Typography>
              )}
              <Typography variant="caption" color="text.secondary">
                {t('settings.modals.tailscale.routing.offline')}
              </Typography>
            </>
          ) : (
            <Typography variant="body2">
              {t('settings.modals.tailscale.routing.disabled')}
            </Typography>
          )}
        </Stack>
      </Popover>
    </>
  )
}
