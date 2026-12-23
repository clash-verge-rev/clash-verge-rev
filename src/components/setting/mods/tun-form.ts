import type { JsonValue } from '@/services/bindings'
import getSystem from '@/utils/get-system'
import {
  isOpaqueSource,
  jsonValueText,
  jsonFields,
  numberValue,
  stringValue,
} from '@/utils/values'

const OS = getSystem()

const DEFAULT_DEVICE = OS === 'macos' ? 'utun1024' : 'Mihomo'

export const splitRouteExcludeAddress = (value: string) =>
  value
    .split(/[,\n;\r]+/)
    .map((item) => item.trim())
    .filter(Boolean)

export interface TunFormValues {
  stack: JsonValue
  device: JsonValue
  autoRoute: JsonValue
  routeExcludeAddress: string
  autoRedirect: JsonValue
  autoDetectInterface: JsonValue
  dnsHijack: JsonValue[]
  strictRoute: JsonValue
  mtu?: JsonValue
  dnsMode: JsonValue
}

export type TunSourceValues = Partial<
  Pick<IConfigData['tun'], 'route-exclude-address' | 'dns-hijack'>
>

export const tunText = (value: JsonValue | undefined): string | number =>
  stringValue(value) ?? numberValue(value) ?? ''

export const tunPatchFromValues = (
  values: TunFormValues,
  routeExcludeAddress: string[] = splitRouteExcludeAddress(
    values.routeExcludeAddress,
  ),
): IConfigData['tun'] => ({
  stack: values.stack,
  device: values.device === '' ? DEFAULT_DEVICE : values.device,
  'auto-route': values.autoRoute,
  'route-exclude-address': routeExcludeAddress,
  ...(OS === 'linux' ? { 'auto-redirect': values.autoRedirect } : {}),
  'auto-detect-interface': values.autoDetectInterface,
  'dns-hijack': values.dnsHijack[0] === '' ? [] : values.dnsHijack,
  'dns-mode': values.dnsMode,
  'strict-route': values.strictRoute,
  mtu: values.mtu ?? 1500,
})

export function projectTunForm(source: JsonValue | undefined): {
  values: TunFormValues
  sourceValues: TunSourceValues
} {
  const tun = jsonFields(source)
  const {
    'route-exclude-address': route = [],
    'dns-hijack': dns = ['any:53'],
  } = tun
  const sourceValues: TunSourceValues = {
    ...(isOpaqueSource(route) ? { 'route-exclude-address': route } : {}),
    ...(isOpaqueSource(dns) ? { 'dns-hijack': dns } : {}),
  }
  const autoRoute = tun['auto-route'] ?? true
  const rawAutoRedirect = tun['auto-redirect'] ?? false
  return {
    values: {
      stack: tun['stack'] ?? 'mips',
      device: tun['device'] ?? DEFAULT_DEVICE,
      autoRoute,
      routeExcludeAddress: Array.isArray(route) ? jsonValueText(route) : '',
      autoRedirect:
        OS === 'linux' ? (autoRoute ? rawAutoRedirect : false) : false,
      autoDetectInterface: tun['auto-detect-interface'] ?? true,
      dnsHijack: Array.isArray(dns) ? dns : ['any:53'],
      strictRoute: tun['strict-route'] ?? false,
      mtu: tun['mtu'] ?? 1500,
      dnsMode: tun['dns-mode'] ?? '',
    },
    sourceValues,
  }
}

export const defaultTunValues = (): TunFormValues =>
  projectTunForm(undefined).values
