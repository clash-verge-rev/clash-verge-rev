// ZJ 定制：分类互斥、筛选与计数、精确 Match 和状态色。
import { createTheme } from '@mui/material/styles'
import { describe, expect, it } from 'vitest'

import { filterZjConnections, partitionZjConnections, ZJ_CONNECTION_TABS } from './zjconnection-filter'
import type { ZjConnStatus } from './zjconnection-status'
import { zjStatusColor } from './zjconnection-status-color'

const row = (id: string, rule: string, network = 'tcp'): IConnectionsItem => ({
  id, rule, rulePayload: 'Match', start: '', chains: [], upload: 0, download: 0,
  metadata: { network, host: `${id}.example.com`, sourceIP: '', sourcePort: '', destinationPort: '443', type: '' },
})

describe('ZJ connection categories and Match filter', () => {
  const a = row('active', 'Match')
  const r = row('rejected', 'MATCH', 'udp')
  const e = row('error', 'Domain')
  const c = row('closed', 'DomainMatch')
  const rows = [a, r, e, c, a]
  const statusOf = (v: IConnectionsItem) => ({ status: v.id as ZjConnStatus })
  it('has exact tab order, dedupes and partitions into four disjoint states', () => {
    expect(ZJ_CONNECTION_TABS.map((t) => t.label)).toEqual(['全部', '活跃', '被拒绝', '出错', '已关闭'])
    const buckets = partitionZjConnections(rows, statusOf)
    expect(buckets.all).toEqual([a, r, e, c])
    for (const status of ['active', 'rejected', 'error', 'closed'] as const)
      expect(buckets[status]).toEqual([rows.find((v) => v.id === status)])
    expect(buckets.closed).not.toContain(r)
    expect(buckets.closed).not.toContain(e)
  })
  it('only matches actual rule exactly, case-insensitively; composes network and search', () => {
    const filtered = filterZjConnections(rows, { onlyMatch: true, network: 'all' })
    const buckets = partitionZjConnections(filtered, statusOf)
    expect(buckets.all).toEqual([a, r])
    expect(buckets.active.length + buckets.rejected.length + buckets.error.length + buckets.closed.length).toBe(2)
    expect(filterZjConnections([a, r, e, c], { onlyMatch: true, network: 'tcp' })).toEqual([a])
    expect(filterZjConnections([a, r], { onlyMatch: true, network: 'all', search: (text) => text.includes('rejected') })).toEqual([r])
    expect(filterZjConnections([e, c, row('x', 'MatchExtra')], { onlyMatch: true, network: 'all' })).toEqual([])
    expect(filterZjConnections([a, e], { onlyMatch: false, network: 'all' })).toEqual([a, e])
  })
})

describe('status colors', () => {
  for (const mode of ['light', 'dark'] as const) {
    it(`${mode}: blue active, grey closed; red/yellow unchanged`, () => {
      const p = createTheme({ palette: { mode } }).palette
      expect(zjStatusColor(p, 'active')).toBe(mode === 'dark' ? p.info.light : p.info.main)
      expect(zjStatusColor(p, 'closed')).toBe(p.grey[mode === 'dark' ? 400 : 600])
      expect(zjStatusColor(p, 'rejected')).toBe(mode === 'dark' ? p.error.light : p.error.main)
      expect(zjStatusColor(p, 'error')).toBe(mode === 'dark' ? p.warning.light : p.warning.main)
    })
  }
})

describe('hide normally closed composition', () => {
  it('keeps active, rejected and errored in counts; closed tab is zero; toggle does not discard rows', async () => {
    const { filterZjNormallyClosed } = await import('./zjconnection-filter')
    const rows = ['active', 'rejected', 'error', 'closed'].map((s) => row(s, 'Match'))
    const statusOf = (c: IConnectionsItem) => ({ status: c.id as ZjConnStatus })
    const buckets = partitionZjConnections(filterZjNormallyClosed(rows, true, statusOf), statusOf)
    expect(buckets.all.map((c) => c.id)).toEqual(['active', 'rejected', 'error'])
    expect(buckets.closed).toHaveLength(0)
    expect(buckets.rejected).toHaveLength(1)
    expect(buckets.error).toHaveLength(1)
    expect(filterZjNormallyClosed(rows, false, statusOf)).toBe(rows)
    expect(rows).toHaveLength(4)
  })
  it('composes with sidebar, Match, network/search and YAML hidden override independently', async () => {
    const { filterZjNormallyClosed } = await import('./zjconnection-filter')
    const { buildZjFacetCounts, createZjFacetResolver, filterZjFacet } = await import('./zjconnection-sidebar-model')
    const active = row('active', 'Match'), closed = row('closed', 'Match')
    const reject = row('rejected', 'Domain', 'udp'), error = row('error', 'Match')
    active.metadata.process = 'Foo'
    closed.metadata.process = 'ClosedOnly'
    reject.metadata.process = 'Bar'
    error.metadata.process = 'Foo'
    const all = [active, closed, reject, error]
    const statusOf = (c: IConnectionsItem) => ({ status: c.id as ZjConnStatus })
    // Simulate YAML-hidden active row; 显示隐藏项 can bypass this exclusion only, never hideClosed.
    const build = (showHidden: boolean) => filterZjConnections(
      filterZjNormallyClosed(all, true, statusOf).filter((c) => showHidden || c.id !== 'active'),
      { onlyMatch: true, network: 'tcp', search: (text) => text.includes('example.com') },
    )
    expect(build(false)).toEqual([error])
    expect(build(true)).toEqual([active, error])
    const resolve = createZjFacetResolver(all)
    const facets = buildZjFacetCounts(build(true), 'client', resolve)
    expect(facets.map((f) => [f.label, f.count])).toEqual([['Foo', 2]])
    expect(filterZjFacet(build(true), 'client', resolve(closed, 'client'), resolve)).toEqual([])
    expect(partitionZjConnections(build(true), statusOf).closed.length).toBe(0)
  })
})
