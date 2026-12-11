import { beforeEach, expect, it, vi } from 'vitest'

import {
  getPendingFailures,
  getRuntimeState,
  type RunState,
} from '@/services/cmds'

import { appStoreReducer, initialAppStoreState } from './app-state'
import { createStoreReads } from './store-reads'

vi.mock('@/services/cmds', () => ({
  getRuntimeState: vi.fn(),
  getPendingFailures: vi.fn().mockResolvedValue([]),
  getSidecarFailure: vi.fn().mockResolvedValue({ revision: 0, detail: null }),
}))

beforeEach(() => vi.clearAllMocks())

it('keeps a newer run-state event when an older snapshot returns', async () => {
  let resolve!: (state: RunState) => void
  vi.mocked(getRuntimeState).mockImplementationOnce(
    () =>
      new Promise((r) => {
        resolve = r
      }),
  )
  let state = initialAppStoreState
  const reads = createStoreReads((action) => {
    state = appStoreReducer(state, action)
  })
  const pending = reads.readRunState()
  const running = { mode: 'Service' } as RunState
  reads.acceptRunState(running)
  resolve({ mode: 'NotRunning' } as RunState)
  expect(await pending).toBe(running)
  expect(state.runState).toBe(running)
})

it('keeps the newer read when run-state replies arrive in reverse order', async () => {
  let resolveFirst!: (state: RunState) => void
  vi.mocked(getRuntimeState)
    .mockImplementationOnce(
      () =>
        new Promise((r) => {
          resolveFirst = r
        }),
    )
    .mockResolvedValueOnce({ mode: 'Service' } as RunState)
  let state = initialAppStoreState
  const reads = createStoreReads((action) => {
    state = appStoreReducer(state, action)
  })
  const first = reads.readRunState()
  const second = reads.readRunState()
  await second
  resolveFirst({ mode: 'NotRunning' } as RunState)
  expect((await first).mode).toBe('Service')
  expect(state.runState?.mode).toBe('Service')
})

it('does not restore cleared pending failures from an older read', async () => {
  let resolveFirst!: (
    failures: Awaited<ReturnType<typeof getPendingFailures>>,
  ) => void
  vi.mocked(getPendingFailures)
    .mockImplementationOnce(
      () =>
        new Promise((r) => {
          resolveFirst = r
        }),
    )
    .mockResolvedValueOnce([])
  let state = initialAppStoreState
  const reads = createStoreReads((action) => {
    state = appStoreReducer(state, action)
  })
  reads.readPendingFailures()
  reads.readPendingFailures()
  await Promise.resolve()
  resolveFirst([
    {
      code: 'proxy',
      detail: 'old',
      operation: 'systemProxyEnable',
      sequence: 1,
    },
  ])
  await Promise.resolve()
  expect(state.pendingFailures).toEqual([])
})

it('notifies subscribers only of accepted reads and releases subscriptions', async () => {
  let resolveFirst!: (
    failures: Awaited<ReturnType<typeof getPendingFailures>>,
  ) => void
  vi.mocked(getPendingFailures)
    .mockImplementationOnce(
      () =>
        new Promise((resolve) => {
          resolveFirst = resolve
        }),
    )
    .mockResolvedValueOnce([])
    .mockResolvedValueOnce([])
  const reads = createStoreReads(() => {})
  const listener = vi.fn()
  const unsubscribe = reads.subscribePendingFailures(listener)
  reads.readPendingFailures()
  reads.readPendingFailures()
  await Promise.resolve()
  resolveFirst([
    {
      code: 'proxy',
      detail: 'old',
      operation: 'systemProxyEnable',
      sequence: 1,
    },
  ])
  await Promise.resolve()
  expect(listener.mock.calls).toEqual([[null], [null], [[]]])
  unsubscribe()
  reads.readPendingFailures()
  await Promise.resolve()
  expect(listener.mock.calls).toEqual([[null], [null], [[]]])
})

it('keeps the current state reference when loaded snapshots are unchanged', () => {
  const runState = {
    mode: 'Service',
    service: 'ready',
    serviceUnavailableReason: null,
    pendingAction: null,
    sidecarAllowed: true,
    isAdmin: false,
    opInFlight: false,
    serviceUsable: true,
    tunCapable: true,
    serviceNeedsAttention: false,
  } as RunState
  const failure = {
    code: 'proxy',
    detail: 'detail',
    operation: 'systemProxyEnable' as const,
    sequence: 1,
  }
  const initial = appStoreReducer(
    appStoreReducer(initialAppStoreState, {
      type: 'runState/loaded',
      runState,
    }),
    { type: 'pendingFailures/loaded', failures: [failure] },
  )
  expect(
    appStoreReducer(initial, {
      type: 'runState/loaded',
      runState: { ...runState },
    }),
  ).toBe(initial)
  expect(
    appStoreReducer(initial, {
      type: 'pendingFailures/loaded',
      failures: [{ ...failure }],
    }),
  ).toBe(initial)

  const runStateMutations: Array<RunState> = [
    { ...runState, mode: 'Sidecar' },
    { ...runState, opInFlight: true },
  ]
  for (const nextRunState of runStateMutations) {
    expect(
      appStoreReducer(initial, {
        type: 'runState/loaded',
        runState: nextRunState,
      }),
    ).not.toBe(initial)
  }

  const failureMutations = [
    [{ ...failure, code: 'other' }],
    [{ ...failure, detail: 'changed' }],
    [{ ...failure, operation: 'systemProxyDisable' as const }],
    [{ ...failure, sequence: 2 }],
    [],
  ]
  for (const failures of failureMutations) {
    expect(
      appStoreReducer(initial, { type: 'pendingFailures/loaded', failures }),
    ).not.toBe(initial)
  }
})
