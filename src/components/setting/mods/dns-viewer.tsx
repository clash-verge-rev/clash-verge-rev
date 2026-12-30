import { RestartAltRounded } from '@mui/icons-material'
import {
  Alert,
  Box,
  Button,
  FormControl,
  List,
  ListItem,
  ListItemText,
  MenuItem,
  Select,
  styled,
  TextField,
  Typography,
} from '@mui/material'
import { useLockFn } from 'ahooks'
import * as yaml from 'js-yaml'
import { isEqual, isPlainObject } from 'lodash-es'
import type { Ref } from 'react'
import { useCallback, useEffect, useRef, useState } from 'react'
import { useTranslation } from 'react-i18next'

import {
  BaseDialog,
  type DialogRef,
  MonacoEditor,
  Switch,
} from '@/components/base'
import { useClash } from '@/hooks/use-clash'
import { useProfiles } from '@/hooks/use-profiles'
import { useVerge } from '@/hooks/use-verge'
import {
  applyDnsConfig,
  getDnsConfigContent,
  saveDnsConfig,
  validateDnsConfig,
} from '@/services/cmds'
import { mutate } from '@/services/mutate'
import { showNotice } from '@/services/notice-service'
import { useThemeMode } from '@/services/states'
import type { MonacoEditorInstance } from '@/types/monaco'
import { MONACO_FONT_FAMILY } from '@/utils/font-family'
import { isRecord, stringValue, booleanValue } from '@/utils/values'

import { useSettingDialog } from '../settings-search-context'

const Item = styled(ListItem)(() => ({
  padding: '5px 2px',
  '& textarea': {
    lineHeight: 1.5,
    fontSize: 14,
    resize: 'vertical',
  },
}))

const MONACO_OPTIONS = {
  tabSize: 2,
  mouseWheelZoom: true,
  quickSuggestions: {
    strings: true,
    comments: true,
    other: true,
  },
  padding: {
    top: 33,
  },
  fontFamily: MONACO_FONT_FAMILY,
  fontLigatures: false,
  smoothScrolling: true,
} as const

type NameserverPolicy = Record<string, string | string[]>

function parseNameserverPolicy(str: string): NameserverPolicy {
  const result: NameserverPolicy = {}
  if (!str) return result

  const ruleRegex = /\s*([^=]+?)\s*=\s*([^,]+)(?:,|$)/g
  const matchs = [...str.matchAll(ruleRegex)]

  matchs.forEach((match) => {
    const [, domainsPart, serversPart] = match

    const domains = [domainsPart.trim()]
    const servers = serversPart.split(';').map((s) => s.trim())

    domains.forEach((domain) => {
      result[domain] = servers
    })
  })

  return result
}

function formatEntries(value: unknown): string {
  if (!value || typeof value !== 'object') return ''

  return Object.entries(value)
    .map(
      ([key, entry]) =>
        `${key}=${Array.isArray(entry) ? entry.join(';') : entry}`,
    )
    .join(', ')
}

function parseHosts(str: string): NameserverPolicy {
  const result: NameserverPolicy = {}
  if (!str) return result

  str.split(',').forEach((item) => {
    const parts = item.trim().split('=')
    if (parts.length < 2) return

    const domain = parts[0].trim()
    const valueStr = parts.slice(1).join('=').trim()

    if (valueStr.includes(';')) {
      result[domain] = valueStr
        .split(';')
        .map((s) => s.trim())
        .filter(Boolean)
    } else {
      result[domain] = valueStr
    }
  })

  return result
}

function formatList(value: unknown) {
  if (value == null) return undefined
  if (!Array.isArray(value)) throw new TypeError('Expected DNS list')
  return value.join(', ')
}

function parseList(str: string): string[] {
  if (!str.trim()) return []
  return str
    .split(',')
    .map((item) => item.trim())
    .filter(Boolean)
}

