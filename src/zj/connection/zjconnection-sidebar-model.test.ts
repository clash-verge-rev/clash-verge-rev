// ZJ 定制：客户端/主机名分面身份、计数、筛选组合和无记录选择。
import { describe, expect, it } from 'vitest'

import { filterZjConnections, partitionZjConnections } from './zjconnection-filter'
import {
  buildZjFacetCounts,
  countZjSidebarEntities,
  createZjFacetResolver,
  extractMacAppBundle,
  filterZjFacet,
  normalizeZjFacetHost,
  reconcileZjFacetSelection,
  transitionZjClientGroupingSelection,
} from './zjconnection-sidebar-model'
import type { ZjConnStatus } from './zjconnection-status'

const row = (id: string, metadata: Partial<IConnectionsItem['metadata']> = {}, rule = 'Match'): IConnectionsItem => ({
  id, rule, rulePayload: '', chains: ['DIRECT'], upload: 0, download: 0, start: '',
  metadata: { network: 'tcp', host: '', type: '', sourceIP: '', sourcePort: '1000', destinationPort: '443', ...metadata },
})

describe('ZJ sidebar hostname identity', () => {
  it('normalizes case, trailing dots and ports, without merging subdomains', () => {
    const rows = [
      row('1', { host: 'API.Apple.COM.', destinationPort: '443' }),
      row('2', { host: 'api.apple.com', destinationPort: '5223' }),
      row('3', { host: 'www.apple.com' }),
      row('4', { host: 'apple.com' }),
    ]
    const resolve = createZjFacetResolver(rows)
    expect(resolve(rows[0], 'host').key).toBe(resolve(rows[1], 'host').key)
    expect(filterZjFacet(rows, 'host', resolve(rows[0], 'host'), resolve).map((c) => c.id)).toEqual(['1', '2'])
    expect(buildZjFacetCounts(rows, 'host', resolve).map((f) => [f.label, f.count])).toEqual([
      ['api.apple.com', 2], ['apple.com', 1], ['www.apple.com', 1],
    ])
    expect(normalizeZjFacetHost('Example.com:8443')).toBe('example.com')
    expect(normalizeZjFacetHost('[2001:DB8::1]:443')).toBe('2001:db8::1')
    expect(normalizeZjFacetHost('2001:DB8::1')).toBe('2001:db8::1')
  })
  it('uses target IP then remoteDestination, and retains unknown entries', () => {
    const rows = [row('1', { destinationIP: '1.1.1.1' }), row('2', { remoteDestination: '[::1]:5223' }), row('3')]
    const resolve = createZjFacetResolver(rows)
    expect(resolve(rows[0], 'host')).toMatchObject({ label: '1.1.1.1', kind: 'ip' })
    expect(resolve(rows[1], 'host')).toMatchObject({ label: '::1', kind: 'ip' })
    expect(resolve(rows[2], 'host')).toMatchObject({ label: '未知主机名', kind: 'unknownHost' })
    expect(buildZjFacetCounts(rows, 'host', resolve)).toHaveLength(3)
    expect(filterZjFacet(rows, 'host', null, resolve)).toBe(rows)
  })
})

