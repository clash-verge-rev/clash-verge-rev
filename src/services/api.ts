import { getName, getVersion } from '@tauri-apps/api/app'
import { fetch } from '@tauri-apps/plugin-http'
import i18n from 'i18next'
import { getBaseConfig } from 'tauri-plugin-mihomo-api'

import { debugLog } from '@/utils/debug'
import { isRecord } from '@/utils/values'

import { getRuntimeConfig } from './cmds'

let userAgentPromise: Promise<string> | null = null
const getUserAgentPromise = () =>
  (userAgentPromise ??= Promise.all([getName(), getVersion()])
    .then(([name, version]) => `${name}/${version}`)
    .catch((error) => {
      console.debug('Failed to build User-Agent, fallback to default', error)
      return 'clash-verge-rev'
    }))

const extractErrorMessage = (error: unknown): string | null =>
  error instanceof Error ? `${error.name}: ${error.message}`.trim() : null

const retryWithBackoff = async <T>(
  fn: (bail: (error: unknown) => never) => Promise<T>,
  retries: number,
): Promise<T> => {
  class Bail {
    constructor(readonly reason: unknown) {}
  }
  const bail = (error: unknown): never => {
    throw new Bail(error)
  }

  for (let attempt = 0; ; attempt++) {
    try {
      return await fn(bail)
    } catch (error) {
      if (error instanceof Bail) throw error.reason
      if (attempt >= retries) throw error

      const delay = Math.min(
        Math.round((Math.random() + 1) * 1000 * 2 ** attempt),
        4000,
      )
      await new Promise((resolve) => setTimeout(resolve, delay))
    }
  }
}

function fields(value: unknown): Record<string, unknown> {
  return isRecord(value) ? value : {}
}

function parsePrefixedAsn(value: unknown) {
  if (!value) return 0
  if (typeof value !== 'string')
    throw new TypeError('data.asn.replace is not a function')
  return parseInt(value.replace('AS', ''))
}

type IpInfo = Record<
  | 'ip'
  | 'country_code'
  | 'country'
  | 'region'
  | 'city'
  | 'organization'
  | 'asn'
  | 'asn_organization'
  | 'longitude'
  | 'latitude'
  | 'timezone',
  unknown
>

interface ServiceConfig {
  url: string
  mapping: (data: Record<string, unknown>) => IpInfo
}

function projectIpInfo(data: Record<string, unknown>): IpInfo {
  return {
    ip: data.ip || '',
    country_code: data.country_code || '',
    country: data.country || '',
    region: data.region || '',
    city: data.city || '',
    organization: data.organization || '',
    asn: data.asn || 0,
    asn_organization: data.asn_organization || '',
    longitude: data.longitude || 0,
    latitude: data.latitude || 0,
    timezone: data.timezone || '',
  }
}

const IP_CHECK_SERVICES: ServiceConfig[] = [
  {
    url: 'https://api.ip.sb/geoip',
    mapping: (data) => ({
      ...projectIpInfo(data),
      organization: data.organization || data.isp || '',
    }),
  },
  {
    url: 'https://ipapi.co/json',
    mapping: (data) => ({
      ...projectIpInfo(data),
      country: data.country_name || '',
      organization: data.org || '',
      asn: parsePrefixedAsn(data.asn),
      asn_organization: data.org || '',
    }),
  },
  {
    url: 'https://api.ipapi.is/',
    mapping: (data) => {
      const asn = fields(data.asn)
      const location = fields(data.location)
      return {
        ...projectIpInfo(location),
        ip: data.ip || '',
        organization: asn.org || fields(data.company).name || '',
        region: location.state || '',
        asn: asn.asn || 0,
        asn_organization: asn.org || '',
      }
    },
  },
  {
    url: 'https://ipwho.is/',
    mapping: (data) => {
      const connection = fields(data.connection)
      return {
        ...projectIpInfo(data),
        organization: connection.org || connection.isp || '',
        asn: connection.asn || 0,
        asn_organization: connection.isp || '',
        timezone: fields(data.timezone).id || '',
      }
    },
  },
  {
    url: 'https://ip.api.skk.moe/cf-geoip',
    mapping: (data) => ({
      ...projectIpInfo(data),
      country_code: data.country || '',
      organization: data.asOrg || '',
      asn_organization: data.asOrg || '',
    }),
  },
  {
    url: 'https://get.geojs.io/v1/ip/geo.json',
    mapping: (data) => ({
      ...projectIpInfo(data),
      organization: data.organization_name || '',
      asn_organization: data.organization_name || '',
      longitude: Number(data.longitude) || 0,
      latitude: Number(data.latitude) || 0,
    }),
  },
]

