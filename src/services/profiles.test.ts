import { afterEach, expect, it, vi } from 'vitest'

import { getProfiles, patchProfilesConfig } from '@/services/cmds'
import { showNotice } from '@/services/notice-service'
import { revalidateQuery, setCacheData } from '@/services/query-client'

import {
  getProfileSwitch,
  profilesQueryKey,
  selectProfile,
  subscribeProfileSwitch,
} from './profiles'

vi.mock('tauri-plugin-mihomo-api', () => ({
  closeAllConnections: vi.fn().mockResolvedValue(undefined),
}))
vi.mock('@/services/cmds', () => ({
  getProfiles: vi.fn().mockResolvedValue({ current: 'A' }),
  patchProfilesConfig: vi.fn(),
}))
vi.mock('@/services/notice-service', () => ({
  showNotice: { error: vi.fn(), info: vi.fn(), success: vi.fn() },
}))

afterEach(() => {
  vi.clearAllMocks()
  vi.useRealTimers()
})

it('keeps the latest choice and loading state across subscriptions', async () => {
  vi.useFakeTimers()
  await setCacheData(profilesQueryKey, { current: 'A' })
  let completeFirst!: () => void
  vi.mocked(patchProfilesConfig)
    .mockImplementationOnce(
      () =>
        new Promise((resolve) => {
          completeFirst = () => resolve({ status: 'valid' })
        }),
    )
    .mockResolvedValueOnce({ status: 'valid' })

  const leavePage = subscribeProfileSwitch(vi.fn())
  selectProfile('B', false, 'A')
  leavePage()

  await vi.advanceTimersByTimeAsync(400)
  expect(getProfileSwitch()).toEqual({ profile: 'B', showProgress: true })

  const onReturn = vi.fn(() => getProfileSwitch())
  const unsubscribe = subscribeProfileSwitch(onReturn)
  try {
    selectProfile('C', false, 'A')
    selectProfile('A', false, 'A')
    expect(onReturn).toHaveLastReturnedWith({
      profile: 'A',
      showProgress: true,
    })
    expect(patchProfilesConfig).toHaveBeenCalledExactlyOnceWith({
      current: 'B',
    })
    expect(await revalidateQuery(profilesQueryKey)).toEqual({ current: 'A' })

    completeFirst()
    await vi.advanceTimersByTimeAsync(0)
    expect(patchProfilesConfig).toHaveBeenCalledTimes(2)
    expect(patchProfilesConfig).toHaveBeenLastCalledWith({ current: 'A' })
    expect(getProfileSwitch()).toBeNull()
    expect(await revalidateQuery(profilesQueryKey)).toEqual({ current: 'A' })
  } finally {
    unsubscribe()
  }
})

it('refreshes the confirmed profile and applies the next choice after an error', async () => {
  vi.useFakeTimers()
  const failure = new Error('profile switch failed')
  vi.mocked(patchProfilesConfig)
    .mockRejectedValueOnce(failure)
    .mockResolvedValueOnce({ status: 'valid' })

  selectProfile('B', false, 'A')
  selectProfile('C', false, 'A')
  await vi.advanceTimersByTimeAsync(0)
  expect(showNotice.error).toHaveBeenCalledExactlyOnceWith(failure, 4000)
  expect(getProfiles).toHaveBeenCalledOnce()
  expect(patchProfilesConfig).toHaveBeenLastCalledWith({ current: 'C' })
  expect(getProfileSwitch()).toBeNull()
  expect(await revalidateQuery(profilesQueryKey)).toEqual({ current: 'C' })
})

it('lets the user reapply the current profile after a rejected selection', async () => {
  vi.useFakeTimers()
  vi.mocked(patchProfilesConfig)
    .mockResolvedValueOnce({
      status: 'invalid',
      kind: 'coreRejected',
      message: 'invalid profile',
    })
    .mockResolvedValueOnce({ status: 'valid' })

  selectProfile('B', false, 'A')
  await vi.advanceTimersByTimeAsync(0)
  expect(getProfileSwitch()).toBeNull()
  expect(await revalidateQuery(profilesQueryKey)).toEqual({ current: 'A' })

  selectProfile('A', false, 'A')
  expect(patchProfilesConfig).toHaveBeenCalledExactlyOnceWith({ current: 'B' })
  selectProfile('A', true, 'A')
  await vi.advanceTimersByTimeAsync(0)
  expect(patchProfilesConfig).toHaveBeenLastCalledWith({ current: 'A' })
  expect(getProfileSwitch()).toBeNull()
})