describe('ZJ sidebar client identity', () => {
  it('groups by full process path, and joins log name-only entries when path is unambiguous', () => {
    const rows = [
      row('1', { process: 'Google Chrome', processPath: '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome' }),
      row('2', { process: 'Google Chrome' }), // recovered log entry, no path
      row('3', { process: 'Safari', processPath: '/Applications/Safari.app/Contents/MacOS/Safari' }),
    ]
    const resolve = createZjFacetResolver(rows)
    expect(resolve(rows[0], 'client').key).toBe(resolve(rows[1], 'client').key)
    expect(filterZjFacet(rows, 'client', resolve(rows[0], 'client'), resolve).map((r) => r.id)).toEqual(['1', '2'])
    expect(buildZjFacetCounts(rows, 'client', resolve).map((f) => [f.label, f.count])).toEqual([['Google Chrome', 2], ['Safari', 1]])
    expect(resolve(rows[0], 'client').detail).toContain('/Applications/')
  })
  it('never mixes two same-named paths, and leaves ambiguous name-only logs separate', () => {
    const rows = [
      row('1', { process: 'Foo', processPath: '/Applications/One/Foo' }),
      row('2', { process: 'Foo', processPath: '/Applications/Two/Foo' }),
      row('3', { process: 'Foo' }),
    ]
    const resolve = createZjFacetResolver(rows)
    expect(new Set(rows.map((r) => resolve(r, 'client').key)).size).toBe(3)
    expect(filterZjFacet(rows, 'client', resolve(rows[0], 'client'), resolve)).toEqual([rows[0]])
    expect(resolve(rows[2], 'client').detail).toContain('无法区分')
  })
  it('uses path basename if name missing; source IP when no process; unknown when neither', () => {
    const rows = [row('p', { processPath: '/usr/bin/curl' }), row('s', { sourceIP: '192.168.1.2' }), row('u')]
    const resolve = createZjFacetResolver(rows)
    expect(resolve(rows[0], 'client')).toMatchObject({ label: 'curl', kind: 'process' })
    expect(resolve(rows[1], 'client')).toMatchObject({ label: '192.168.1.2', kind: 'source' })
    expect(resolve(rows[2], 'client')).toMatchObject({ label: '未知客户端', kind: 'unknownClient' })
    expect(filterZjFacet(rows, 'client', null, resolve)).toBe(rows)
  })
  it('preserves process name/path case sensitivity', () => {
    const rows = [row('1', { process: 'foo' }), row('2', { process: 'Foo' })]
    const resolve = createZjFacetResolver(rows)
    expect(buildZjFacetCounts(rows, 'client', resolve)).toHaveLength(2)
  })
  it('merges macOS .app bundle and nested helpers when groupByApp is enabled', () => {
    const chromeMain = '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome'
    const chromeHelper = '/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Versions/130/Helpers/Google Chrome Helper (Renderer).app/Contents/MacOS/Google Chrome Helper (Renderer)'
    const clashSidecar = '/Applications/Clash Verge.app/Contents/MacOS/verge-mihomo'
    const rows = [
      row('1', { process: 'Google Chrome', processPath: chromeMain }),
      row('2', { process: 'Google Chrome Helper (Renderer)', processPath: chromeHelper }),
      row('3', { process: 'Google Chrome Helper (Renderer)' }), // log-only entry
      row('4', { process: 'verge-mihomo', processPath: clashSidecar }),
      row('5', { process: 'curl', processPath: '/usr/bin/curl' }),
    ]
    expect(extractMacAppBundle(chromeHelper)).toEqual({
      bundlePath: '/Applications/Google Chrome.app',
      appName: 'Google Chrome',
    })
    expect(extractMacAppBundle('/usr/bin/curl')).toBeNull()

    const splitResolve = createZjFacetResolver(rows, { groupByApp: false })
    expect(buildZjFacetCounts(rows, 'client', splitResolve).map((f) => [f.label, f.count])).toEqual([
      ['curl', 1],
      ['Google Chrome', 1],
      ['Google Chrome Helper (Renderer)', 2],
      ['verge-mihomo', 1],
    ])

    const appResolve = createZjFacetResolver(rows, { groupByApp: true })
    const appFacets = buildZjFacetCounts(rows, 'client', appResolve)
    expect(appFacets.map((f) => [f.label, f.count])).toEqual([
      ['Clash Verge', 1],
      ['curl', 1],
      ['Google Chrome', 3],
    ])
    expect(appFacets.find((f) => f.label === 'Google Chrome')?.detail).toContain('含 2 个进程')
    expect(appFacets.find((f) => f.label === 'Clash Verge')?.detail).toBe('/Applications/Clash Verge.app（verge-mihomo）')
    expect(filterZjFacet(rows, 'client', appFacets.find((f) => f.label === 'Google Chrome')!, appResolve).map((r) => r.id)).toEqual(['1', '2', '3'])

    // Selection transition: split helper -> app merges smoothly; multi-process app -> split resets to all; single-process app -> split keeps process
    expect(transitionZjClientGroupingSelection(splitResolve(rows[1], 'client'), true, rows)?.key).toBe('app-bundle:/Applications/Google Chrome.app')
    expect(transitionZjClientGroupingSelection(appResolve(rows[0], 'client'), false, rows)).toBeNull()
    expect(transitionZjClientGroupingSelection(appResolve(rows[3], 'client'), false, rows)?.key).toBe(`process-path:${clashSidecar}`)
    expect(transitionZjClientGroupingSelection(splitResolve(rows[4], 'client'), true, rows)?.key).toBe('process-path:/usr/bin/curl')
  })
})