const getProxyHost = (allowLan: boolean, bindAddress: string) => {
  const address = bindAddress.trim().replace(/^\[|\]$/g, '')
  const normalizedAddress = address.toLowerCase()
  const isIpv6 = normalizedAddress.includes(':')
  const isIpv6Wildcard =
    isIpv6 &&
    normalizedAddress
      .split(':')
      .every((part) => part === '' || /^0+$/.test(part))
  const isWildcard =
    normalizedAddress === '*' ||
    normalizedAddress === '0.0.0.0' ||
    isIpv6Wildcard

  if (!allowLan) return '127.0.0.1'

  if (!address || isWildcard || normalizedAddress === 'localhost') {
    return isIpv6Wildcard ? '[::1]' : '127.0.0.1'
  }

  return isIpv6 ? `[${address}]` : address
}

interface ProxyBasicAuth {
  username: string
  password: string
}

const parseProxyBasicAuth = (entry: string): ProxyBasicAuth | undefined => {
  const separator = entry.indexOf(':')
  if (separator < 0) return undefined
  return {
    username: entry.slice(0, separator),
    password: entry.slice(separator + 1),
  }
}

// `/configs` only exposes usernames, so the password has to come from the
// generated runtime config.
const resolveProxyBasicAuth = async (
  enabledAuthentication: string[],
): Promise<ProxyBasicAuth | undefined> => {
  const inline = enabledAuthentication
    .map(parseProxyBasicAuth)
    .find((auth) => auth !== undefined)
  if (inline) return inline

  try {
    const runtimeConfig = await getRuntimeConfig()
    const runtimeAuthentication = Array.isArray(runtimeConfig?.authentication)
      ? runtimeConfig.authentication
      : []
    const storedAuthentication = runtimeAuthentication
      .filter((entry): entry is string => typeof entry === 'string')
      .map(parseProxyBasicAuth)
      .filter((auth): auth is ProxyBasicAuth => auth !== undefined)

    return (
      storedAuthentication.find((auth) =>
        enabledAuthentication.includes(auth.username),
      ) ?? storedAuthentication[0]
    )
  } catch (error) {
    debugLog(
      'Failed to read the runtime config for local proxy authentication',
      error,
    )
    return undefined
  }
}

const resolveIpProxy = async () => {
  const { mixedPort, allowLan, bindAddress, authentication } =
    await getBaseConfig()
  const proxyUrl = `http://${getProxyHost(allowLan, bindAddress)}:${mixedPort}`
  const enabledAuthentication = authentication ?? []

  if (enabledAuthentication.length === 0) {
    return { all: proxyUrl }
  }

  const basicAuth = await resolveProxyBasicAuth(enabledAuthentication)
  return {
    all: basicAuth ? { url: proxyUrl, basicAuth } : proxyUrl,
  }
}

export const getIpInfo = async () => {
  const maxRetries = 2
  const serviceTimeout = 5000

  const shuffledServices = IP_CHECK_SERVICES.slice().sort(
    () => Math.random() - 0.5,
  )
  let lastError: unknown | null = null
  const userAgent = await getUserAgentPromise()
  const proxy = await resolveIpProxy()
  console.debug('User-Agent for IP detection:', userAgent)

  for (const service of shuffledServices) {
    debugLog(`尝试IP检测服务: ${service.url}`)

    try {
      return await retryWithBackoff(async (bail) => {
        console.debug('Fetching IP information:', service.url)

        const timeoutController = new AbortController()
        const timeoutId = setTimeout(() => {
          timeoutController.abort()
        }, serviceTimeout)

        try {
          const response = await fetch(service.url, {
            method: 'GET',
            proxy,
            signal: timeoutController.signal,
            connectTimeout: serviceTimeout,
            headers: {
              'User-Agent': userAgent,
            },
          })

          if (!response.ok) {
            return bail(
              new Error(
                `IP 检测服务出错，状态码: ${response.status} from ${service.url}`,
              ),
            )
          }

          let data: unknown
          try {
            data = await response.json()
          } catch {
            return bail(new Error(`无法解析 JSON 响应 from ${service.url}`))
          }

          if (isRecord(data) && data.ip) {
            debugLog(`IP检测成功，使用服务: ${service.url}`)
            return Object.assign(service.mapping(data), {
              lastFetchTs: Date.now(),
            })
          } else {
            return bail(new Error(`无效的响应格式 from ${service.url}`))
          }
        } finally {
          clearTimeout(timeoutId)
        }
      }, maxRetries)
    } catch (error) {
      debugLog(`IP检测服务失败: ${service.url}`, error)
      lastError = error
    }
  }

  if (lastError) {
    console.error('[IP Info] All detection services failed:', lastError)
    throw new Error(
      i18n.t(($) => $.home.components.ipInfo.errors.loadWithDetails, {
        message:
          extractErrorMessage(lastError) ||
          i18n.t(($) => $.shared.feedback.errors.unknown),
      }),
    )
  } else {
    throw new Error(i18n.t(($) => $.home.components.ipInfo.errors.noServices))
  }
}
