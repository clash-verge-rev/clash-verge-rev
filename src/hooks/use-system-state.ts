import { getAppUptime } from '@/services/cmds'
import { useQuery } from '@/services/query-client'
import { unknownRunState } from '@/services/unknown-run-state'
import { useAppReads, useRunState } from '@/store/app-store-context'

const appUptimeQueryKey = ['appUptime'] as const

export function useSystemState() {
  const { readRunState } = useAppReads()
  const snapshot = useRunState()
  const runState = snapshot ?? unknownRunState

  return {
    runState,
    runningMode: runState.mode,
    isAdminMode: runState.isAdmin,
    isSidecarMode: runState.mode === 'Sidecar',
    isServiceMode: runState.mode === 'Service',
    isTunModeAvailable: runState.tunCapable,
    serviceNeedsAttention: runState.serviceNeedsAttention,
    mutateSystemState: readRunState,
    isLoading: snapshot == null,
  }
}

export function useAppUptime() {
  const { data: uptime = 0 } = useQuery({
    queryKey: appUptimeQueryKey,
    queryFn: getAppUptime,
    refetchInterval: 3000,
    refetchOnWindowFocus: false,
    refetchOnReconnect: false,
    retry: 1,
  })

  return uptime
}
