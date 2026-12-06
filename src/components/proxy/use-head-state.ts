import { useCallback, useEffect, useState } from 'react'

import { useLocalStorage } from '@/hooks/use-local-storage'
import { useProfiles } from '@/hooks/use-profiles'

import { ProxySortType } from './use-filter-sort'

export interface HeadState {
  open?: boolean
  showType: boolean
  sortType: ProxySortType
  filterText: string
  filterMatchCase?: boolean
  filterMatchWholeWord?: boolean
  filterUseRegularExpression?: boolean
  textState: 'url' | 'filter' | null
  testUrl: string
}

type ProfileHeadState = Record<string, HeadState>
type HeadStateStorage = Record<string, ProfileHeadState>

const HEAD_STATE_KEY = 'proxy-head-state'
const EMPTY_STORAGE: HeadStateStorage = {}
const EMPTY_PROFILE: ProfileHeadState = {}

export const DEFAULT_STATE: HeadState = {
  open: false,
  showType: true,
  sortType: 0,
  filterText: '',
  filterMatchCase: false,
  filterMatchWholeWord: false,
  filterUseRegularExpression: false,
  textState: null,
  testUrl: '',
}

const parseStorage = (raw: string): HeadStateStorage => {
  const value = JSON.parse(raw) as HeadStateStorage | null
  return value && typeof value === 'object' && !Array.isArray(value)
    ? value
    : EMPTY_STORAGE
}

const getProfileState = (storage: HeadStateStorage, profile: string) => {
  const state = storage[profile]
  return state && typeof state === 'object' && !Array.isArray(state)
    ? state
    : EMPTY_PROFILE
}

export function useHeadStateNew() {
  const { profiles } = useProfiles()
  const current = profiles?.current || ''

  const [storage, setStorage] = useLocalStorage(
    HEAD_STATE_KEY,
    EMPTY_STORAGE,
    parseStorage,
  )
  const saved = getProfileState(storage, current)
  // The active profile owns its live state even if persistence fails.
  const [state, setState] = useState(() => ({
    profile: { id: current, initialGroups: saved },
    groups: saved,
  }))
  const { profile, groups } = state
  if (profile.id !== current) {
    setState({ profile: { id: current, initialGroups: saved }, groups: saved })
  }

  useEffect(() => {
    if (groups === profile.initialGroups) return
    const timer = setTimeout(() => {
      setStorage((previous) => ({
        ...previous,
        [profile.id]: groups,
      }))
    })

    return () => clearTimeout(timer)
  }, [groups, profile, setStorage])

  const setHeadState = useCallback(
    (groupName: string, patch: Partial<HeadState>) => {
      setState((previous) => {
        if (previous.profile !== profile) return previous
        const group = previous.groups[groupName] ?? DEFAULT_STATE
        return {
          profile,
          groups: { ...previous.groups, [groupName]: { ...group, ...patch } },
        }
      })
    },
    [profile],
  )

  return [groups, setHeadState] as const
}
