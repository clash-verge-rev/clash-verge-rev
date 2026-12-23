import {
  Alert,
  Box,
  Button,
  Divider,
  FormControlLabel,
  MenuItem,
  Stack,
  TextField,
  Typography,
} from '@mui/material'
import { useLockFn, useUnmount } from 'ahooks'
import { useRef, useState } from 'react'
import { useTranslation } from 'react-i18next'
import isIP from 'validator/es/lib/isIP'

import { BaseDialog, Switch } from '@/components/base'
import { useClashMode, useRuntimeConfig } from '@/hooks/use-clash'
import { useVerge } from '@/hooks/use-verge'
import type { TailscaleSettings_Deserialize } from '@/services/bindings'
import { tailscaleRouteConflicts } from '@/services/cmds'
import { showNotice } from '@/services/notice-service'
import { watchTailscale, type TailscaleStatus } from '@/services/tailscale'
import { areValidIpCidrs } from '@/utils/network'
import { openExternalUrl } from '@/utils/open-external-url'
import { isRecord } from '@/utils/values'

import { TailscaleRoutingHelp } from './tailscale-routing-help'

type Settings = NonNullable<IVergeConfig['tailscale']>

const defaults: Settings = {
  enabled: true,
  hostname: 'verge',
  control_url: '',
  magic_dns: '',
  default_ranges: true,
  routes: [],
  accept_routes: false,
  exit_node_mode: 'off',
  exit_node: 'auto:any',
  exit_node_allow_lan_access: true,
}

function ConnectionStatus({ status }: { status: TailscaleStatus }) {
  const { t } = useTranslation()
  const labels = {
    starting: t('settings.modals.tailscale.starting'),
    login: t('settings.modals.tailscale.login'),
    approval: t('settings.modals.tailscale.approval'),
    connected: t('settings.modals.tailscale.connected'),
    authorized: t('settings.modals.tailscale.authorized'),
    unknown: t('settings.modals.tailscale.unknown'),
  }
  return (
    <Alert severity={status.state === 'connected' ? 'success' : 'info'}>
      {labels[status.state]}
      {status.state === 'login' && (
        <Box sx={{ mt: 1 }}>
          <Button
            variant="outlined"
            size="small"
            onClick={() => {
              void openExternalUrl(status.url).catch(showNotice.error)
            }}
          >
            {t('settings.modals.tailscale.openLogin')}
          </Button>
        </Box>
      )}
    </Alert>
  )
}

