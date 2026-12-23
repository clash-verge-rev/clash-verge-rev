import { Delete, ExpandLess, ExpandMore } from '@mui/icons-material'
import {
  Button,
  Divider,
  List,
  ListItem,
  ListItemText,
  ListItemButton,
  IconButton,
  TextField,
  Select,
  MenuItem,
} from '@mui/material'
import { forwardRef, useMemo, useRef, useState } from 'react'
import { useTranslation } from 'react-i18next'

import { BaseDialog } from '@/components/base'
import { useClash } from '@/hooks/use-clash'
import { useProxiesData } from '@/providers/app-data-context'
import type { JsonValue } from '@/services/bindings'
import { probeListener, type ListenerTransport } from '@/services/cmds'
import { showNotice } from '@/services/notice-service'
import {
  isChainNodeName,
  isInteractableMember,
  rebindMemberOccurrence,
  resolveMember,
  toMemberOccurrenceBinding,
  type ProxyMemberOccurrenceBinding,
  type ResolvedProxyMember,
} from '@/types/proxy-view'
import {
  formatHostPort,
  isValidPort,
  normalizeHost,
  normalizeListenHost,
} from '@/utils/network'
import { isJsonMapping, isOpaqueSource, jsonValueText } from '@/utils/values'

import { useSettingDialog } from '../settings-search-context'

interface TunnelsViewerRef {
  open: () => void
  close: () => void
}

type TunnelEntry = {
  network: string[]
  address: string
  target: string
  proxy?: string
}

interface TunnelProxyOption {
  memberIndex: number
  member: ResolvedProxyMember
}

type TunnelNetwork = ListenerTransport | 'tcp+udp'

interface TunnelFormValues {
  localAddr: string
  localPort: string
  targetAddr: string
  targetPort: string
  network: TunnelNetwork
  group: string
  proxy: ProxyMemberOccurrenceBinding | null
}

const proxyOptionToken = ({ memberIndex, member }: TunnelProxyOption) =>
  `${memberIndex}:${
    member.kind === 'node' ? member.node.recordId : member.ref.name
  }`

const buildInitialValues = (): TunnelFormValues => ({
  localAddr: '',
  localPort: '',
  targetAddr: '',
  targetPort: '',
  network: 'tcp+udp',
  group: '',
  proxy: null,
})

const joinEntries = (entries: JsonValue[], separator: string) =>
  entries
    .map((entry) => (entry === null ? '' : jsonValueText(entry)))
    .join(separator)

const projectTunnelEntries = (draftTunnels: JsonValue[]) => {
  const counts: Record<string, number> = {}
  return draftTunnels.flatMap((tunnel, index) => {
    if (!isJsonMapping(tunnel) || !Array.isArray(tunnel.network)) return []
    try {
      const primary = `${jsonValueText(tunnel.address)} → ${jsonValueText(
        tunnel.target,
      )}`
      const base = `${primary}_${joinEntries(tunnel.network, '+')}`
      const occurrence = (counts[base] = (counts[base] ?? 0) + 1)
      return [
        {
          index,
          key: `${base}_${occurrence}`,
          primary,
          network: joinEntries(tunnel.network, ', '),
          proxy: tunnel.proxy == null ? undefined : jsonValueText(tunnel.proxy),
        },
      ]
    } catch {
      return []
    }
  })
}

