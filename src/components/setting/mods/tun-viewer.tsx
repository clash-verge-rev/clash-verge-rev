import {
  Box,
  Button,
  ButtonGroup,
  List,
  ListItem,
  ListItemText,
  TextField,
  Typography,
} from '@mui/material'
import { useLockFn } from 'ahooks'
import type { Ref } from 'react'
import { useMemo, useRef, useState } from 'react'
import { useTranslation } from 'react-i18next'

import {
  BaseDialog,
  BaseSplitChipEditor,
  TooltipIcon,
  DialogRef,
  Switch,
} from '@/components/base'
import { useClash } from '@/hooks/use-clash'
import { enhanceProfiles } from '@/services/cmds'
import { mutate } from '@/services/mutate'
import { showNotice } from '@/services/notice-service'
import getSystem from '@/utils/get-system'
import { areValidIpCidrs } from '@/utils/network'
import { jsonValueText, stringValue } from '@/utils/values'

import { useSettingDialog } from '../settings-search-context'

import {
  defaultTunValues,
  projectTunForm,
  splitRouteExcludeAddress,
  tunPatchFromValues,
  tunText,
  type TunFormValues,
  type TunSourceValues,
} from './tun-form'

const OS = getSystem()

const stackModes = {
  system: 'System',
  gvisor: 'gVisor',
  mixed: 'Mixed',
  mips: 'Mips',
}
const dnsModes = {
  '': 'Auto',
  disabled: 'Disabled',
  native: 'Native',
  hijack: 'Hijack',
}

function ModeSwitch({
  options,
  value,
  onChange,
}: {
  options: Record<string, string>
  value: string
  onChange: (value: string) => void
}) {
  return (
    <ButtonGroup size="small" sx={{ my: '4px' }}>
      {Object.entries(options).map(([mode, label]) => (
        <Button
          key={mode}
          variant={value === mode ? 'contained' : 'outlined'}
          onClick={() => onChange(mode)}
          sx={{ textTransform: 'capitalize' }}
        >
          {label}
        </Button>
      ))}
    </ButtonGroup>
  )
}

