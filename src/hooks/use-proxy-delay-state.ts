import { useLockFn } from 'ahooks'
import { useEffect, useReducer } from 'react'

import { useVerge } from '@/hooks/use-verge'
import delayManager from '@/services/delay'
import {
  isInteractableMember,
  isIdleChain,
  memberDetails,
  type ResolvedProxyMember,
} from '@/types/proxy-view'

const PRESET_PROXY_NAMES = [
  'DIRECT',
  'REJECT',
  'REJECT-DROP',
  'PASS',
  'COMPATIBLE',
]

export interface UseProxyDelayState {
  delayValue: number
  isPreset: boolean
  timeout: number
  onDelay: () => Promise<void>
}

export function useProxyDelayState(
  member: ResolvedProxyMember,
  groupName: string,
): UseProxyDelayState {
  const name = member.ref.name
  const details = memberDetails(member)
  const unresolved = member.kind === 'unresolved'
  const isPreset =
    unresolved || isIdleChain(member) || PRESET_PROXY_NAMES.includes(name)
  const [delayValue, updateDelay] = useReducer(
    (_: number, update: { delay: number }) => update.delay,
    -1,
  )
  const { verge } = useVerge()
  const timeout = verge?.default_latency_timeout || 10000

  useEffect(() => {
    if (isPreset) return
    delayManager.setListener(name, groupName, updateDelay)
    return () => {
      delayManager.removeListener(name, groupName)
    }
  }, [name, groupName, isPreset])

  useEffect(() => {
    if (unresolved) {
      updateDelay({ delay: -1 })
      return
    }
    const cachedUpdate = delayManager.getDelayUpdate(name, groupName)
    updateDelay(
      cachedUpdate ?? { delay: delayManager.getDelayFix(member, groupName) },
    )
  }, [details?.history, groupName, member, name, unresolved])

  const onDelay = useLockFn(async () => {
    if (!isInteractableMember(member)) return
    updateDelay({ delay: -2 })
    updateDelay(await delayManager.checkDelay(member, groupName, timeout))
  })

  return {
    delayValue,
    isPreset,
    timeout,
    onDelay,
  }
}
