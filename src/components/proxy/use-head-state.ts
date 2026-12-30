import { useCallback, useEffect, useMemo, useState } from 'react'

import { useLocalStorage } from '@/hooks/use-local-storage'
import { useProfiles } from '@/hooks/use-profiles'
import { isRecord } from '@/utils/values'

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

type ProfileHeadState = Partial<Record<string, HeadState>>
type HeadStateStorage = Record<string, unknown>

const HEAD_STATE_KEY = 'proxy-head-state'
const EMPTY_STORAGE: HeadStateStorage = {}
const EMPTY_PROFILE: Record<string, unknown> = {}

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
  const value: unknown = JSON.parse(raw)
  return isRecord(value) ? value : EMPTY_STORAGE
}

function isCompleteHeadState(
  value: Record<string, unknown>,
): value is Record<string, unknown> & HeadState {
  return (
    typeof value.showType === 'boolean' &&
    typeof value.testUrl === 'string' &&
    typeof value.filterText === 'string' &&
    (value.sortType === 0 || value.sortType === 1 || value.sortType === 2) &&
    (value.textState === null ||
      value.textState === 'url' ||
      value.textState === 'filter') &&
    [
      'open',
      'filterMatchCase',
      'filterMatchWholeWord',
      'filterUseRegularExpression',
    ].every(
      (key) => value[key] === undefined || typeof value[key] === 'boolean',
    )
  )
}
function parseHeadState(value: unknown): HeadState | undefined {
  if (!isRecord(value)) return undefined
  const sortType = value.sortType
  const textState = value.textState
  if (isCompleteHeadState(value)) return value
  return {
    ...value,
    open: typeof value.open === 'boolean' ? value.open : DEFAULT_STATE.open,
    showType:
      typeof value.showType === 'boolean'
        ? value.showType
        : DEFAULT_STATE.showType,
    sortType: sortType === 1 || sortType === 2 ? sortType : 0,
    filterText: typeof value.filterText === 'string' ? value.filterText : '',
    filterMatchCase: value.filterMatchCase === true,
    filterMatchWholeWord: value.filterMatchWholeWord === true,
    filterUseRegularExpression: value.filterUseRegularExpression === true,
    textState: textState === 'url' || textState === 'filter' ? textState : null,
    testUrl: typeof value.testUrl === 'string' ? value.testUrl : '',
  }
}
export function useHeadStateNew() {
  const { profiles } = useProfiles()
  const current = profiles?.current || ''

  const [storage, setStorage] = useLocalStorage(
    HEAD_STATE_KEY,
    EMPTY_STORAGE,
    parseStorage,
  )
  const stored = storage[current]
  const saved = isRecord(stored) ? stored : EMPTY_PROFILE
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
      setStorage((previous) => ({ ...previous, [profile.id]: groups }))
    })

    return () => clearTimeout(timer)
  }, [groups, profile, setStorage])

  const setHeadState = useCallback(
    (groupName: string, patch: Partial<HeadState>) => {
      setState((previous) => {
        if (previous.profile !== profile) return previous
        const raw = previous.groups[groupName]
        const group = isRecord(raw) ? raw : DEFAULT_STATE
        return {
          profile,
          groups: { ...previous.groups, [groupName]: { ...group, ...patch } },
        }
      })
    },
    [profile],
  )

  const headStates = useMemo<ProfileHeadState>(() => {
    const states: ProfileHeadState = Object.create(null)
    for (const [name, raw] of Object.entries(groups)) {
      states[name] = parseHeadState(raw)
    }
    return states
  }, [groups])
  return [headStates, setHeadState] as const
}
