import { afterEach, beforeEach, expect, it, vi } from 'vitest'

import { showNotice } from '@/services/notice-service'

import { usePendingFailures } from './use-pending-failures'

const failures = vi.hoisted(() => [
  {
    code: 'SYSPROXY_ENABLE_FAILED',
    detail: 'boom',
    operation: 'systemProxyEnable' as const,
    sequence: 5,
  },
])

const isVisible = vi.hoisted(() => vi.fn(() => Promise.resolve(false)))
const isMinimized = vi.hoisted(() => vi.fn(() => Promise.resolve(false)))

vi.mock('@tauri-apps/api/window', () => ({
  getCurrentWindow: () => ({ isVisible, isMinimized }),
}))
vi.mock('@/services/notice-service', () => ({
  showNotice: { error: vi.fn() },
  syncSidecarFailure: vi.fn(),
}))
vi.mock('@/store/app-store-context', () => ({
  usePendingFailureList: () => failures,
  useSidecarFailure: () => null,
}))

const flush = () => new Promise((resolve) => setTimeout(resolve, 0))

let cleanups: Array<() => void> = []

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
  isVisible.mockResolvedValue(false)
  isMinimized.mockResolvedValue(false)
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

it('shows pending toast after window becomes watched even when list ref is unchanged', async () => {
  usePendingFailures()
  await flush()
  expect(showNotice.error).not.toHaveBeenCalled()

  const onFocus = vi
    .mocked(window.addEventListener)
    .mock.calls.find(([ev]) => ev === 'focus')?.[1] as () => void
  expect(onFocus).toBeTypeOf('function')

  isVisible.mockResolvedValue(true)
  onFocus()
  onFocus()
  await flush()

  expect(showNotice.error).toHaveBeenCalledTimes(1)
  expect(showNotice.error).toHaveBeenCalledWith({
    code: 'SYSPROXY_ENABLE_FAILED',
    detail: 'boom',
  })
  expect(window.removeEventListener).toHaveBeenCalledWith('focus', onFocus)
})
