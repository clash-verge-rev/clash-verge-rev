import { afterEach, beforeEach, expect, it, vi } from 'vitest'

import { getPendingFailures } from '@/services/cmds'
import { showNotice } from '@/services/notice-service'
import { appStoreReducer, initialAppStoreState } from '@/store/app-state'
import { createStoreReads } from '@/store/store-reads'

import { usePendingFailures } from './use-pending-failures'

const failures = [
  {
    code: 'SYSPROXY_ENABLE_FAILED',
    detail: 'boom',
    operation: 'systemProxyEnable' as const,
    sequence: 5,
  },
]
const isVisible = vi.hoisted(() => vi.fn(() => Promise.resolve(false)))
const isMinimized = vi.hoisted(() => vi.fn(() => Promise.resolve(false)))

vi.mock('@tauri-apps/api/window', () => ({
  getCurrentWindow: () => ({ isVisible, isMinimized }),
}))
vi.mock('@/services/cmds', () => ({
  getPendingFailures: vi.fn(),
  getSidecarFailure: vi.fn().mockResolvedValue({ revision: 0, detail: null }),
}))
vi.mock('@/services/notice-service', () => ({
  showNotice: { error: vi.fn() },
  syncSidecarFailure: vi.fn(),
}))
vi.mock('@/store/app-store-context', () => ({
  usePendingFailureList: () => failures,
  useSidecarFailure: () => null,
  useAppReads: () => reads,
}))

const flush = () => new Promise((resolve) => setTimeout(resolve, 0))
let cleanups: Array<() => void> = []
let reads: ReturnType<typeof createStoreReads>
let state = initialAppStoreState

vi.mock('react', async (importOriginal) => {
  const actual = await importOriginal<typeof import('react')>()
  return {
    ...actual,
    useRef: <T>(initial: T) => ({ current: initial }),
    useEffect: (effect: () => void | (() => void)) => {
      const cleanup = effect()
      if (typeof cleanup === 'function') cleanups.push(cleanup)
    },
  }
})

beforeEach(() => {
  vi.clearAllMocks()
  cleanups = []
  state = initialAppStoreState
  reads = createStoreReads((action) => {
    state = appStoreReducer(state, action)
  })
  isVisible.mockResolvedValue(false)
  isMinimized.mockResolvedValue(false)
  vi.mocked(getPendingFailures).mockResolvedValue(failures)
  vi.stubGlobal('window', {
    addEventListener: vi.fn(),
    removeEventListener: vi.fn(),
  })
  vi.stubGlobal('document', {
    addEventListener: vi.fn(),
    removeEventListener: vi.fn(),
  })
})

afterEach(() => {
  for (const cleanup of cleanups) cleanup()
  vi.unstubAllGlobals()
})

it('does not replay a hidden failure while the foreground refresh is pending', async () => {
  usePendingFailures()
  reads.readPendingFailures()
  await flush()
  let resolve!: (value: typeof failures) => void
  vi.mocked(getPendingFailures).mockImplementationOnce(
    () =>
      new Promise((r) => {
        resolve = r
      }),
  )
  isVisible.mockResolvedValue(true)
  reads.readPendingFailures()
  const onFocus = vi
    .mocked(window.addEventListener)
    .mock.calls.find(([ev]) => ev === 'focus')?.[1] as (() => void) | undefined
  onFocus?.()
  await flush()
  expect(showNotice.error).not.toHaveBeenCalled()
  resolve([])
  await flush()
  expect(showNotice.error).not.toHaveBeenCalled()
})

it('replays an unchanged accepted snapshot once when watched', async () => {
  usePendingFailures()
  reads.readPendingFailures()
  await flush()
  const originalList = state.pendingFailures
  isVisible.mockResolvedValue(true)
  reads.readPendingFailures()
  await flush()
  expect(state.pendingFailures).toBe(originalList)
  reads.readPendingFailures()
  await flush()
  expect(showNotice.error).toHaveBeenCalledTimes(1)
  expect(showNotice.error).toHaveBeenCalledWith({
    code: 'SYSPROXY_ENABLE_FAILED',
    detail: 'boom',
  })
})

it('excludes failures owned by the recovery dialog', async () => {
  isVisible.mockResolvedValue(true)
  vi.mocked(getPendingFailures).mockResolvedValueOnce([
    { ...failures[0], code: 'SYSPROXY_PRIVILEGE_REQUIRED' },
  ])
  usePendingFailures()
  reads.readPendingFailures()
  await flush()
  expect(showNotice.error).not.toHaveBeenCalled()
})

it('cancels an older window check as soon as a refresh starts', async () => {
  let resolveVisible!: (visible: boolean) => void
  isVisible.mockImplementationOnce(
    () =>
      new Promise((resolve) => {
        resolveVisible = resolve
      }),
  )
  usePendingFailures()
  reads.readPendingFailures()
  await flush()
  vi.mocked(getPendingFailures).mockImplementationOnce(
    () => new Promise(() => {}),
  )
  reads.readPendingFailures()
  resolveVisible(true)
  await flush()
  expect(showNotice.error).not.toHaveBeenCalled()
})

it('does not show a snapshot after unmount', async () => {
  let resolveVisible!: (visible: boolean) => void
  isVisible.mockImplementationOnce(
    () =>
      new Promise((resolve) => {
        resolveVisible = resolve
      }),
  )
  usePendingFailures()
  reads.readPendingFailures()
  await flush()
  for (const cleanup of cleanups) cleanup()
  cleanups = []
  resolveVisible(true)
  await flush()
  expect(showNotice.error).not.toHaveBeenCalled()
})

it('replays a completed snapshot on mount but not during a newer read', async () => {
  reads.readPendingFailures()
  await flush()
  isVisible.mockResolvedValue(true)
  vi.mocked(getPendingFailures).mockImplementationOnce(
    () => new Promise(() => {}),
  )
  reads.readPendingFailures()
  usePendingFailures()
  await flush()
  expect(showNotice.error).not.toHaveBeenCalled()
  for (const cleanup of cleanups) cleanup()
  cleanups = []
  reads.readPendingFailures()
  await flush()
  usePendingFailures()
  await flush()
  expect(showNotice.error).toHaveBeenCalledTimes(1)
})