export const TunnelsViewer = forwardRef<TunnelsViewerRef>((_, ref) => {
  const { t } = useTranslation()
  const { clash, mutateClash, patchClash } = useClash()

  const [open, setOpen] = useState(false)
  const [expanded, setExpanded] = useState(false)
  const [values, setValues] = useState<TunnelFormValues>(buildInitialValues)
  const [draftTunnels, setDraftTunnels] = useState<JsonValue[]>([])
  const sourceTunnelsRef = useRef<JsonValue | null>(null)

  useSettingDialog(ref, 'tunnels-viewer', open, () => ({
    open: () => {
      setValues(buildInitialValues())
      const raw = clash?.tunnels
      const tunnels = Array.isArray(raw) ? raw : []
      sourceTunnelsRef.current = isOpaqueSource(raw) ? raw : null
      setDraftTunnels(tunnels)
      setOpen(true)
      setExpanded(tunnels.length === 0)
    },
    close: () => {
      setOpen(false)
    },
  }))

  const tunnelEntries = useMemo(
    () => projectTunnelEntries(draftTunnels),
    [draftTunnels],
  )

  const { proxyView } = useProxiesData(open)

  const proxyGroups = useMemo(
    () =>
      proxyView?.groups.map((group) => ({
        ...group,
        members: group.members.filter(({ name }) => !isChainNodeName(name)),
      })) ?? [],
    [proxyView],
  )

  const groupNames = useMemo<string[]>(
    () => proxyGroups.map((group) => group.name),
    [proxyGroups],
  )

  const proxyOptions = useMemo<TunnelProxyOption[]>(() => {
    if (!proxyView) return []
    const group = proxyGroups.find((item) => item.name === values.group)
    return (
      group?.members.map((member, memberIndex) => ({
        memberIndex,
        member: resolveMember(proxyView, member),
      })) ?? []
    )
  }, [proxyGroups, proxyView, values.group])
  const proxyMembers = useMemo(
    () => proxyOptions.map(({ member }) => member),
    [proxyOptions],
  )
  const selectedProxyOption = useMemo(
    () =>
      values.proxy
        ? rebindMemberOccurrence(proxyMembers, values.proxy)
        : undefined,
    [proxyMembers, values.proxy],
  )
  const selectedProxyToken = selectedProxyOption
    ? proxyOptionToken(selectedProxyOption)
    : ''
  const effectiveGroup = proxyGroups.some(({ name }) => name === values.group)
    ? values.group
    : ''
  const effectiveProxy = selectedProxyOption ? values.proxy : null
  const latestProxyStateRef = useRef({
    binding: effectiveProxy,
    options: proxyOptions,
  })
  latestProxyStateRef.current = {
    binding: effectiveProxy,
    options: proxyOptions,
  }

  const handleSave = async () => {
    try {
      await patchClash({ tunnels: sourceTunnelsRef.current ?? draftTunnels })
      await mutateClash()
      showNotice.success('shared.feedback.notifications.common.saveSuccess')
      setOpen(false)
    } catch (err) {
      showNotice.error(err)
    }
  }

  const handleAdd = async () => {
    const { localAddr, localPort, targetAddr, targetPort, network } = values

    if (!localAddr || !localPort || !targetAddr || !targetPort) {
      showNotice.error(
        'settings.sections.clash.form.fields.tunnels.messages.incomplete',
      )
      return
    }

    const localHost = normalizeListenHost(localAddr)
    if (!localHost) {
      showNotice.error(
        'settings.sections.clash.form.fields.tunnels.messages.invalidLocalAddr',
      )
      return
    }

    if (!isValidPort(localPort)) {
      showNotice.error(
        'settings.sections.clash.form.fields.tunnels.messages.invalidLocalPort',
      )
      return
    }
    const targetHost = normalizeHost(targetAddr)
    if (!targetHost) {
      showNotice.error(
        'settings.sections.clash.form.fields.tunnels.messages.invalidTargetAddr',
      )
      return
    }

    if (!isValidPort(targetPort)) {
      showNotice.error(
        'settings.sections.clash.form.fields.tunnels.messages.invalidTargetPort',
      )
      return
    }

    const latestProxyState = latestProxyStateRef.current
    const latestMembers = latestProxyState.options.map(({ member }) => member)
    const latestSelectedProxy = latestProxyState.binding
      ? rebindMemberOccurrence(latestMembers, latestProxyState.binding)
      : undefined
    if (latestProxyState.binding && !latestSelectedProxy) {
      showNotice.error(
        'settings.sections.clash.form.fields.tunnels.messages.incomplete',
      )
      return
    }

    const transports: ListenerTransport[] =
      network === 'tcp+udp' ? ['tcp', 'udp'] : [network]
    const entry: TunnelEntry = {
      network: transports,
      address: formatHostPort(localHost, localPort),
      target: formatHostPort(targetHost, targetPort),
      ...(latestSelectedProxy
        ? { proxy: latestSelectedProxy.member.ref.name }
        : {}),
    }

    const candidateTunnels = [...draftTunnels, entry]
    try {
      const outcome = await probeListener({
        address: entry.address,
        transports,
      })
      if (outcome.status === 'conflict') {
        showNotice.error('settings.modals.clashPort.messages.portInUse', {
          port: outcome.port,
        })
        return
      }
      if (outcome.status !== 'available') {
        showNotice.error(outcome.message)
        return
      }
    } catch (error) {
      showNotice.error(error)
      return
    }

    sourceTunnelsRef.current = null
    setDraftTunnels(candidateTunnels)

    setValues((v) => ({
      ...v,
      localAddr: '',
      localPort: '',
      targetAddr: '',
      targetPort: '',
      network: 'tcp+udp',
    }))
  }

  const handleDelete = (index: number) => {
    setDraftTunnels((prev) => prev.filter((_, i) => i !== index))
  }

  return (
    <BaseDialog
      open={open}
      title={t('settings.sections.clash.form.fields.tunnels.forwarding')}
      contentSx={{ width: 450 }}
      okBtn={t('shared.actions.save')}
      cancelBtn={t('shared.actions.cancel')}
      onClose={() => {
        setOpen(false)
      }}
      onCancel={() => {
        setOpen(false)
      }}
      onOk={handleSave}
    >
      <span data-settings-dialog="tunnels-viewer" />
      <List data-setting-target="settings.sections.clash.form.fields.tunnels.forwarding">
        {draftTunnels.length > 0 && (
          <>
            <ListItem
              data-setting-target="settings.sections.clash.form.fields.tunnels.existing"
              sx={{ padding: '4px 0', opacity: 0.6 }}
            >
              <ListItemText
                primary={t(
                  'settings.sections.clash.form.fields.tunnels.existing',
                )}
              />
            </ListItem>
            <List component="nav">
              {tunnelEntries.map((item) => (
                <ListItem
                  data-setting-target="settings.sections.clash.form.fields.tunnels.default"
                  key={`${item.key}`}
                  sx={{ padding: '4px 0' }}
                  secondaryAction={
                    <IconButton
                      edge="end"
                      size="small"
                      color="error"
                      onClick={() => handleDelete(item.index)}
                    >
                      <Delete fontSize="small" />
                    </IconButton>
                  }
                >
                  <ListItemText
                    primary={item.primary}
                    secondary={`${item.network} · ${
                      item.proxy ??
                      t('settings.sections.clash.form.fields.tunnels.default')
                    }`}
                  />
                </ListItem>
              ))}
            </List>
            <Divider sx={{ my: 2 }} />
          </>
        )}
        <ListItemButton
          sx={{ padding: '4px 0', opacity: 0.8 }}
          data-setting-target="tunnels-expand"
          onClick={() => setExpanded((v) => !v)}
        >
          <ListItemText
            primary={t(
              'settings.sections.clash.form.fields.tunnels.actions.addNew',
            )}
          />
          {expanded ? <ExpandLess /> : <ExpandMore />}
        </ListItemButton>
        {expanded && (
          <ListItem
            data-setting-target="settings.sections.clash.form.fields.tunnels.protocols"
            sx={{ padding: '8px 0' }}
          >
            <div style={{ width: '100%' }}>
              <ListItem sx={{ padding: '6px 2px' }}>
                <ListItemText
                  primary={t(
                    'settings.sections.clash.form.fields.tunnels.protocols',
                  )}
                />
                <Select
                  size="small"
                  sx={{ width: 200, '> div': { py: '7.5px' } }}
                  value={values.network}
                  onChange={(e) =>
                    setValues((v) => ({
                      ...v,
                      network: e.target.value,
                    }))
                  }
                >
                  <MenuItem value="tcp">TCP</MenuItem>
                  <MenuItem value="udp">UDP</MenuItem>
                  <MenuItem value="tcp+udp">TCP + UDP</MenuItem>
                </Select>
              </ListItem>

              <ListItem
                data-setting-target="settings.sections.clash.form.fields.tunnels.localAddr"
                sx={{ padding: '6px 2px' }}
              >
                <ListItemText
                  primary={t(
                    'settings.sections.clash.form.fields.tunnels.localAddr',
                  )}
                />
                <TextField
                  autoComplete="new-password"
                  size="small"
                  sx={{ width: 200 }}
                  value={values.localAddr}
                  placeholder="127.0.0.1"
                  onChange={(e) =>
                    setValues((v) => ({ ...v, localAddr: e.target.value }))
                  }
                />
              </ListItem>

              <ListItem
                data-setting-target="settings.sections.clash.form.fields.tunnels.localPort"
                sx={{ padding: '6px 2px' }}
              >
                <ListItemText
                  primary={t(
                    'settings.sections.clash.form.fields.tunnels.localPort',
                  )}
                />
                <TextField
                  autoComplete="new-password"
                  size="small"
                  type="number"
                  sx={{ width: 200 }}
                  value={values.localPort}
                  placeholder="6553"
                  onChange={(e) =>
                    setValues((v) => ({ ...v, localPort: e.target.value }))
                  }
                />
              </ListItem>

              <ListItem
                data-setting-target="settings.sections.clash.form.fields.tunnels.targetAddr"
                sx={{ padding: '6px 2px' }}
              >
                <ListItemText
                  primary={t(
                    'settings.sections.clash.form.fields.tunnels.targetAddr',
                  )}
                />
                <TextField
                  autoComplete="new-password"
                  size="small"
                  sx={{ width: 200 }}
                  value={values.targetAddr}
                  placeholder="8.8.8.8"
                  onChange={(e) =>
                    setValues((v) => ({ ...v, targetAddr: e.target.value }))
                  }
                />
              </ListItem>

              <ListItem
                data-setting-target="settings.sections.clash.form.fields.tunnels.targetPort"
                sx={{ padding: '6px 2px' }}
              >
                <ListItemText
                  primary={t(
                    'settings.sections.clash.form.fields.tunnels.targetPort',
                  )}
                />
                <TextField
                  autoComplete="new-password"
                  size="small"
                  type="number"
                  sx={{ width: 200 }}
                  value={values.targetPort}
                  placeholder="53"
                  onChange={(e) =>
                    setValues((v) => ({ ...v, targetPort: e.target.value }))
                  }
                />
              </ListItem>

              <ListItem
                data-setting-target="settings.sections.clash.form.fields.tunnels.proxyGroup"
                sx={{ padding: '6px 2px' }}
              >
                <ListItemText
                  primary={
                    <>
                      {t(
                        'settings.sections.clash.form.fields.tunnels.proxyGroup',
                      )}
                      <span style={{ fontSize: '0.9rem', color: 'gray' }}>
                        {' '}
                        (
                        {t(
                          'settings.sections.clash.form.fields.tunnels.optional',
                        )}
                        )
                      </span>
                    </>
                  }
                />
                <Select
                  size="small"
                  sx={{ width: 200, '> div': { py: '7.5px' } }}
                  value={effectiveGroup}
                  displayEmpty
                  onChange={(e) => {
                    const nextGroup = e.target.value
                    const group = proxyGroups.find((g) => g.name === nextGroup)
                    const options =
                      proxyView && group
                        ? group.members.map((member, memberIndex) => ({
                            memberIndex,
                            member: resolveMember(proxyView, member),
                          }))
                        : []
                    const firstProxy = options.find(({ member }) =>
                      isInteractableMember(member),
                    )
                    const members = options.map(({ member }) => member)

                    setValues((v) => ({
                      ...v,
                      group: nextGroup,
                      proxy: firstProxy
                        ? (toMemberOccurrenceBinding(
                            members,
                            firstProxy.memberIndex,
                          ) ?? null)
                        : null,
                    }))
                  }}
                >
                  <MenuItem value="">
                    {t('settings.sections.clash.form.fields.tunnels.default')}
                  </MenuItem>
                  {groupNames.map((name) => (
                    <MenuItem key={name} value={name}>
                      {name}
                    </MenuItem>
                  ))}
                </Select>
              </ListItem>

              <ListItem
                data-setting-target="settings.sections.clash.form.fields.tunnels.proxyNode"
                sx={{ padding: '6px 2px' }}
              >
                <ListItemText
                  primary={
                    <>
                      {t(
                        'settings.sections.clash.form.fields.tunnels.proxyNode',
                      )}
                      <span style={{ fontSize: '0.9rem', color: 'gray' }}>
                        {' '}
                        (
                        {t(
                          'settings.sections.clash.form.fields.tunnels.optional',
                        )}
                        )
                      </span>
                    </>
                  }
                />
                <Select
                  size="small"
                  sx={{ width: 200, '> div': { py: '7.5px' } }}
                  value={selectedProxyToken}
                  displayEmpty
                  onChange={(e) => {
                    const token = e.target.value
                    const option = proxyOptions.find(
                      (candidate) => proxyOptionToken(candidate) === token,
                    )
                    setValues((v) => ({
                      ...v,
                      proxy: option
                        ? (toMemberOccurrenceBinding(
                            proxyMembers,
                            option.memberIndex,
                          ) ?? null)
                        : null,
                    }))
                  }}
                  disabled={!effectiveGroup}
                >
                  <MenuItem value="">
                    {t('settings.sections.clash.form.fields.tunnels.default')}
                  </MenuItem>
                  {proxyOptions.map(({ memberIndex, member }) => (
                    <MenuItem
                      key={
                        member.kind === 'node'
                          ? `${memberIndex}:${member.node.recordId}`
                          : `${memberIndex}:${member.ref.name}`
                      }
                      value={proxyOptionToken({ memberIndex, member })}
                      disabled={!isInteractableMember(member)}
                    >
                      {member.ref.name}
                    </MenuItem>
                  ))}
                </Select>
              </ListItem>

              <Button
                data-setting-target="settings.sections.clash.form.fields.tunnels.actions.add"
                variant="contained"
                size="small"
                sx={{
                  marginTop: '6px',
                  marginRight: '2px',
                  marginLeft: 'auto',
                  display: 'block',
                }}
                color="success"
                onClick={handleAdd}
              >
                {t('settings.sections.clash.form.fields.tunnels.actions.add')}
              </Button>
            </div>
          </ListItem>
        )}
      </List>
    </BaseDialog>
  )
})
