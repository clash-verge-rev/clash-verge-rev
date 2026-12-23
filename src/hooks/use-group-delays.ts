import { useCallback, useMemo, useSyncExternalStore } from 'react'

import delayManager, { type DelaySnapshot } from '@/services/delay'
import type { ResolvedProxyMember } from '@/types/proxy-view'

export function useGroupDelays(
  group: string | null,
  member: ResolvedProxyMember | undefined,
  menuOpen: false,
): number
export function useGroupDelays(
  group: string | null,
  member: ResolvedProxyMember | undefined,
  menuOpen: boolean,
): DelaySnapshot | number
export function useGroupDelays(
  group: string | null,
  member: ResolvedProxyMember | undefined,
  menuOpen: boolean,
): DelaySnapshot | number {
  const subscribe = useCallback(
    (onSettle: () => void) =>
      group ? delayManager.addGroupListener(group, onSettle) : () => {},
    [group],
  )
  const read = useCallback(
    () =>
      group && menuOpen
        ? delayManager.groupDelays(group)
        : group && member
          ? delayManager.getDelayFix(member, group)
          : -1,
    [group, member, menuOpen],
  )

  return useSyncExternalStore(subscribe, read, read)
}

export const useGroupsDelays = (
  groups: readonly string[],
): ReadonlyMap<string, DelaySnapshot> => {
  // Group membership must remain unambiguous when names contain spaces.
  const groupKey = useMemo(() => JSON.stringify(groups), [groups])

  const subscribe = useCallback(
    (onSettle: () => void) => {
      const names: string[] = JSON.parse(groupKey)
      const unsubscribes = names.map((name) =>
        delayManager.addGroupListener(name, onSettle),
      )
      return () => {
        for (const unsubscribe of unsubscribes) unsubscribe()
      }
    },
    [groupKey],
  )

  const read = useCallback(
    () => delayManager.groupsDelays(groupKey),
    [groupKey],
  )

  return useSyncExternalStore(subscribe, read, read)
}