describe('ZJ sidebar counts and composition', () => {
  const rows = [
    row('active', { host: 'a.com', process: 'A', network: 'tcp' }),
    row('closed', { host: 'b.com', process: 'B', network: 'udp' }),
    row('rejected', { host: 'a.com', process: 'A', network: 'tcp' }, 'Domain'),
    row('error', { host: 'a.com', process: 'B', network: 'tcp' }),
  ]
  const statusOf = (c: IConnectionsItem) => ({ status: c.id as ZjConnStatus })
  it('marks a facet only when every row behind it is closed', () => {
    const closedRows = [row('a1', { process: 'A' }), row('a2', { process: 'A' }), row('b1', { process: 'B' })]
    const resolve = createZjFacetResolver(closedRows)
    const facets = buildZjFacetCounts(closedRows, 'client', resolve, (c) => c.id !== 'a1')
    expect(facets.find((f) => f.label === 'A')).toMatchObject({ count: 2, allClosed: false })
    expect(facets.find((f) => f.label === 'B')).toMatchObject({ count: 1, allClosed: true })
    expect(buildZjFacetCounts(closedRows, 'client', resolve).every((f) => f.allClosed === false)).toBe(true)
  })
  it('marks a facet allHidden only when every row behind it is hidden', () => {
    const hiddenRows = [
      row('a1', { process: 'A', host: 'a.com' }),
      row('a2', { process: 'A', host: 'b.com' }),
      row('b1', { process: 'B', host: 'b.com' }),
    ]
    const resolve = createZjFacetResolver(hiddenRows)
    const clientFacets = buildZjFacetCounts(hiddenRows, 'client', resolve, () => false, (c) => c.id !== 'a1')
    expect(clientFacets.find((f) => f.label === 'A')).toMatchObject({ count: 2, allHidden: false })
    expect(clientFacets.find((f) => f.label === 'B')).toMatchObject({ count: 1, allHidden: true })
    const hostFacets = buildZjFacetCounts(hiddenRows, 'host', resolve, () => false, (c) => c.id !== 'a1')
    expect(hostFacets.find((f) => f.label === 'a.com')).toMatchObject({ count: 1, allHidden: false })
    expect(hostFacets.find((f) => f.label === 'b.com')).toMatchObject({ count: 2, allHidden: true })
    expect(buildZjFacetCounts(hiddenRows, 'client', resolve).every((f) => f.allHidden === false)).toBe(true)
  })
  it('builds facets before its own filter, with deduped counts', () => {
    const resolve = createZjFacetResolver(rows)
    const facets = buildZjFacetCounts([...rows, rows[0]], 'client', resolve)
    expect(facets.map((f) => [f.label, f.count])).toEqual([['A', 2], ['B', 2]])
    const selected = facets[0]
    const scoped = partitionZjConnections(filterZjFacet(rows, 'client', selected, resolve), statusOf)
    expect(scoped.all.map((c) => c.id)).toEqual(['active', 'rejected'])
    expect(scoped.active).toHaveLength(1)
    expect(scoped.closed).toHaveLength(0)
    // The sidebar still offers B; changing selection must not destroy the candidate set.
    expect(facets).toHaveLength(2)
    expect(filterZjFacet(rows, 'client', null, resolve)).toEqual(rows)
  })
  it('composes Match, TCP/UDP, search and category without changing the input collection', () => {
    const resolve = createZjFacetResolver(rows)
    const base = partitionZjConnections(filterZjConnections(rows, { onlyMatch: true, network: 'tcp', search: (text) => text.includes('a.com') }), statusOf)
    expect(base.all.map((c) => c.id)).toEqual(['active', 'error'])
    expect(buildZjFacetCounts(base.all, 'client', resolve).map((f) => [f.label, f.count])).toEqual([['A', 1], ['B', 1]])
    expect(buildZjFacetCounts(base.active, 'client', resolve)).toHaveLength(1)
    expect(filterZjFacet(base.all, 'client', resolve(rows[3], 'client'), resolve)).toEqual([rows[3]])
    expect(rows).toHaveLength(4)
  })
  it('hidden/history-cleared rows excluded upstream cannot leak into sidebar counts', () => {
    const resolve = createZjFacetResolver(rows)
    const candidates = rows.filter((c) => c.id === 'active')
    const facets = buildZjFacetCounts(candidates, 'host', resolve)
    expect(facets).toHaveLength(1)
    expect(facets[0]).toMatchObject({ label: 'a.com', count: 1 })
    expect(filterZjFacet(candidates, 'host', resolve(rows[1], 'host'), resolve)).toHaveLength(0)
  })
  it('keeps vanished selection so it can show 0, and upgrades name-only selection only unambiguously', () => {
    const resolve = createZjFacetResolver(rows)
    const selected = resolve(rows[0], 'client')
    expect(reconcileZjFacetSelection(selected, [])).toBe(selected)
    const pathRows = [row('1', { process: 'A', processPath: '/Apps/A' })]
    const pathFacets = buildZjFacetCounts(pathRows, 'client', createZjFacetResolver(pathRows))
    expect(reconcileZjFacetSelection(selected, pathFacets)?.key).toBe('process-path:/Apps/A')
    const ambiguousRows = [...pathRows, row('2', { process: 'A', processPath: '/Other/A' })]
    expect(reconcileZjFacetSelection(selected, buildZjFacetCounts(ambiguousRows, 'client', createZjFacetResolver(ambiguousRows)))).toBe(selected)
    expect(reconcileZjFacetSelection(null, pathFacets)).toBeNull()
  })
})