export function TailscaleViewer({ onClose }: { onClose: () => void }) {
  const { t } = useTranslation()
  const { verge, patchVerge } = useVerge()
  const { data: mode } = useClashMode()
  const [draft, setDraft] = useState(verge?.tailscale ?? defaults)
  const [routes, setRoutes] = useState(draft.routes.join(', '))
  const [key, setKey] = useState('')
  const [conflicts, setConflicts] = useState<string[]>([])
  const [busy, setBusy] = useState(false)
  const [applied, setApplied] = useState(false)
  const monitorRef = useRef<AbortController | null>(null)
  const [status, setStatus] = useState<TailscaleStatus>({
    state: 'starting',
    exitFailed: false,
  })
  const checkDns = !applied && draft.enabled && !!draft.magic_dns.trim()
  const { data: runtime } = useRuntimeConfig(checkDns)
  const abortMonitor = () => monitorRef.current?.abort()
  useUnmount(abortMonitor)
  const networks = routes.split(/[,;\s]+/).filter(Boolean)
  const invalid = !areValidIpCidrs(networks)
  const useExit = draft.exit_node_mode !== 'off'
  const exitNode = draft.exit_node.trim()
  const invalidExit = useExit && exitNode !== 'auto:any' && !isIP(exitNode)
  const edit = (patch: Partial<Settings>) => {
    setConflicts([])
    setDraft((prev) => ({ ...prev, ...patch }))
  }
  const save = useLockFn(async () => {
    setBusy(true)
    abortMonitor()
    const controller = new AbortController()
    const aborted = () => controller.signal.aborted
    monitorRef.current = controller
    try {
      const network = {
        ...draft,
        hostname: draft.hostname.trim(),
        control_url: draft.control_url.trim(),
        exit_node: exitNode,
        magic_dns: draft.magic_dns.trim().toLowerCase().replace(/\.$/, ''),
        routes: networks,
      }
      if (network.enabled) {
        const overlaps = await tailscaleRouteConflicts(network)
        if (aborted()) return
        if (overlaps.length && overlaps.join() !== conflicts.join()) {
          setConflicts(overlaps)
          return
        }
      }
      const [sessionId] = crypto.getRandomValues(new Uint32Array(1))
      setStatus({ state: 'starting', exitFailed: false })
      const probe = network.enabled
        ? await watchTailscale(
            network.control_url,
            sessionId,
            controller.signal,
            setStatus,
          )
        : undefined
      if (aborted()) return
      const tailscale = {
        ...network,
        session_id: network.enabled ? sessionId : undefined,
        auth_key: network.enabled && key.trim() ? key.trim() : undefined,
      } satisfies TailscaleSettings_Deserialize
      await patchVerge({ tailscale })
      if (aborted()) return
      setKey('')
      if (!network.enabled) {
        onClose()
        return
      }
      setDraft(network)
      setConflicts([])
      setApplied(true)
      void probe?.()
    } catch (error) {
      abortMonitor()
      showNotice.error(error)
    } finally {
      setBusy(false)
    }
  })
  const editApplied = () => {
    abortMonitor()
    setApplied(false)
  }
  const close = () => {
    if (!busy) onClose()
  }

  return (
    <BaseDialog
      open
      title={
        <Stack
          component="span"
          direction="row"
          sx={{ alignItems: 'center', justifyContent: 'space-between' }}
        >
          {t('settings.modals.tailscale.title')}
          <TailscaleRoutingHelp
            settings={draft}
            hasRoutes={networks.length > 0}
          />
        </Stack>
      }
      contentSx={{ width: 490, maxWidth: '100%', boxSizing: 'border-box' }}
      okBtn={
        applied
          ? t('shared.actions.close')
          : conflicts.length
            ? t('settings.modals.tailscale.override')
            : t('shared.actions.save')
      }
      cancelBtn={
        applied ? t('shared.actions.edit') : t('shared.actions.cancel')
      }
      loading={busy}
      disableOk={
        !applied &&
        draft.enabled &&
        (invalid || invalidExit || !draft.hostname.trim())
      }
      onClose={close}
      onCancel={applied ? editApplied : close}
      onOk={applied ? close : save}
    >
      <Stack data-settings-dialog="tailscale-viewer" spacing={2} sx={{ pt: 1 }}>
        {applied ? (
          <>
            <Typography variant="subtitle2">{draft.hostname}</Typography>
            <ConnectionStatus status={status} />
            {useExit &&
              (status.exitFailed ? (
                <Alert severity="warning">
                  {t('settings.modals.tailscale.exitFailed')}
                </Alert>
              ) : (
                <Typography variant="body2">
                  {t('settings.modals.tailscale.exitSelected', {
                    node: exitNode,
                  })}
                </Typography>
              ))}
          </>
        ) : (
          <>
            <Stack
              data-setting-target="settings.modals.tailscale.title"
              direction="row"
              sx={{ alignItems: 'center', justifyContent: 'space-between' }}
            >
              <Typography variant="body2">
                {t('settings.modals.tailscale.enable')}
              </Typography>
              <Switch
                checked={draft.enabled}
                disabled={busy}
                onChange={(_, enabled) => edit({ enabled })}
                slotProps={{
                  input: {
                    'aria-label': t('settings.modals.tailscale.enable'),
                  },
                }}
              />
            </Stack>
            {draft.enabled && (
              <>
                <TextField
                  size="small"
                  disabled={busy}
                  label={t('settings.modals.tailscale.hostname')}
                  value={draft.hostname}
                  onChange={(e) => edit({ hostname: e.target.value })}
                />
                <TextField
                  size="small"
                  disabled={busy}
                  label={t('settings.modals.tailscale.server')}
                  placeholder="https://controlplane.tailscale.com"
                  value={draft.control_url}
                  onChange={(e) => edit({ control_url: e.target.value })}
                />
                <TextField
                  size="small"
                  type="password"
                  autoComplete="new-password"
                  disabled={busy}
                  label="Auth Key"
                  placeholder="tskey-auth-…"
                  value={key}
                  onChange={(e) => setKey(e.target.value)}
                  helperText={t('settings.modals.tailscale.keyHint')}
                />
                <Divider />
                <FormControlLabel
                  disabled={busy}
                  control={
                    <Switch
                      checked={draft.default_ranges}
                      onChange={(_, default_ranges) => edit({ default_ranges })}
                    />
                  }
                  label={
                    <Box sx={{ ml: 1.5 }}>
                      <Typography variant="body2">
                        {t('settings.modals.tailscale.defaultRanges')}
                      </Typography>
                      <Typography variant="caption" color="text.secondary">
                        100.64.0.0/10 · fd7a:115c:a1e0::/48
                      </Typography>
                    </Box>
                  }
                />
                <TextField
                  size="small"
                  label={t('settings.modals.tailscale.suffix')}
                  disabled={busy}
                  placeholder="example.ts.net"
                  value={draft.magic_dns}
                  onChange={(e) => edit({ magic_dns: e.target.value })}
                  helperText={
                    checkDns &&
                    runtime &&
                    !(isRecord(runtime.dns) && runtime.dns.enable)
                      ? t('settings.modals.tailscale.dnsDisabled')
                      : undefined
                  }
                />
                <TextField
                  size="small"
                  multiline
                  maxRows={4}
                  disabled={busy}
                  error={invalid}
                  label={t('settings.modals.tailscale.routes')}
                  placeholder="100.90.8.20/32, 192.168.50.0/24"
                  sx={{
                    '& label[data-shrink="false"] + .MuiOutlinedInput-root fieldset':
                      {
                        top: 0,
                        '& legend': { display: 'none' },
                      },
                  }}
                  value={routes}
                  onChange={(e) => {
                    setRoutes(e.target.value)
                    setConflicts([])
                  }}
                  helperText={
                    invalid
                      ? t(
                          'settings.modals.tun.messages.invalidRouteExcludeAddress',
                        )
                      : undefined
                  }
                />
                <FormControlLabel
                  disabled={busy}
                  control={
                    <Switch
                      checked={draft.accept_routes}
                      onChange={(_, accept_routes) => edit({ accept_routes })}
                    />
                  }
                  label={
                    <Typography variant="body2" sx={{ ml: 1.5 }}>
                      {t('settings.modals.tailscale.acceptRoutes')}
                    </Typography>
                  }
                />
                <Divider />
                <TextField
                  data-setting-target="settings.modals.tailscale.exitMode"
                  select
                  size="small"
                  disabled={busy}
                  label={t('settings.modals.tailscale.exitMode')}
                  value={draft.exit_node_mode}
                  onChange={(event) => {
                    const mode = event.target.value
                    if (mode === 'off' || mode === 'fallback' || mode === 'all')
                      edit({
                        exit_node_mode: mode,
                        exit_node: exitNode || 'auto:any',
                      })
                  }}
                >
                  <MenuItem value="off">
                    {t('settings.modals.tailscale.exitOff')}
                  </MenuItem>
                  <MenuItem value="fallback">
                    {t('settings.modals.tailscale.exitFallback')}
                  </MenuItem>
                  <MenuItem value="all">
                    {t('settings.modals.tailscale.exitAll')}
                  </MenuItem>
                </TextField>
                {useExit && (
                  <>
                    <Alert
                      severity={
                        draft.exit_node_mode === 'all' ? 'warning' : 'info'
                      }
                    >
                      {draft.exit_node_mode === 'all'
                        ? t('settings.modals.tailscale.allHint')
                        : t('settings.modals.tailscale.fallbackHint')}
                    </Alert>
                    <TextField
                      size="small"
                      disabled={busy}
                      error={invalidExit}
                      label={t('settings.modals.tailscale.exitNode')}
                      placeholder="100.64.0.1"
                      value={draft.exit_node}
                      onChange={(event) =>
                        edit({ exit_node: event.target.value })
                      }
                      helperText={t('settings.modals.tailscale.exitHint')}
                    />
                    <FormControlLabel
                      disabled={busy}
                      control={
                        <Switch
                          checked={draft.exit_node_allow_lan_access}
                          onChange={(_, exit_node_allow_lan_access) =>
                            edit({ exit_node_allow_lan_access })
                          }
                        />
                      }
                      label={
                        <Typography variant="body2" sx={{ ml: 1.5 }}>
                          {t('settings.modals.tailscale.allowLan')}
                        </Typography>
                      }
                    />
                  </>
                )}
              </>
            )}
          </>
        )}
        {draft.enabled && mode && mode !== 'rule' && (
          <Alert severity="warning">
            {t('settings.modals.tailscale.mode')}
          </Alert>
        )}
        {draft.enabled && !verge?.enable_tun_mode && (
          <Typography variant="caption" color="text.secondary">
            {t('settings.modals.tailscale.tunHint')}
          </Typography>
        )}
        {conflicts.length > 0 && (
          <Alert severity="warning" sx={{ overflowWrap: 'anywhere' }}>
            {t('settings.modals.tailscale.conflict')}
            {conflicts.map((route) => (
              <div key={route}>{route}</div>
            ))}
          </Alert>
        )}
      </Stack>
    </BaseDialog>
  )
}
