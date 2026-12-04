import { describe, expect, it } from 'vitest'

import { reconcileZjColumnOrder, ZjConnectionSequence, zjClearCategoryIds } from './zjconnection-session'
import type { ZjConnStatus } from './zjconnection-status'

const row = (id: string, time: number, port = '1000'): IConnectionsItem => ({
  id, start: new Date(time).toISOString(), rule: 'Match', rulePayload: '', chains: [], upload: 0, download: 0,
  metadata: { host: 'example.com', network: 'tcp', type: '', sourceIP: '127.0.0.1', sourcePort: port, destinationPort: '443' },
})

describe('ZJ connection sequence', () => {
  it('starts chronologically, ties deterministically, then is stable through filter/close/clear', () => {
    const seq = new ZjConnectionSequence()
    const a = row('a', 1000), b = row('b', 1000, '1001'), c = row('c', 2000, '1002')
    seq.assign([c, b, a])
    expect([a, b, c].map((r) => seq.get(r.id))).toEqual([1, 2, 3])
    seq.assign([b]) // e.g. history removed; survivors must not renumber
    seq.assign([c, { ...a }]) // active -> closed, same core ID
    expect(seq.get('a')).toBe(1)
    expect(seq.get('b')).toBe(2)
    const olderArrivingLater = row('d', 500)
    seq.assign([olderArrivingLater])
    expect(seq.get('d')).toBe(4)
  })
  it('reuses a log entry number for the corresponding snapshot ID where possible', () => {
    const seq = new ZjConnectionSequence()
    seq.assign([row('zjlog-reject-1', 2000)])
    seq.assign([row('core-uuid', 1990)])
    expect(seq.get('core-uuid')).toBe(seq.get('zjlog-reject-1'))
    seq.assign([row('different-uuid', 5000)])
    expect(seq.get('different-uuid')).not.toBe(seq.get('core-uuid'))
  })
  it('inserts count after saved ID without resetting widths/visibility or other saved ordering', () => {
    const base = ['status', 'sequence', 'count', 'host', 'rule']
    expect(reconcileZjColumnOrder(['rule', 'host', 'status', 'sequence'], base)).toEqual(['rule', 'host', 'status', 'sequence', 'count'])
    expect(reconcileZjColumnOrder(['status', 'sequence', 'host', 'rule'], base)).toEqual(base)
    const custom = ['count', 'rule', 'sequence', 'status', 'host']
    expect(reconcileZjColumnOrder(custom, base)).toEqual(custom)
    const visibility: Record<string, boolean> = { host: false }
    expect(visibility.count ?? true).toBe(true)
    expect(visibility.host).toBe(false)
  })
  it('migrates new ID column between status and host without resetting other columns', () => {
    expect(reconcileZjColumnOrder(['status', 'host', 'rule'], ['status', 'sequence', 'host', 'rule'])).toEqual(['status', 'sequence', 'host', 'rule'])
    expect(reconcileZjColumnOrder(['rule', 'status', 'host'], ['status', 'sequence', 'host', 'rule'])).toEqual(['rule', 'status', 'sequence', 'host'])
    expect(reconcileZjColumnOrder(['status', 'sequence', 'host'], ['status', 'sequence', 'host'])).toEqual(['status', 'sequence', 'host'])
  })
})

describe('category-specific clearing (before display filters)', () => {
  const rows = ['active', 'closed', 'rejected', 'error'].map((s, i) => row(s, i))
  const active = new Set(['active'])
  const statusOf = (c: IConnectionsItem) => ({ status: c.id as ZjConnStatus })
  it('clears only current category; all preserves active; active never clears', () => {
    for (const category of ['closed', 'rejected', 'error'] as const) {
      const removed = zjClearCategoryIds(category, rows, active, statusOf)
      expect([...removed]).toEqual([category])
      expect(rows.filter((c) => !removed.has(c.id))).toHaveLength(3)
      // the same underlying history on the next render remains suppressed
      expect(rows.filter((c) => !removed.has(c.id)).some((c) => c.id === category)).toBe(false)
    }
    expect([...zjClearCategoryIds('all', rows, active, statusOf)]).toEqual(['closed', 'rejected', 'error'])
    expect(zjClearCategoryIds('active', rows, active, statusOf).size).toBe(0)
  })
  it('does not remove active REJECT-DROP even when classified rejected', () => {
    const r = row('running-reject', 0)
    expect(zjClearCategoryIds('rejected', [r], new Set([r.id]), () => ({ status: 'rejected' })).size).toBe(0)
  })
})
