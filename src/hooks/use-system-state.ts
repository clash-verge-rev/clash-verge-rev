import { getAppUptime, type RunState, type RunningMode } from '@/services/cmds'
import { useQuery } from '@/services/query-client'
import { useAppReads, useRunState } from '@/store/app-store-context'

const appUptimeQueryKey = ['appUptime'] as const

/** Fail closed until the first snapshot so TUN never flashes as available. */
const unknownRunState: RunState = {
  mode: 'NotRunning',
  service: 'unknown',
  serviceUnavailableReason: null,
  pendingAction: null,
  sidecarAllowed: false,
  isAdmin: false,
  opInFlight: false,
  tunSwitching: null,
  serviceUsable: false,
  tunCapable: false,
  serviceNeedsAttention: false,
}

/** Event-driven run state; Rust owns all derived availability decisions. */
export function useSystemState() {
  const { readRunState } = useAppReads()
  const snapshot = useRunState()
  const runState = snapshot ?? unknownRunState

  return {
    runState,
    runningMode: runState.mode as RunningMode,
    isAdminMode: runState.isAdmin,
    isSidecarMode: runState.mode === 'Sidecar',
    isServiceMode: runState.mode === 'Service',
    isTunModeAvailable: runState.tunCapable,
    tunSwitching: runState.tunSwitching,
    isTunSwitching: runState.tunSwitching !== null,
    serviceNeedsAttention: runState.serviceNeedsAttention,
    mutateSystemState: readRunState,
    isLoading: snapshot == null,
  }
}

export function useAppUptime() {
  const { data: uptime = 0 } = useQuery({
    queryKey: appUptimeQueryKey,
    queryFn: getAppUptime,
    // The wrapper maps staleTime to SWR's dedupingInterval, which drops
    // refetchInterval ticks while it exceeds the interval.
    refetchInterval: 3000,
    refetchOnWindowFocus: false,
    refetchOnReconnect: false,
    retry: 1,
  })

  return uptime
}