const DEFAULT_DNS_CONFIG = {
  enable: true,
  listen: ':53',
  'enhanced-mode': 'fake-ip' as 'fake-ip' | 'redir-host',
  'fake-ip-range': '198.18.0.1/16',
  'fake-ip-range6': 'fdfe:dcba:9876::1/64',
  'fake-ip-filter-mode': 'blacklist' as 'blacklist' | 'whitelist',
  'prefer-h3': false,
  'respect-rules': false,
  'use-hosts': false,
  'use-system-hosts': false,
  ipv6: true,
  'fake-ip-filter': [
    '*.lan',
    '*.local',
    '*.arpa',
    'time.*.com',
    'ntp.*.com',
    '+.market.xiaomi.com',
    'localhost.ptlogin2.qq.com',
    '*.msftncsi.com',
    'www.msftconnecttest.com',
  ],
  'default-nameserver': [
    'system',
    '223.6.6.6',
    '8.8.8.8',
    '2400:3200::1',
    '2001:4860:4860::8888',
  ],
  nameserver: [
    '8.8.8.8',
    'https://doh.pub/dns-query',
    'https://dns.alidns.com/dns-query',
  ],
  fallback: [],
  'nameserver-policy': {},
  'proxy-server-nameserver': [],
  'direct-nameserver': [],
  'direct-nameserver-follow-policy': false,
  'fallback-filter': {
    geoip: true,
    'geoip-code': 'CN',
    ipcidr: ['240.0.0.0/4', '0.0.0.0/32'],
    domain: ['+.google.com', '+.facebook.com', '+.youtube.com'],
  },
}

const DEFAULT_CONFIG = { dns: DEFAULT_DNS_CONFIG, hosts: {} }

function projectDnsFormValues(
  dnsConfig: Record<string, unknown>,
  filter: Record<string, unknown>,
  hosts: unknown,
) {
  const enhancedMode =
    dnsConfig['enhanced-mode'] || DEFAULT_DNS_CONFIG['enhanced-mode']
  const validEnhancedMode =
    enhancedMode === 'fake-ip' || enhancedMode === 'redir-host'
      ? enhancedMode
      : DEFAULT_DNS_CONFIG['enhanced-mode']

  const fakeIpFilterMode =
    dnsConfig['fake-ip-filter-mode'] ||
    DEFAULT_DNS_CONFIG['fake-ip-filter-mode']
  const validFakeIpFilterMode =
    fakeIpFilterMode === 'blacklist' || fakeIpFilterMode === 'whitelist'
      ? fakeIpFilterMode
      : DEFAULT_DNS_CONFIG['fake-ip-filter-mode']

  return {
    enable: booleanValue(dnsConfig.enable) ?? DEFAULT_DNS_CONFIG.enable,
    listen: stringValue(dnsConfig.listen) ?? DEFAULT_DNS_CONFIG.listen,
    enhancedMode: validEnhancedMode,
    fakeIpRange:
      stringValue(dnsConfig['fake-ip-range']) ??
      DEFAULT_DNS_CONFIG['fake-ip-range'],
    fakeIpRange6:
      stringValue(dnsConfig['fake-ip-range6']) ??
      DEFAULT_DNS_CONFIG['fake-ip-range6'],
    fakeIpFilterMode: validFakeIpFilterMode,
    preferH3:
      booleanValue(dnsConfig['prefer-h3']) ?? DEFAULT_DNS_CONFIG['prefer-h3'],
    respectRules:
      booleanValue(dnsConfig['respect-rules']) ??
      DEFAULT_DNS_CONFIG['respect-rules'],
    useHosts:
      booleanValue(dnsConfig['use-hosts']) ?? DEFAULT_DNS_CONFIG['use-hosts'],
    useSystemHosts:
      booleanValue(dnsConfig['use-system-hosts']) ??
      DEFAULT_DNS_CONFIG['use-system-hosts'],
    ipv6: booleanValue(dnsConfig.ipv6) ?? DEFAULT_DNS_CONFIG.ipv6,
    fakeIpFilter:
      formatList(dnsConfig['fake-ip-filter']) ??
      DEFAULT_DNS_CONFIG['fake-ip-filter'].join(', '),
    nameserver:
      formatList(dnsConfig.nameserver) ??
      DEFAULT_DNS_CONFIG.nameserver.join(', '),
    fallback:
      formatList(dnsConfig.fallback) ?? DEFAULT_DNS_CONFIG.fallback.join(', '),
    defaultNameserver:
      formatList(dnsConfig['default-nameserver']) ??
      DEFAULT_DNS_CONFIG['default-nameserver'].join(', '),
    proxyServerNameserver:
      formatList(dnsConfig['proxy-server-nameserver']) ??
      DEFAULT_DNS_CONFIG['proxy-server-nameserver'].join(', '),
    directNameserver:
      formatList(dnsConfig['direct-nameserver']) ??
      DEFAULT_DNS_CONFIG['direct-nameserver'].join(', '),
    directNameserverFollowPolicy:
      booleanValue(dnsConfig['direct-nameserver-follow-policy']) ??
      DEFAULT_DNS_CONFIG['direct-nameserver-follow-policy'],
    fallbackGeoip:
      booleanValue(filter.geoip) ?? DEFAULT_DNS_CONFIG['fallback-filter'].geoip,
    fallbackGeoipCode:
      stringValue(filter['geoip-code']) ??
      DEFAULT_DNS_CONFIG['fallback-filter']['geoip-code'],
    fallbackIpcidr:
      formatList(filter.ipcidr) ??
      DEFAULT_DNS_CONFIG['fallback-filter'].ipcidr.join(', '),
    fallbackDomain:
      formatList(filter.domain) ??
      DEFAULT_DNS_CONFIG['fallback-filter'].domain.join(', '),
    nameserverPolicy: formatEntries(dnsConfig['nameserver-policy']),
    hosts: formatEntries(hosts),
  }
}

