import { getName, getVersion } from '@tauri-apps/api/app'
import { fetch } from '@tauri-apps/plugin-http'
import i18n from 'i18next'
import { getBaseConfig } from 'tauri-plugin-mihomo-api'

import { debugLog } from '@/utils/debug'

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
  let bailed = false
  const bail = (error: unknown): never => {
    bailed = true
    throw error
  }

  for (let attempt = 0; ; attempt++) {
    try {
      return await fn(bail)
    } catch (error) {
      if (bailed || attempt >= retries) throw error

      const delay = Math.min(
        Math.round((Math.random() + 1) * 1000 * 2 ** attempt),
        4000,
      )
      await new Promise((resolve) => setTimeout(resolve, delay))
    }
  }
}
// Get current IP and geolocation information （refactored IP detection with service-specific mappings）
interface IpInfo {
  ip: string
  country_code: string
  country: string
  region: string
  city: string
  organization: string
  asn: number
  asn_organization: string
  longitude: number
  latitude: number
  timezone: string
}

// IP检测服务配置
interface ServiceConfig {
  url: string
  mapping: (data: any) => IpInfo
}

// 可用的IP检测服务列表及字段映射
const IP_CHECK_SERVICES: ServiceConfig[] = [
  {
    url: 'https://api.ip.sb/geoip',
    mapping: (data) => ({
      ip: data.ip || '',
      country_code: data.country_code || '',
      country: data.country || '',
      region: data.region || '',
      city: data.city || '',
      organization: data.organization || data.isp || '',
      asn: data.asn || 0,
      asn_organization: data.asn_organization || '',
      longitude: data.longitude || 0,
      latitude: data.latitude || 0,
      timezone: data.timezone || '',
    }),
  },
  {
    url: 'https://ipapi.co/json',
    mapping: (data) => ({
      ip: data.ip || '',
      country_code: data.country_code || '',
      country: data.country_name || '',
      region: data.region || '',
      city: data.city || '',
      organization: data.org || '',
      asn: data.asn ? parseInt(data.asn.replace('AS', '')) : 0,
      asn_organization: data.org || '',
      longitude: data.longitude || 0,
      latitude: data.latitude || 0,
      timezone: data.timezone || '',
    }),
  },
  {
    url: 'https://api.ipapi.is/',
    mapping: (data) => ({
      ip: data.ip || '',
      country_code: data.location?.country_code || '',
      country: data.location?.country || '',
      region: data.location?.state || '',
      city: data.location?.city || '',
      organization: data.asn?.org || data.company?.name || '',
      asn: data.asn?.asn || 0,
      asn_organization: data.asn?.org || '',
      longitude: data.location?.longitude || 0,
      latitude: data.location?.latitude || 0,
      timezone: data.location?.timezone || '',
    }),
  },
  {
    url: 'https://ipwho.is/',
    mapping: (data) => ({
      ip: data.ip || '',
      country_code: data.country_code || '',
      country: data.country || '',
      region: data.region || '',
      city: data.city || '',
      organization: data.connection?.org || data.connection?.isp || '',
      asn: data.connection?.asn || 0,
      asn_organization: data.connection?.isp || '',
      longitude: data.longitude || 0,
      latitude: data.latitude || 0,
      timezone: data.timezone?.id || '',
    }),
  },
  {
    url: 'https://ip.api.skk.moe/cf-geoip',
    mapping: (data) => ({
      ip: data.ip || '',
      country_code: data.country || '',
      country: data.country || '',
      region: data.region || '',
      city: data.city || '',
      organization: data.asOrg || '',
      asn: data.asn || 0,
      asn_organization: data.asOrg || '',
      longitude: data.longitude || 0,
      latitude: data.latitude || 0,
      timezone: data.timezone || '',
    }),
  },
  {
    url: 'https://get.geojs.io/v1/ip/geo.json',
    mapping: (data) => ({
      ip: data.ip || '',
      country_code: data.country_code || '',
      country: data.country || '',
      region: data.region || '',
      city: data.city || '',
      organization: data.organization_name || '',
      asn: data.asn || 0,
      asn_organization: data.organization_name || '',
      longitude: Number(data.longitude) || 0,
      latitude: Number(data.latitude) || 0,
      timezone: data.timezone || '',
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
    const runtimeConfig = (await getRuntimeConfig()) as
      | (IConfigData & { authentication?: unknown })
      | null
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

// 获取当前IP和地理位置信息
export const getIpInfo = async (): Promise<
  IpInfo & { lastFetchTs: number }
> => {
  // 配置参数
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

          let data: any
          try {
            data = await response.json()
          } catch {
            return bail(new Error(`无法解析 JSON 响应 from ${service.url}`))
          }

          if (data && data.ip) {
            debugLog(`IP检测成功，使用服务: ${service.url}`)
            return Object.assign(service.mapping(data), {
              // use last fetch success timestamp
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
