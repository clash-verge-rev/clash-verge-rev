import React, { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import { getBaseConfig } from 'tauri-plugin-mihomo-api'

import { resolveClashMode } from '@/hooks/clash-mode'
import { useClashInfo, useRuntimeSummary } from '@/hooks/use-clash'
import { useVerge } from '@/hooks/use-verge'
import { getProxyView, getSystemProxy } from '@/services/cmds'
import {
  invalidateQuery,
  revalidateQuery,
  useQuery,
} from '@/services/query-client'
import { useRunState } from '@/store/app-store-context'
import { resolveDisplayedMixedPort } from '@/utils/mixed-port'

import {
  ClashConfigContext,
  CoreDataStatusContext,
  ProxiesContext,
  RefreshersContext,
  SystemContext,
  TQ_MIHOMO,
} from './app-data-context'

const refreshRules = () =>
  Promise.all([
    revalidateQuery(['getRules']),
    invalidateQuery(['getRuleSummary']),
  ])
const refreshRuleProviders = () => revalidateQuery(['getRuleProviders'])

const TQ_DEFAULTS = {
  refetchOnWindowFocus: false,
  refetchOnReconnect: false,
  staleTime: 5000,
  retry: 2,
} as const

function useStableFn<T extends (...args: any[]) => any>(fn: T): T {
  const ref = useRef(fn)
  ref.current = fn
  return useCallback((...args: Parameters<T>) => ref.current(...args), []) as T
}

// 全局数据提供者组件
export const AppDataProvider = ({
  children,
}: {
  children: React.ReactNode
}) => {
  const { verge } = useVerge()
  const { data: runtimeConfig } = useRuntimeSummary()
  const { clashInfo } = useClashInfo()
  const [proxyViewConsumers, setProxyViewConsumers] = useState(0)
  const registerProxyViewConsumer = useCallback(() => {
    setProxyViewConsumers((count) => count + 1)
    return () => setProxyViewConsumers((count) => count - 1)
  }, [])

  const {
    data: proxyView,
    error: proxyViewError,
    isPending: isProxyViewPending,
    refetch: _refetchProxyView,
  } = useQuery({
    queryKey: ['getProxyView'],
    queryFn: getProxyView,
    refetchInterval: proxyViewConsumers > 0 ? 15000 : false,
    refetchIntervalInBackground: false,
    ...TQ_MIHOMO,
  })

  const {
    data: clashConfig,
    isPending: isClashConfigPending,
    refetch: _refetchClashConfig,
  } = useQuery({
    queryKey: ['getClashConfig'],
    queryFn: getBaseConfig,
    ...TQ_MIHOMO,
  })

  const { data: sysproxy, refetch: _refetchSysproxy } = useQuery({
    queryKey: ['getSystemProxy'],
    queryFn: getSystemProxy,
    ...TQ_DEFAULTS,
  })

  // Store-owned run state; the event bus and the store's safety net write it.
  const runState = useRunState()
  const isRunningModePending = runState == null
  const runningMode = runState?.mode

  const refreshProxy = useStableFn(_refetchProxyView)
  const refreshClashConfig = useStableFn(_refetchClashConfig)
  const refreshSysproxy = useStableFn(_refetchSysproxy)

  const retriedConfigRef = useRef(false)
  useEffect(() => {
    if (runningMode === 'NotRunning') {
      retriedConfigRef.current = false
      return
    }
    if (!runningMode || isClashConfigPending || retriedConfigRef.current) return
    if (resolveClashMode(clashConfig?.mode)) return

    // SWR may exhaust its retries before the core starts accepting requests.
    retriedConfigRef.current = true
    void refreshClashConfig()
  }, [runningMode, isClashConfigPending, clashConfig?.mode, refreshClashConfig])

  const refreshAll = useCallback(async () => {
    await Promise.all([
      refreshProxy(),
      refreshClashConfig(),
      invalidateQuery(['getRules']),
      invalidateQuery(['getRuleSummary']),
      refreshSysproxy(),
      invalidateQuery(['getRuleProviders']),
    ])
  }, [refreshProxy, refreshClashConfig, refreshSysproxy])

  const proxiesValue = useMemo(
    () => ({
      proxyView,
      isProxyViewPending,
      isProxyViewError: Boolean(proxyViewError),
      registerConsumer: registerProxyViewConsumer,
    }),
    [proxyView, isProxyViewPending, proxyViewError, registerProxyViewConsumer],
  )

  const clashConfigValue = useMemo(
    () => ({
      clashConfig,
      isClashConfigPending,
    }),
    [clashConfig, isClashConfigPending],
  )

  // Resolved from local sources rather than via useDisplayedMixedPort: that hook reads the
  // ClashConfig context, and this component is the one providing it.
  const displayedMixedPort = resolveDisplayedMixedPort({
    live: clashConfig?.mixedPort,
    runtime: runtimeConfig?.mixedPort,
    selected: verge?.verge_mixed_port,
    merge: clashInfo?.mixed_port,
  })

  const systemValue = useMemo(() => {
    const calculateSystemProxyAddress = () => {
      if (!verge) return '-'

      const isPacMode = verge.proxy_auto_config ?? false

      if (isPacMode) {
        // PAC模式：显示我们期望设置的代理地址
        const proxyHost = verge.proxy_host || '127.0.0.1'
        return `${proxyHost}:${displayedMixedPort}`
      } else {
        // HTTP代理模式：优先使用系统地址，但如果格式不正确则使用期望地址
        const systemServer = sysproxy?.server
        if (
          systemServer &&
          systemServer !== '-' &&
          !systemServer.startsWith(':')
        ) {
          return systemServer
        } else {
          // 系统地址无效，返回期望的代理地址
          const proxyHost = verge.proxy_host || '127.0.0.1'
          return `${proxyHost}:${displayedMixedPort}`
        }
      }
    }

    return {
      sysproxy,
      runningMode,
      isRunningModePending,
      systemProxyAddress: calculateSystemProxyAddress(),
    }
  }, [sysproxy, runningMode, isRunningModePending, verge, displayedMixedPort])

  const coreDataStatusValue = useMemo(
    () => ({
      isCoreDataPending: isProxyViewPending || isClashConfigPending,
    }),
    [isProxyViewPending, isClashConfigPending],
  )

  const refreshersValue = useMemo(
    () => ({
      refreshProxy,
      refreshClashConfig,
      refreshRules,
      refreshSysproxy,
      refreshRuleProviders,
      refreshAll,
    }),
    [refreshProxy, refreshClashConfig, refreshSysproxy, refreshAll],
  )

  return (
    <ProxiesContext value={proxiesValue}>
      <ClashConfigContext value={clashConfigValue}>
        <SystemContext value={systemValue}>
          <CoreDataStatusContext value={coreDataStatusValue}>
            <RefreshersContext value={refreshersValue}>
              {children}
            </RefreshersContext>
          </CoreDataStatusContext>
        </SystemContext>
      </ClashConfigContext>
    </ProxiesContext>
  )
}
