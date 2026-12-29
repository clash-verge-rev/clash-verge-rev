import {
  delayProxyByName,
  healthcheckNodeInProvider,
} from 'tauri-plugin-mihomo-api'
import { afterEach, beforeEach, expect, test, vi } from 'vitest'

import type { InteractableProxyMember } from '@/types/proxy-view'

import delayManager from './delay'
vi.mock('tauri-plugin-mihomo-api', () => ({
  delayProxyByName: vi.fn(),
  healthcheckNodeInProvider: vi.fn(),
}))
vi.mock('@/utils/debug', () => ({ debugLog: vi.fn() }))
const providerNode = (name: string): InteractableProxyMember => ({
  kind: 'node',
  ref: { kind: 'node', name, recordId: name },
  node: {
    recordId: name,
    name,
    type: 'Shadowsocks',
    history: [],
    source: { kind: 'provider', providerName: 'sample', proxyName: name },
    udp: false,
    xudp: false,
    tfo: false,
    mptcp: false,
    smux: false,
  },
})
const TIMEOUT = 10_000
const TRANSPORT_TIMEOUT = 15_000
beforeEach(() => {
  vi.useFakeTimers()
  vi.spyOn(Math, 'random').mockReturnValue(0)
  vi.mocked(delayProxyByName).mockReset()
  vi.mocked(healthcheckNodeInProvider).mockReset()
})
afterEach(() => {
  vi.useRealTimers()
})
const trackTransport = () => {
  let outstanding = 0,
    peak = 0
  const activeNodes = new Set<string>()
  let overlappingRetry = false
  const calls: string[] = []
  vi.mocked(healthcheckNodeInProvider).mockImplementation(
    async (_provider, name) => {
      calls.push(name)
      peak = Math.max(peak, ++outstanding)
      if (activeNodes.has(name)) overlappingRetry = true
      activeNodes.add(name)
      await new Promise((resolve) => setTimeout(resolve, TRANSPORT_TIMEOUT))
      activeNodes.delete(name)
      outstanding--
      return { delay: 0 }
    },
  )
  return {
    get outstanding() {
      return outstanding
    },
    get peak() {
      return peak
    },
    get overlappingRetry() {
      return overlappingRetry
    },
    calls,
  }
}
test('retains transport slots until all timed-out provider requests settle', async () => {
  const transport = trackTransport()
  const nodes = Array.from({ length: 40 }, (_, i) => providerNode('batch-' + i))
  const batch = delayManager.checkListDelay(nodes, 'batch', TIMEOUT, 10)
  await vi.advanceTimersByTimeAsync(TIMEOUT + 1)
  const outstandingAtDeadline = transport.outstanding
  await vi.runAllTimersAsync()
  await batch
  expect(outstandingAtDeadline).toBe(10)
  expect(transport.peak).toBe(10)
  expect(transport.overlappingRetry).toBe(false)
  expect(transport.calls).toHaveLength(80)
  expect(transport.outstanding).toBe(0)
  expect(
    nodes.every((node) => delayManager.getDelay(node.ref.name, 'batch') === 0),
  ).toBe(true)
})
test('shares the request budget between groups and single checks', async () => {
  const transport = trackTransport()
  const first = delayManager.checkListDelay(
    Array.from({ length: 20 }, (_, i) => providerNode('first-' + i)),
    'first',
    TIMEOUT,
    10,
  )
  await vi.advanceTimersByTimeAsync(1)
  const second = delayManager.checkListDelay(
    [providerNode('second')],
    'second',
    TIMEOUT,
    1,
  )
  const single = delayManager.checkDelay(
    providerNode('single'),
    'single',
    TIMEOUT,
  )
  await vi.runAllTimersAsync()
  await Promise.all([first, second, single])
  expect(transport.peak).toBe(10)
  expect(transport.outstanding).toBe(0)
  expect(transport.calls.indexOf('second')).toBeLessThan(
    transport.calls.indexOf('first-10'),
  )
  expect(transport.calls.indexOf('single')).toBeLessThan(
    transport.calls.indexOf('first-10'),
  )
})
test('publishes the final UI timeout before draining a late transport rejection', async () => {
  const listener = vi.fn(),
    notification = vi.fn()
  delayManager.setListener('late', 'late-group', listener)
  const unsubscribe = delayManager.addGroupListener('late-group', notification)
  vi.mocked(healthcheckNodeInProvider)
    .mockImplementationOnce(async () => {
      await new Promise((resolve) => setTimeout(resolve, TRANSPORT_TIMEOUT))
      return { delay: 0 }
    })
    .mockImplementationOnce(async () => {
      await new Promise((resolve) => setTimeout(resolve, TRANSPORT_TIMEOUT))
      throw new Error('transport timed out')
    })
  let finished = false
  try {
    const batch = delayManager
      .checkListDelay([providerNode('late')], 'late-group', TIMEOUT, 1)
      .then(() => {
        finished = true
      })
    await vi.advanceTimersByTimeAsync(TRANSPORT_TIMEOUT + TIMEOUT + 1)
    const delayAtDeadline = delayManager.getDelay('late', 'late-group'),
      finishedAtDeadline = finished,
      groupNotificationsAtDeadline = notification.mock.calls.length
    await vi.runAllTimersAsync()
    await batch
    expect(delayAtDeadline).toBe(0)
    expect(finishedAtDeadline).toBe(false)
    expect(groupNotificationsAtDeadline).toBe(0)
    expect(notification).toHaveBeenCalledTimes(1)
    expect(delayManager.getDelay('late', 'late-group')).toBe(0)
    expect(listener.mock.calls.map(([update]) => update.delay)).toEqual([-2, 0])
  } finally {
    delayManager.removeListener('late', 'late-group')
    unsubscribe()
  }
})
test('returns fast or rejected transport results and frees the shared budget', async () => {
  const transportError = new Error('connection failed')
  vi.spyOn(console, 'error').mockImplementation(() => {})
  vi.mocked(healthcheckNodeInProvider)
    .mockRejectedValueOnce(transportError)
    .mockResolvedValue({ delay: 30 })
  const checks = Array.from({ length: 11 }, (_, i) =>
    delayManager.checkDelay(providerNode('quick-' + i), 'quick', TIMEOUT),
  )
  await vi.runAllTimersAsync()
  const results = await Promise.all(checks)
  expect(results.map(({ delay }) => delay)).toEqual([
    1e6,
    ...Array(10).fill(30),
  ])
  expect(healthcheckNodeInProvider).toHaveBeenCalledTimes(11)
})
test('respects a batch concurrency lower than the shared cap', async () => {
  const transport = trackTransport()
  const batch = delayManager.checkListDelay(
    Array.from({ length: 5 }, (_, i) => providerNode('small-' + i)),
    'small',
    TIMEOUT,
    2,
  )
  await vi.runAllTimersAsync()
  await batch
  expect(transport.peak).toBe(2)
  expect(transport.outstanding).toBe(0)
})