type DnsFormValues = ReturnType<typeof projectDnsFormValues>

const DEFAULT_FORM_VALUES: DnsFormValues = projectDnsFormValues(
  DEFAULT_DNS_CONFIG,
  DEFAULT_DNS_CONFIG['fallback-filter'],
  DEFAULT_CONFIG.hosts,
)

function buildDnsConfig(values: DnsFormValues) {
  return {
    enable: values.enable,
    listen: values.listen,
    'enhanced-mode': values.enhancedMode,
    'fake-ip-range': values.fakeIpRange,
    'fake-ip-range6': values.fakeIpRange6,
    'fake-ip-filter-mode': values.fakeIpFilterMode,
    'prefer-h3': values.preferH3,
    'respect-rules': values.respectRules,
    'use-hosts': values.useHosts,
    'use-system-hosts': values.useSystemHosts,
    ipv6: values.ipv6,
    'fake-ip-filter': parseList(values.fakeIpFilter),
    'default-nameserver': parseList(values.defaultNameserver),
    nameserver: parseList(values.nameserver),
    'nameserver-policy': parseNameserverPolicy(values.nameserverPolicy),
    'direct-nameserver-follow-policy': values.directNameserverFollowPolicy,
    'fallback-filter': {
      geoip: values.fallbackGeoip,
      'geoip-code': values.fallbackGeoipCode,
      ipcidr: parseList(values.fallbackIpcidr),
      domain: parseList(values.fallbackDomain),
    },

    fallback: parseList(values.fallback),
    'proxy-server-nameserver': parseList(values.proxyServerNameserver),
    'direct-nameserver': parseList(values.directNameserver),
  }
}

function changedFields(
  before: Record<string, unknown>,
  after: Record<string, unknown>,
) {
  return Object.fromEntries(
    Object.entries(after).filter(
      ([key, value]) => !isEqual(before[key], value),
    ),
  )
}

function isLegacyDnsConfig(config: Record<string, unknown>) {
  return (
    !Object.hasOwn(config, 'dns') &&
    Object.keys(config).some((key) => key !== 'hosts')
  )
}

