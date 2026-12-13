import { Context, createContext, use, useEffect } from 'react'
import {
  type BaseConfig,
  getRuleProviders,
  getRules,
  type RuleProvider,
} from 'tauri-plugin-mihomo-api'

import { getRuleSummary } from '@/services/cmds'
import { useQuery } from '@/services/query-client'
import type { ProxyViewV1 } from '@/types/proxy-view'

export const TQ_MIHOMO = {
  refetchOnWindowFocus: false,
  refetchOnReconnect: false,
  staleTime: 1500,
  retry: 3,
  retryDelay: 100,
} as const

export interface ProxiesContextType {
  proxyView: ProxyViewV1 | undefined
  isProxyViewPending: boolean
  isProxyViewError: boolean
}

export interface ClashConfigContextType {
  clashConfig: BaseConfig | undefined
  isClashConfigPending: boolean
}

export interface SystemContextType {
  sysproxy: any
  runningMode?: string
  isRunningModePending: boolean
  systemProxyAddress: string
}

export interface CoreDataStatusContextType {
  isCoreDataPending: boolean
}

export interface RefreshersContextType {
  refreshProxy: () => Promise<unknown>
  refreshClashConfig: () => Promise<unknown>
  refreshRules: () => Promise<unknown>
  refreshSysproxy: () => Promise<unknown>
  refreshRuleProviders: () => Promise<unknown>
  refreshAll: () => Promise<unknown>
}

export const ProxiesContext = createContext<
  (ProxiesContextType & { registerConsumer: () => () => void }) | null
>(null)
export const ClashConfigContext = createContext<ClashConfigContextType | null>(
  null,
)
export const SystemContext = createContext<SystemContextType | null>(null)
export const CoreDataStatusContext =
  createContext<CoreDataStatusContextType | null>(null)
export const RefreshersContext = createContext<RefreshersContextType | null>(
  null,
)

const useCtx = <T>(ctx: Context<T | null>, hookName: string): T => {
  const v = use(ctx)
  if (!v) throw new Error(`${hookName} must be used within AppDataProvider`)
  return v
}

export const useProxiesData = (active = true): ProxiesContextType => {
  const data = useCtx(ProxiesContext, 'useProxiesData')
  const { registerConsumer } = data

  useEffect(() => {
    if (active) return registerConsumer()
  }, [active, registerConsumer])

  return data
}

export const useRuleSummary = () =>
  useQuery({
    queryKey: ['getRuleSummary'],
    queryFn: getRuleSummary,
    ...TQ_MIHOMO,
  }).data

export const useRules = () =>
  useQuery({
    queryKey: ['getRules'],
    queryFn: getRules,
    ...TQ_MIHOMO,
    revalidateOnMount: false,
  }).data?.rules

export const useRuleProviders = () =>
  useQuery({
    queryKey: ['getRuleProviders'],
    queryFn: getRuleProviders,
    ...TQ_MIHOMO,
    revalidateOnMount: false,
  }).data?.providers as Record<string, RuleProvider> | undefined

export const useClashConfigData = (): ClashConfigContextType =>
  useCtx(ClashConfigContext, 'useClashConfigData')

export const useSystemData = (): SystemContextType =>
  useCtx(SystemContext, 'useSystemData')

export const useAppRefreshers = (): RefreshersContextType =>
  useCtx(RefreshersContext, 'useAppRefreshers')

export const useCoreDataStatus = (): CoreDataStatusContextType =>
  useCtx(CoreDataStatusContext, 'useCoreDataStatus')
