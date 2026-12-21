import { useLockFn } from 'ahooks'
import i18n from 'i18next'
import { useCallback } from 'react'
import { getVersion } from 'tauri-plugin-mihomo-api'

import {
  getClashInfo,
  getClashMode,
  getRuntimeConfig,
  getRuntimeSummary,
  patchClashConfig,
} from '@/services/cmds'
import { mutate } from '@/services/mutate'
import {
  revalidateQueries,
  revalidateQuery,
  setCacheData,
  useQuery,
} from '@/services/query-client'

type MutateClashUpdater =
  | ((old: IConfigData | undefined) => IConfigData | undefined)
  | IConfigData
  | undefined

const PORT_KEYS = [
  'port',
  'socks-port',
  'mixed-port',
  'redir-port',
  'tproxy-port',
] as const

type ClashInfoPatch = Partial<
  Pick<
    IConfigData,
    | 'port'
    | 'socks-port'
    | 'mixed-port'
    | 'redir-port'
    | 'tproxy-port'
    | 'external-controller'
    | 'secret'
  >
>

const hasClashInfoPayload = (patch: ClashInfoPatch) =>
  PORT_KEYS.some((key) => patch[key] != null) ||
  patch['external-controller'] != null ||
  patch.secret != null

const validatePortRange = (port: number) => {
  if (port < 1000) {
    throw new Error(
      i18n.t(($) => $.settings.modals.clashPort.messages.portTooLow),
    )
  }
  if (port > 65535) {
    throw new Error(
      i18n.t(($) => $.settings.modals.clashPort.messages.portTooHigh),
    )
  }
}

const validatePorts = (patch: ClashInfoPatch) => {
  PORT_KEYS.forEach((key) => {
    const port = patch[key]
    if (!port) return
    validatePortRange(port)
  })
}

const runtimeKeys = [['getRuntimeConfig'], ['getRuntimeSummary']] as const

export const useRuntimeSummary = (enabled = true) =>
  useQuery({
    queryKey: ['getRuntimeSummary'],
    queryFn: getRuntimeSummary,
    enabled,
  })

export const useRuntimeConfig = (shouldFetch: boolean = true) => {
  return useQuery({
    queryKey: ['getRuntimeConfig'],
    queryFn: getRuntimeConfig,
    enabled: shouldFetch,
  })
}

// Fault-tolerant fallback for the current proxy mode, read straight from the
// saved clash config on the backend (bypasses the strict BaseConfig path).
export const useClashMode = (shouldFetch: boolean = true) => {
  return useQuery({
    queryKey: ['getClashMode'],
    queryFn: getClashMode,
    enabled: shouldFetch,
  })
}

export const useClashVersion = (enabled = true) => {
  const { data: versionData, refetch: mutateVersion } = useQuery({
    queryKey: ['getVersion'],
    queryFn: getVersion,
    enabled,
  })
  const version = versionData?.meta
    ? `${versionData.version} Mihomo`
    : versionData?.version || '-'

  return { version, mutateVersion }
}

export const useClash = (enabled = true) => {
  const { data: clash, error, isValidating } = useRuntimeConfig(enabled)
  const { version, mutateVersion } = useClashVersion(enabled)

  // Stable identity: consumers pass mutateClash into their own callbacks.
  // revalidateQuery hits the same cache key refetch would, without capturing
  // the per-render refetch closure.
  const mutateClash = useCallback(
    (updater?: MutateClashUpdater, revalidate?: boolean) => {
      if (updater === undefined) {
        return revalidateQueries(runtimeKeys)
      }
      void setCacheData<IConfigData>(['getRuntimeConfig'], updater)
      if (revalidate !== false) {
        return revalidateQueries(runtimeKeys)
      }
      return Promise.resolve()
    },
    [],
  )

  const patchClash = useLockFn(async (patch: Partial<IConfigData>) => {
    await mutate(() => patchClashConfig(patch), {
      id: 'patch-clash-config',
      revalidate: runtimeKeys,
      errorNotice: false,
    })
  })

  return {
    clash,
    error,
    isValidating,
    version,
    mutateClash,
    mutateVersion,
    patchClash,
  }
}

export const useClashInfo = () => {
  const { data: clashInfo, refetch: mutateInfo } = useQuery({
    queryKey: ['getClashInfo'],
    queryFn: getClashInfo,
  })

  const patchInfo = useLockFn(async (patch: ClashInfoPatch) => {
    if (!hasClashInfoPayload(patch)) return

    validatePorts(patch)

    await mutate(() => patchClashConfig(patch), {
      id: 'patch-clash-info',
      revalidate: [['getClashInfo'], ['getClashConfig']],
      errorNotice: false,
    })
  })

  const invalidateClashConfig = useCallback(
    () => revalidateQuery(['getClashConfig']),
    [],
  )

  return {
    clashInfo,
    mutateInfo,
    patchInfo,
    invalidateClashConfig,
  }
}