export function DnsViewer({ ref }: { ref?: Ref<DialogRef> }) {
  const { t } = useTranslation()
  const { mutateClash } = useClash()
  const { verge } = useVerge()
  const { current: currentProfile } = useProfiles()
  const dnsEnabled = currentProfile
    ? (verge?.profile_dns_settings?.[currentProfile.uid!]?.enabled ??
      verge?.enable_dns_settings ??
      false)
    : false
  const themeMode = useThemeMode()

  const [open, setOpen] = useState(false)
  const [initializing, setInitializing] = useState(false)
  const [visualization, setVisualization] = useState(true)
  const editorRef = useRef<MonacoEditorInstance | null>(null)
  const [values, setValues] = useState<DnsFormValues>(DEFAULT_FORM_VALUES)
  const [yamlContent, setYamlContent] = useState('')
  const loadIdRef = useRef(0)
  const baselineRef = useRef<{
    config: Record<string, unknown>
    values: DnsFormValues
  }>({
    config: DEFAULT_CONFIG,
    values: DEFAULT_FORM_VALUES,
  })

  function buildVisualConfig() {
    // Compare form projections: defaults and normalized lists are not edits.
    const { config, values: initial } = baselineRef.current
    const { 'fallback-filter': initialFilter, ...initialDns } =
      buildDnsConfig(initial)
    const { 'fallback-filter': filter, ...dns } = buildDnsConfig(values)
    const changes = changedFields(initialDns, dns)
    const filterChanges = changedFields(initialFilter, filter)
    const legacy = isLegacyDnsConfig(config)
    const originalDns = legacy ? config : isRecord(config.dns) ? config.dns : {}
    if (Object.keys(filterChanges).length) {
      changes['fallback-filter'] = {
        ...(isRecord(originalDns['fallback-filter'])
          ? originalDns['fallback-filter']
          : {}),
        ...filterChanges,
      }
    }

    const next = { ...config }
    if (Object.keys(changes).length) {
      if (legacy) Object.assign(next, changes)
      else next.dns = { ...originalDns, ...changes }
    }
    if (!isEqual(parseHosts(values.hosts), parseHosts(initial.hosts))) {
      next.hosts = parseHosts(values.hosts)
    }
    return next
  }

  const updateValuesFromConfig = useCallback(
    (config: Record<string, unknown>) => {
      const dnsConfig = isLegacyDnsConfig(config)
        ? config
        : isRecord(config.dns)
          ? config.dns
          : {}
      const filter = isRecord(dnsConfig['fallback-filter'])
        ? dnsConfig['fallback-filter']
        : {}

      const next = projectDnsFormValues(dnsConfig, filter, config.hosts)
      baselineRef.current = { config, values: next }
      setValues(next)
    },
    [],
  )

  const resetToDefaults = useCallback(() => {
    updateValuesFromConfig(DEFAULT_CONFIG)
    setYamlContent(yaml.dump(DEFAULT_CONFIG, { forceQuotes: true }))
  }, [updateValuesFromConfig])

  const parseConfig = useCallback(
    (content: string) => {
      const config = yaml.load(content)
      if (!isPlainObject(config) || !isRecord(config)) {
        throw new Error(t('settings.modals.dns.errors.invalid'))
      }
      return config
    },
    [t],
  )

  const updateValuesFromYaml = useCallback(
    (content: string) => {
      try {
        updateValuesFromConfig(parseConfig(content))
        return true
      } catch {
        showNotice.error('settings.modals.dns.errors.invalidYaml')
        return false
      }
    },
    [parseConfig, updateValuesFromConfig],
  )

  useEffect(() => {
    return () => {
      editorRef.current?.dispose()
      editorRef.current = null
    }
  }, [])

  const initDnsConfig = useCallback(async () => {
    const id = ++loadIdRef.current
    setInitializing(true)
    const content = await getDnsConfigContent().catch((err) => {
      console.error('Failed to initialize DNS config', err)
      return null
    })
    if (id !== loadIdRef.current) return
    setInitializing(false)
    if (content === null) {
      resetToDefaults()
    } else {
      setYamlContent(content)
      if (!updateValuesFromYaml(content)) setVisualization(false)
    }
  }, [resetToDefaults, updateValuesFromYaml])

  useSettingDialog(ref, 'dns-viewer', open, () => ({
    open: () => {
      setOpen(true)
      void initDnsConfig()
    },
    close: () => setOpen(false),
  }))

  const onSave = useLockFn(async () => {
    try {
      const config = visualization
        ? buildVisualConfig()
        : parseConfig(yamlContent)

      await mutate(() => saveDnsConfig(config), {
        id: 'save-dns-config',
        errorNotice: false,
      })

      const validation = await validateDnsConfig()

      if (validation.status !== 'valid') {
        const errorMsg =
          validation.status === 'invalid'
            ? validation.message
            : 'Configuration validation skipped'
        let cleanErrorMsg = errorMsg

        if (errorMsg.includes('level=error')) {
          const errorLines = errorMsg
            .split('\n')
            .filter(
              (line) =>
                line.includes('level=error') ||
                line.includes('level=fatal') ||
                line.includes('failed'),
            )

          if (errorLines.length > 0) {
            cleanErrorMsg = errorLines
              .map((line) => {
                const msgMatch = line.match(/msg="([^"]+)"/)
                return msgMatch ? msgMatch[1] : line
              })
              .join(', ')
          }
        }

        showNotice.error(
          'settings.modals.dns.messages.configError',
          cleanErrorMsg,
        )
        return
      }

      if (dnsEnabled) {
        await mutate(() => applyDnsConfig(true), {
          id: 'apply-dns-config',
          errorNotice: false,
        })
        mutateClash().catch(console.error)
      }

      setOpen(false)
      showNotice.success('settings.modals.dns.messages.saved')
    } catch (err) {
      showNotice.error('settings.modals.dns.messages.configError', err)
    }
  })

  const handleYamlChange = useCallback((value?: string) => {
    setYamlContent(value || '')
  }, [])

  const handleEditorMount = useCallback(
    (editorInstance: MonacoEditorInstance) => {
      editorRef.current = editorInstance
      editorInstance.updateOptions({
        minimap: {
          enabled: document.documentElement.clientWidth >= 1500,
        },
      })
    },
    [],
  )

  const handleChange =
    (field: keyof DnsFormValues) =>
    (event: {
      target: { value: string; type?: string; checked?: boolean }
    }) => {
      const value =
        event.target.type === 'checkbox'
          ? event.target.checked
          : event.target.value

      setValues((prev) => ({
        ...prev,
        [field]: value,
      }))
    }

  return (
    <BaseDialog
      open={open}
      loading={initializing}
      disableEnforceFocus={!visualization}
      title={
        <Box
          sx={{
            display: 'flex',
            justifyContent: 'space-between',
            alignItems: 'center',
          }}
        >
          {t('settings.modals.dns.dialog.title')}
          <Box sx={{ display: 'flex', alignItems: 'center', gap: 1 }}>
            <Button
              data-setting-target="dns-viewer-reset"
              variant="outlined"
              size="small"
              color="warning"
              startIcon={<RestartAltRounded />}
              onClick={resetToDefaults}
            >
              {t('shared.actions.resetToDefault')}
            </Button>
            <Button
              variant="contained"
              size="small"
              data-setting-target="dns-mode"
              onClick={() => {
                if (visualization) {
                  setYamlContent(
                    yaml.dump(buildVisualConfig(), { forceQuotes: true }),
                  )
                } else if (!updateValuesFromYaml(yamlContent)) {
                  return
                }
                setVisualization(!visualization)
              }}
            >
              {visualization
                ? t('shared.editorModes.advanced')
                : t('shared.editorModes.visualization')}
            </Button>
          </Box>
        </Box>
      }
      contentSx={{
        width: 550,
        overflow: 'auto',
        ...(visualization
          ? {}
          : { padding: '0 24px', display: 'flex', flexDirection: 'column' }),
      }}
      okBtn={t('shared.actions.save')}
      cancelBtn={t('shared.actions.cancel')}
      onClose={() => setOpen(false)}
      onCancel={() => setOpen(false)}
      onOk={onSave}
    >
      <span
        data-settings-dialog="dns-viewer"
        data-search-ready={!initializing}
      />
      {initializing && (
        <Typography role="status" data-settings-loading tabIndex={-1}>
          {t('shared.statuses.loading')}
        </Typography>
      )}
      <Alert severity="info" sx={{ mb: 2 }}>
        {t('settings.modals.dns.dialog.profileScope')}
      </Alert>
      <Typography
        variant="body2"
        color="warning.main"
        sx={{ mb: 2, mt: 0, fontStyle: 'italic' }}
      >
        {t('settings.modals.dns.dialog.warning')}
      </Typography>

      {visualization ? (
        <List>
          <Typography
            variant="subtitle1"
            sx={{ mt: 1, mb: 1, fontWeight: 'bold' }}
          >
            {t('settings.modals.dns.sections.general')}
          </Typography>

          <Item data-setting-target="settings.modals.dns.fields.enable">
            <ListItemText primary={t('settings.modals.dns.fields.enable')} />
            <Switch
              edge="end"
              checked={values.enable}
              onChange={handleChange('enable')}
            />
          </Item>

          <Item data-setting-target="settings.modals.dns.fields.listen">
            <ListItemText primary={t('settings.modals.dns.fields.listen')} />
            <TextField
              size="small"
              autoComplete="off"
              spellCheck="false"
              value={values.listen}
              onChange={handleChange('listen')}
              placeholder=":53"
              sx={{ width: 150 }}
            />
          </Item>

          <Item data-setting-target="settings.modals.dns.fields.enhancedMode">
            <ListItemText
              primary={t('settings.modals.dns.fields.enhancedMode')}
            />
            <FormControl size="small" sx={{ width: 150 }}>
              <Select
                value={values.enhancedMode}
                onChange={handleChange('enhancedMode')}
              >
                <MenuItem value="fake-ip">fake-ip</MenuItem>
                <MenuItem value="redir-host">redir-host</MenuItem>
              </Select>
            </FormControl>
          </Item>

          <Item data-setting-target="settings.modals.dns.fields.fakeIpRange">
            <ListItemText
              primary={t('settings.modals.dns.fields.fakeIpRange')}
            />
            <TextField
              size="small"
              autoComplete="off"
              spellCheck="false"
              value={values.fakeIpRange}
              onChange={handleChange('fakeIpRange')}
              placeholder="198.18.0.1/16"
              sx={{ width: 150 }}
            />
          </Item>

          <Item data-setting-target="settings.modals.dns.fields.fakeIpRange6">
            <ListItemText
              primary={t('settings.modals.dns.fields.fakeIpRange6')}
            />
            <TextField
              size="small"
              autoComplete="off"
              spellCheck="false"
              value={values.fakeIpRange6}
              onChange={handleChange('fakeIpRange6')}
              placeholder="fdfe:dcba:9876::1/64"
              sx={{ width: 200 }}
            />
          </Item>

          <Item data-setting-target="settings.modals.dns.fields.fakeIpFilterMode">
            <ListItemText
              primary={t('settings.modals.dns.fields.fakeIpFilterMode')}
            />
            <FormControl size="small" sx={{ width: 150 }}>
              <Select
                value={values.fakeIpFilterMode}
                onChange={handleChange('fakeIpFilterMode')}
              >
                <MenuItem value="blacklist">blacklist</MenuItem>
                <MenuItem value="whitelist">whitelist</MenuItem>
              </Select>
            </FormControl>
          </Item>

          <Item data-setting-target="settings.modals.dns.fields.ipv6.label">
            <ListItemText
              primary={t('settings.modals.dns.fields.ipv6.label')}
              secondary={t('settings.modals.dns.fields.ipv6.description')}
            />
            <Switch
              edge="end"
              checked={values.ipv6}
              onChange={handleChange('ipv6')}
            />
          </Item>

          <Item data-setting-target="settings.modals.dns.fields.preferH3.label">
            <ListItemText
              primary={t('settings.modals.dns.fields.preferH3.label')}
              secondary={t('settings.modals.dns.fields.preferH3.description')}
            />
            <Switch
              edge="end"
              checked={values.preferH3}
              onChange={handleChange('preferH3')}
            />
          </Item>

          <Item data-setting-target="settings.modals.dns.fields.respectRules.label">
            <ListItemText
              primary={t('settings.modals.dns.fields.respectRules.label')}
              secondary={t(
                'settings.modals.dns.fields.respectRules.description',
              )}
            />
            <Switch
              edge="end"
              checked={values.respectRules}
              onChange={handleChange('respectRules')}
            />
          </Item>

          <Item data-setting-target="settings.modals.dns.fields.useHosts.label">
            <ListItemText
              primary={t('settings.modals.dns.fields.useHosts.label')}
              secondary={t('settings.modals.dns.fields.useHosts.description')}
            />
            <Switch
              edge="end"
              checked={values.useHosts}
              onChange={handleChange('useHosts')}
            />
          </Item>

          <Item data-setting-target="settings.modals.dns.fields.useSystemHosts.label">
            <ListItemText
              primary={t('settings.modals.dns.fields.useSystemHosts.label')}
              secondary={t(
                'settings.modals.dns.fields.useSystemHosts.description',
              )}
            />
            <Switch
              edge="end"
              checked={values.useSystemHosts}
              onChange={handleChange('useSystemHosts')}
            />
          </Item>

          <Item data-setting-target="settings.modals.dns.fields.directPolicy.label">
            <ListItemText
              primary={t('settings.modals.dns.fields.directPolicy.label')}
              secondary={t(
                'settings.modals.dns.fields.directPolicy.description',
              )}
            />
            <Switch
              edge="end"
              checked={values.directNameserverFollowPolicy}
              onChange={handleChange('directNameserverFollowPolicy')}
            />
          </Item>

          <Item
            data-setting-target="settings.modals.dns.fields.defaultNameserver.label"
            sx={{ flexDirection: 'column', alignItems: 'flex-start' }}
          >
            <ListItemText
              primary={t('settings.modals.dns.fields.defaultNameserver.label')}
              secondary={t(
                'settings.modals.dns.fields.defaultNameserver.description',
              )}
            />
            <TextField
              fullWidth
              multiline
              minRows={2}
              maxRows={3}
              size="small"
              spellCheck="false"
              value={values.defaultNameserver}
              onChange={handleChange('defaultNameserver')}
              placeholder="system,223.6.6.6, 8.8.8.8, 2400:3200::1, 2001:4860:4860::8888"
            />
          </Item>

          <Item
            data-setting-target="settings.modals.dns.fields.nameserver.label"
            sx={{ flexDirection: 'column', alignItems: 'flex-start' }}
          >
            <ListItemText
              primary={t('settings.modals.dns.fields.nameserver.label')}
              secondary={t('settings.modals.dns.fields.nameserver.description')}
            />
            <TextField
              fullWidth
              multiline
              minRows={2}
              maxRows={4}
              size="small"
              spellCheck="false"
              value={values.nameserver}
              onChange={handleChange('nameserver')}
              placeholder="8.8.8.8, https://doh.pub/dns-query, https://dns.alidns.com/dns-query"
            />
          </Item>

          <Item
            data-setting-target="settings.modals.dns.fields.fallback.label"
            sx={{ flexDirection: 'column', alignItems: 'flex-start' }}
          >
            <ListItemText
              primary={t('settings.modals.dns.fields.fallback.label')}
              secondary={t('settings.modals.dns.fields.fallback.description')}
            />
            <TextField
              fullWidth
              multiline
              minRows={2}
              maxRows={4}
              size="small"
              spellCheck="false"
              value={values.fallback}
              onChange={handleChange('fallback')}
              placeholder="https://dns.alidns.com/dns-query, https://dns.google/dns-query, https://cloudflare-dns.com/dns-query"
            />
          </Item>

          <Item
            data-setting-target="settings.modals.dns.fields.proxy.label"
            sx={{ flexDirection: 'column', alignItems: 'flex-start' }}
          >
            <ListItemText
              primary={t('settings.modals.dns.fields.proxy.label')}
              secondary={t('settings.modals.dns.fields.proxy.description')}
            />
            <TextField
              fullWidth
              multiline
              minRows={2}
              maxRows={3}
              size="small"
              spellCheck="false"
              value={values.proxyServerNameserver}
              onChange={handleChange('proxyServerNameserver')}
              placeholder="https://doh.pub/dns-query, https://dns.alidns.com/dns-query"
            />
          </Item>

          <Item
            data-setting-target="settings.modals.dns.fields.directNameserver.label"
            sx={{ flexDirection: 'column', alignItems: 'flex-start' }}
          >
            <ListItemText
              primary={t('settings.modals.dns.fields.directNameserver.label')}
              secondary={t(
                'settings.modals.dns.fields.directNameserver.description',
              )}
            />
            <TextField
              fullWidth
              multiline
              minRows={2}
              maxRows={3}
              size="small"
              spellCheck="false"
              value={values.directNameserver}
              onChange={handleChange('directNameserver')}
              placeholder="system, 223.6.6.6"
            />
          </Item>

          <Item
            data-setting-target="settings.modals.dns.fields.fakeIpFilter.label"
            sx={{ flexDirection: 'column', alignItems: 'flex-start' }}
          >
            <ListItemText
              primary={t('settings.modals.dns.fields.fakeIpFilter.label')}
              secondary={t(
                'settings.modals.dns.fields.fakeIpFilter.description',
              )}
            />
            <TextField
              fullWidth
              multiline
              minRows={2}
              maxRows={4}
              size="small"
              spellCheck="false"
              value={values.fakeIpFilter}
              onChange={handleChange('fakeIpFilter')}
              placeholder="*.lan, *.local, localhost.ptlogin2.qq.com"
            />
          </Item>

          <Item
            data-setting-target="settings.modals.dns.fields.nameserverPolicy.label"
            sx={{ flexDirection: 'column', alignItems: 'flex-start' }}
          >
            <ListItemText
              primary={t('settings.modals.dns.fields.nameserverPolicy.label')}
              secondary={t(
                'settings.modals.dns.fields.nameserverPolicy.description',
              )}
            />
            <TextField
              fullWidth
              multiline
              minRows={2}
              maxRows={4}
              size="small"
              spellCheck="false"
              value={values.nameserverPolicy}
              onChange={handleChange('nameserverPolicy')}
              placeholder="+.arpa=10.0.0.1, rule-set:cn=https://doh.pub/dns-query;https://dns.alidns.com/dns-query"
            />
          </Item>

          <Typography
            variant="subtitle2"
            sx={{ mt: 2, mb: 1, fontWeight: 'bold' }}
          >
            {t('settings.modals.dns.sections.fallbackFilter')}
          </Typography>

          <Item data-setting-target="settings.modals.dns.fields.geoipFiltering.label">
            <ListItemText
              primary={t('settings.modals.dns.fields.geoipFiltering.label')}
              secondary={t(
                'settings.modals.dns.fields.geoipFiltering.description',
              )}
            />
            <Switch
              edge="end"
              checked={values.fallbackGeoip}
              onChange={handleChange('fallbackGeoip')}
            />
          </Item>

          <Item data-setting-target="settings.modals.dns.fields.geoipCode">
            <ListItemText primary={t('settings.modals.dns.fields.geoipCode')} />
            <TextField
              size="small"
              autoComplete="off"
              spellCheck="false"
              value={values.fallbackGeoipCode}
              onChange={handleChange('fallbackGeoipCode')}
              placeholder="CN"
              sx={{ width: 100 }}
            />
          </Item>

          <Item
            data-setting-target="settings.modals.dns.fields.fallbackIpCidr.label"
            sx={{ flexDirection: 'column', alignItems: 'flex-start' }}
          >
            <ListItemText
              primary={t('settings.modals.dns.fields.fallbackIpCidr.label')}
              secondary={t(
                'settings.modals.dns.fields.fallbackIpCidr.description',
              )}
            />
            <TextField
              fullWidth
              multiline
              minRows={2}
              maxRows={3}
              size="small"
              spellCheck="false"
              value={values.fallbackIpcidr}
              onChange={handleChange('fallbackIpcidr')}
              placeholder="240.0.0.0/4, 127.0.0.1/8"
            />
          </Item>

          <Item
            data-setting-target="settings.modals.dns.fields.fallbackDomain.label"
            sx={{ flexDirection: 'column', alignItems: 'flex-start' }}
          >
            <ListItemText
              primary={t('settings.modals.dns.fields.fallbackDomain.label')}
              secondary={t(
                'settings.modals.dns.fields.fallbackDomain.description',
              )}
            />
            <TextField
              fullWidth
              multiline
              minRows={2}
              maxRows={3}
              size="small"
              spellCheck="false"
              value={values.fallbackDomain}
              onChange={handleChange('fallbackDomain')}
              placeholder="+.google.com, +.facebook.com, +.youtube.com"
            />
          </Item>

          <Typography
            variant="subtitle1"
            sx={{ mt: 3, mb: 0, fontWeight: 'bold' }}
          >
            {t('settings.modals.dns.sections.hosts')}
          </Typography>

          <Item
            data-setting-target="settings.modals.dns.fields.hosts.label"
            sx={{ flexDirection: 'column', alignItems: 'flex-start' }}
          >
            <ListItemText
              primary={t('settings.modals.dns.fields.hosts.label')}
              secondary={t('settings.modals.dns.fields.hosts.description')}
            />
            <TextField
              fullWidth
              multiline
              minRows={2}
              maxRows={4}
              size="small"
              spellCheck="false"
              value={values.hosts}
              onChange={handleChange('hosts')}
              placeholder="*.clash.dev=127.0.0.1, alpha.clash.dev=::1, test.com=1.1.1.1;2.2.2.2, baidu.com=google.com"
            />
          </Item>
        </List>
      ) : (
        <MonacoEditor
          height="100vh"
          language="yaml"
          value={yamlContent}
          theme={themeMode === 'light' ? 'light' : 'vs-dark'}
          className="flex-grow"
          onMount={handleEditorMount}
          options={MONACO_OPTIONS}
          onChange={handleYamlChange}
        />
      )}
    </BaseDialog>
  )
}