export function TunViewer({ ref }: { ref?: Ref<DialogRef> }) {
  const { t } = useTranslation()

  const { clash, mutateClash, patchClash } = useClash()

  const sourceListsRef = useRef<TunSourceValues>({})
  const [open, setOpen] = useState(false)
  const [values, setValues] = useState<TunFormValues>(defaultTunValues)

  const routeExcludeAddressItems = useMemo(
    () => splitRouteExcludeAddress(values.routeExcludeAddress),
    [values.routeExcludeAddress],
  )
  const routeExcludeAddressError =
    Boolean(values.autoRoute) &&
    routeExcludeAddressItems.length > 0 &&
    !areValidIpCidrs(routeExcludeAddressItems)
  const routeExcludeAddressHelperText = routeExcludeAddressError
    ? t('settings.modals.tun.messages.invalidRouteExcludeAddress')
    : t('settings.modals.tun.messages.routeExcludeAddressHint')

  useSettingDialog(ref, 'tun-viewer', open, () => ({
    open: () => {
      setOpen(true)
      const { values, sourceValues } = projectTunForm(clash?.tun)
      sourceListsRef.current = sourceValues
      setValues(values)
    },
    close: () => setOpen(false),
  }))

  const applyTun = async (tun: IConfigData['tun']) => {
    await patchClash({ tun })
    await mutateClash((old) => ({ ...old!, tun }), false)
  }

  const onSave = useLockFn(async () => {
    try {
      if (routeExcludeAddressError) {
        showNotice.error(
          'settings.modals.tun.messages.invalidRouteExcludeAddress',
        )
        return
      }

      await applyTun({
        ...tunPatchFromValues(values, routeExcludeAddressItems),
        ...sourceListsRef.current,
      })
      setOpen(false)
      showNotice.success('settings.modals.tun.messages.applied')
      void mutate(() => enhanceProfiles(), {
        id: 'enhance-profiles',
        errorNotice: false,
      }).catch((err: unknown) => {
        showNotice.error(err)
      })
    } catch (err) {
      showNotice.error(err)
    }
  })

  return (
    <BaseDialog
      open={open}
      title={
        <Box sx={{ display: 'flex', justifyContent: 'space-between', gap: 1 }}>
          <Typography variant="h6">{t('settings.modals.tun.title')}</Typography>
          <Button
            data-setting-target="tun-viewer-reset"
            variant="outlined"
            size="small"
            onClick={async () => {
              const values = defaultTunValues()
              const tun = tunPatchFromValues(values)
              sourceListsRef.current = {}
              setValues(values)
              await applyTun(tun)
            }}
          >
            {t('shared.actions.resetToDefault')}
          </Button>
        </Box>
      }
      contentSx={{ width: 450 }}
      okBtn={t('shared.actions.save')}
      cancelBtn={t('shared.actions.cancel')}
      onClose={() => setOpen(false)}
      onCancel={() => setOpen(false)}
      onOk={onSave}
    >
      <span data-settings-dialog="tun-viewer" />
      <List>
        <ListItem
          data-setting-target="settings.modals.tun.fields.stack"
          sx={{ padding: '5px 2px' }}
        >
          <ListItemText primary={t('settings.modals.tun.fields.stack')} />
          <ModeSwitch
            options={stackModes}
            value={stringValue(values.stack)?.toLowerCase() ?? 'mips'}
            onChange={(stack) => setValues((v) => ({ ...v, stack }))}
          />
        </ListItem>

        <ListItem
          data-setting-target="settings.modals.tun.fields.dnsMode"
          sx={{ padding: '5px 2px' }}
        >
          <ListItemText
            primary={t('settings.modals.tun.fields.dnsMode')}
            sx={{ maxWidth: 'fit-content' }}
          />
          <TooltipIcon
            title={t('settings.modals.tun.tooltips.dnsMode')}
            sx={{ opacity: 0.7 }}
          />
          <Box sx={{ marginLeft: 'auto' }}>
            <ModeSwitch
              options={dnsModes}
              value={stringValue(values.dnsMode) ?? ''}
              onChange={(dnsMode) => setValues((v) => ({ ...v, dnsMode }))}
            />
          </Box>
        </ListItem>

        <ListItem
          data-setting-target="settings.modals.tun.fields.device"
          sx={{ padding: '5px 2px' }}
        >
          <ListItemText primary={t('settings.modals.tun.fields.device')} />
          <TextField
            autoComplete="new-password"
            size="small"
            autoCorrect="off"
            autoCapitalize="off"
            spellCheck="false"
            sx={{ width: 250 }}
            value={tunText(values.device)}
            placeholder="Mihomo"
            onChange={(e) =>
              setValues((v) => ({ ...v, device: e.target.value }))
            }
          />
        </ListItem>

        <ListItem
          data-setting-target="settings.modals.tun.fields.autoRoute"
          sx={{ padding: '5px 2px' }}
        >
          <ListItemText primary={t('settings.modals.tun.fields.autoRoute')} />
          <Switch
            edge="end"
            checked={Boolean(values.autoRoute)}
            onChange={(_, c) =>
              setValues((v) => ({
                ...v,
                autoRoute: c,
                autoRedirect: c ? v.autoRedirect : false,
              }))
            }
          />
        </ListItem>

        {OS === 'linux' && (
          <ListItem
            data-setting-target="settings.modals.tun.fields.autoRedirect"
            sx={{ padding: '5px 2px' }}
          >
            <ListItemText
              primary={t('settings.modals.tun.fields.autoRedirect')}
              sx={{ maxWidth: 'fit-content' }}
            />
            <TooltipIcon
              title={t('settings.modals.tun.tooltips.autoRedirect')}
              sx={{ opacity: values.autoRoute ? 0.7 : 0.3 }}
            />
            <Switch
              edge="end"
              checked={Boolean(values.autoRedirect)}
              onChange={(_, c) =>
                setValues((v) => ({
                  ...v,
                  autoRedirect: v.autoRoute ? c : v.autoRedirect,
                }))
              }
              disabled={!values.autoRoute}
              sx={{ marginLeft: 'auto' }}
            />
          </ListItem>
        )}

        <ListItem
          data-setting-target="settings.modals.tun.fields.strictRoute"
          sx={{ padding: '5px 2px' }}
        >
          <ListItemText primary={t('settings.modals.tun.fields.strictRoute')} />
          <Switch
            edge="end"
            checked={Boolean(values.strictRoute)}
            onChange={(_, c) => setValues((v) => ({ ...v, strictRoute: c }))}
          />
        </ListItem>

        <ListItem
          data-setting-target="settings.modals.tun.fields.autoDetectInterface"
          sx={{ padding: '5px 2px' }}
        >
          <ListItemText
            primary={t('settings.modals.tun.fields.autoDetectInterface')}
          />
          <Switch
            edge="end"
            checked={Boolean(values.autoDetectInterface)}
            onChange={(_, c) =>
              setValues((v) => ({ ...v, autoDetectInterface: c }))
            }
          />
        </ListItem>

        <ListItem
          data-setting-target="settings.modals.tun.fields.dnsHijack"
          sx={{ padding: '5px 2px' }}
        >
          <ListItemText primary={t('settings.modals.tun.fields.dnsHijack')} />
          <TextField
            autoComplete="new-password"
            size="small"
            autoCorrect="off"
            autoCapitalize="off"
            spellCheck="false"
            sx={{ width: 250 }}
            value={jsonValueText(values.dnsHijack)}
            placeholder={t('settings.modals.tun.tooltips.dnsHijack')}
            onChange={(e) => {
              const dnsHijack = e.target.value.split(',')
              delete sourceListsRef.current['dns-hijack']
              setValues((v) => ({ ...v, dnsHijack }))
            }}
          />
        </ListItem>

        <ListItem
          data-setting-target="settings.modals.tun.fields.mtu"
          sx={{ padding: '5px 2px' }}
        >
          <ListItemText primary={t('settings.modals.tun.fields.mtu')} />
          <TextField
            autoComplete="new-password"
            size="small"
            type="number"
            autoCorrect="off"
            autoCapitalize="off"
            spellCheck="false"
            sx={{ width: 250 }}
            value={tunText(values.mtu)}
            placeholder="1500"
            onChange={(e) => {
              const next = Number.parseInt(e.target.value, 10)
              setValues((v) => ({
                ...v,
                mtu: Number.isNaN(next) ? undefined : next,
              }))
            }}
          />
        </ListItem>

        <BaseSplitChipEditor
          value={values.routeExcludeAddress}
          placeholder="192.168.0.0/16"
          ariaLabel={t('settings.modals.tun.fields.routeExcludeAddress')}
          disabled={!values.autoRoute}
          error={routeExcludeAddressError}
          helperText={routeExcludeAddressHelperText}
          onChange={(nextValue) => {
            delete sourceListsRef.current['route-exclude-address']
            setValues((v) => ({ ...v, routeExcludeAddress: nextValue }))
          }}
          renderHeader={(modeToggle) => (
            <ListItem
              data-setting-target="settings.modals.tun.fields.routeExcludeAddress"
              sx={{ padding: '5px 2px' }}
            >
              <ListItemText
                primary={t('settings.modals.tun.fields.routeExcludeAddress')}
              />
              {modeToggle ? (
                <Box sx={{ marginLeft: 'auto' }}>{modeToggle}</Box>
              ) : null}
            </ListItem>
          )}
        />
      </List>
    </BaseDialog>
  )
}