describe('ZJ All badge counts entities, never connections or local-search rows', () => {
  const rows = [
    row('1', { host: 'a.com', process: 'A' }),
    row('2', { host: 'A.COM:443', process: 'A' }),
    row('3', { host: 'b.com', process: 'B' }),
  ]
  it('uses the same deduped keys as each sidebar mode; individual counts remain connection counts', () => {
    const resolve = createZjFacetResolver(rows)
    for (const mode of ['client', 'host'] as const) {
      const facets = buildZjFacetCounts([...rows, rows[0]], mode, resolve)
      expect(countZjSidebarEntities(facets)).toBe(2)
      expect(facets.map((f) => f.count).sort()).toEqual([1, 2])
      expect(countZjSidebarEntities([...facets, facets[0], { ...facets[0], key: 'vanished-selection', count: 0 }])).toBe(2)
    }
    expect(countZjSidebarEntities([])).toBe(0)
  })
  it('uses candidate-category filters, not the selected facet or sidebar-local search', () => {
    const resolve = createZjFacetResolver(rows)
    const facets = buildZjFacetCounts(rows, 'client', resolve)
    expect(filterZjFacet(rows, 'client', facets[0], resolve)).toHaveLength(2)
    expect(facets.filter((f) => f.label.includes('B'))).toHaveLength(1) // UI-local search only changes rendered rows.
    expect(countZjSidebarEntities(facets)).toBe(2)
    expect(countZjSidebarEntities(buildZjFacetCounts(rows.slice(0, 2), 'client', resolve))).toBe(1)
    expect(countZjSidebarEntities(buildZjFacetCounts([], 'host', resolve))).toBe(0)
  })
  it('counts source/IP/unknown buckets consistently with the actual entity list', () => {
    const fallback = [row('a', { sourceIP: '192.168.1.1', destinationIP: '1.1.1.1' }), row('b'), row('c')]
    const resolve = createZjFacetResolver(fallback)
    for (const mode of ['client', 'host'] as const) expect(countZjSidebarEntities(buildZjFacetCounts(fallback, mode, resolve))).toBe(2)
  })
})
