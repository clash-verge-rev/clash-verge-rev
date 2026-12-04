import { describe, expect, it, vi } from 'vitest'

import { filterZjConnections, partitionZjConnections } from './zjconnection-filter'
import { canDisconnectZjConnection, getZjMerge, getZjMergeCount, mergeZjConnections, zjConnectionMergeKey, zjMergeDescription, ZJ_MERGE_DEFAULT } from './zjconnection-merge'
import { getConnectionSource } from './zjconnection-row-view'
import { ZjConnectionSequence } from './zjconnection-session'
import type { ZjConnStatus, ZjStatusOf } from './zjconnection-status'

const row = (id: string, sourcePort = '1000'): IConnectionsItem => ({
  id, start: '2026-11-15T00:00:00Z', upload: 5, download: 10, curUpload: 2, curDownload: 3,
  chains: ['DIRECT', '主策略'], rule: 'DomainSuffix', rulePayload: 'example.com',
  metadata: { host: 'api.example.com', sourceIP: '127.0.0.1', sourcePort, destinationIP: '1.2.3.4', destinationPort: '443', network: 'tcp', type: 'TUN', process: 'curl', processPath: '/usr/bin/curl' },
})
const active: ZjStatusOf = () => ({ status: 'active' })
const seq = (id: string) => Number(id.replace(/\D/g, '')) || 1
const group = (rows: IConnectionsItem[], statusOf = active) => mergeZjConnections(rows, true, statusOf, seq)
const key = (r: IConnectionsItem) => zjConnectionMergeKey(r, active(r))

describe('ZJ connection merge identity', () => {
  it('normalizes host/network/type and excludes ephemeral source port, UUID, time and traffic', () => {
    const a = row('1')
    const b = { ...row('2', '9999'), start: '2026-11-15T01:00:00Z', upload: 777 }
    b.metadata = { ...b.metadata, host: 'API.EXAMPLE.COM.:443', network: 'TCP', type: 'tun' }
    expect(key(a)).toBe(key(b))
    expect(key({ ...a, metadata: { ...a.metadata, destinationPort: 443 as unknown as string } })).toBe(key(a))
    expect(key({ ...a, metadata: { ...a.metadata, destinationPort: 8443 as unknown as string } })).not.toBe(key(a))
    expect(group([a, b])).toHaveLength(1)
  })
  it.each([
    ['host', 'other.example.com'], ['processPath', '/opt/other/curl'], ['process', 'OtherName'],
    ['processPath', '/usr/bin/curl '], ['sourceIP', '192.168.1.2'], ['destinationIP', '5.6.7.8'], ['destinationPort', '8443'],
    ['network', 'udp'], ['type', 'HTTP'], ['remoteDestination', 'remote.example.com'],
  ])('does not combine changed metadata %s', (field, value) => {
    const a = row('1'), b = row('2')
    Object.assign(b.metadata, { [field]: value })
    expect(key(a)).not.toBe(key(b))
    expect(group([a, b])).toHaveLength(2)
  })
  it('keeps full ordered chain/group identity, actual rule type AND payload, and embedded host port', () => {
    const base = row('1')
    for (const changed of [
      { ...row('2'), chains: ['DIRECT', '另一策略'] },
      { ...row('2'), chains: ['主策略', 'DIRECT'] },
      { ...row('2'), rule: 'Domain' },
      { ...row('2'), rulePayload: 'other.com' },
      { ...row('2'), metadata: { ...base.metadata, host: 'api.example.com:8443' } },
      { ...row('2'), policy: 'ExplicitPolicy' },
    ]) expect(group([base, changed])).toHaveLength(2)
    expect(key({ ...base, rule: 'DOMAIN-SUFFIX' })).toBe(key(base))
  })
  it('does not confuse unknown with known host/IP/path/source/rule metadata', () => {
    for (const field of ['host', 'processPath', 'sourceIP', 'destinationIP', 'process']) {
      const a = row('1'), b = row('2')
      Object.assign(b.metadata, { [field]: undefined })
      expect(group([a, b])).toHaveLength(2)
    }
    expect(group([row('1'), { ...row('2'), rulePayload: undefined as unknown as string }])).toHaveLength(2)
    const nameOnlyA = row('1'), nameOnlyB = row('2')
    delete nameOnlyA.metadata.processPath
    delete nameOnlyB.metadata.processPath
    expect(group([nameOnlyA, nameOnlyB])).toHaveLength(1)
    nameOnlyB.metadata.process = 'wget'
    expect(group([nameOnlyA, nameOnlyB])).toHaveLength(2)
  })
  it('partitions status and error reason, while an error mentioning ephemeral source port can still merge', () => {
    const rows = [row('1'), row('2'), row('3'), row('4')]
    const states: ZjConnStatus[] = ['active', 'closed', 'rejected', 'error']
    const statusOf: ZjStatusOf = (r) => ({ status: states[seq(r.id) - 1] })
    expect(group(rows, statusOf)).toHaveLength(4)
    expect(group([row('1'), row('2')], (r) => ({ status: 'error', message: r.id === '1' ? 'timeout' : 'refused' }))).toHaveLength(2)
    expect(group([row('1', '1000'), row('2', '2000')], (r) => ({ status: 'error', message: `dial ${r.metadata.sourceIP}:${r.metadata.sourcePort}: timeout` }))).toHaveLength(1)
  })
  it('respects extra inbound/UID/special policy metadata when core supplies it', () => {
    for (const field of ['inboundName', 'inboundPort', 'inboundUser', 'uid', 'specialProxy', 'specialRules', 'dscp']) {
      const a = row('1'), b = row('2')
      Object.assign(b.metadata, { [field]: 'different' })
      expect(group([a, b])).toHaveLength(2)
    }
  })
})

describe('ZJ presentation-only merge, counters, restoration and action safety', () => {
  it('is off by default; off restores exact original objects, UUIDs and stable sequence numbers', () => {
    expect(ZJ_MERGE_DEFAULT).toBe(false)
    const rows = [row('a'), { ...row('b'), start: '2026-11-15T01:00:00Z' }]
    const sequence = new ZjConnectionSequence()
    sequence.assign(rows)
    const before = rows.map((r) => [r.id, sequence.get(r.id)])
    mergeZjConnections(rows, true, active, sequence.get)
    const restored = mergeZjConnections(rows, false, active, sequence.get)
    expect(restored).toBe(rows)
    expect(restored.map((r) => [r.id, sequence.get(r.id)])).toEqual(before)
    expect(restored.map(getZjMergeCount)).toEqual([1, 1])
  })
  it('chooses minimum sequence representative, newest start and additive totals; no mutation; source port matches the representative detail record', () => {
    const a = row('1'), b = { ...row('2', '9999'), upload: 7, curUpload: 5, start: '2026-11-15T02:00:00Z' }
    const rows = [b, a]
    const before = JSON.stringify(rows)
    const [merged] = group(rows)
    expect(merged.id).toBe('1')
    expect(getZjMerge(merged)?.sequence).toBe(1)
    expect(getZjMerge(merged)?.representative).toBe(a)
    expect(getZjMergeCount(merged)).toBe(2)
    expect(merged.start).toBe(b.start)
    expect([merged.upload, merged.download, merged.curUpload, merged.curDownload]).toEqual([12, 20, 7, 6])
    expect(merged.metadata.sourcePort).toBe('1000')
    expect(merged.metadata.sourcePort).toBe(getZjMerge(merged)?.representative.metadata.sourcePort)
    expect(getConnectionSource(merged)).toBe('127.0.0.1:1000')
    expect(getConnectionSource(merged)).toBe(getConnectionSource(getZjMerge(merged)!.representative))
    expect(zjMergeDescription(merged)).toContain('源地址显示代表连接的 IP:端口')
    expect(zjMergeDescription(merged)).not.toContain('不展示单一端口')
    expect(JSON.stringify(rows)).toBe(before)
    expect(group([a, b])[0].id).toBe(merged.id) // unaffected by sort direction
    expect(canDisconnectZjConnection(merged)).toBe(false)
    expect(canDisconnectZjConnection(a)).toBe(true)
  })
  it('filters individuals first, counts only visible members; category/sidebar inputs remain untouched', () => {
    const rows = [row('1'), row('2'), { ...row('3'), rule: 'Match', rulePayload: '' }]
    const filtered = filterZjConnections(rows, { onlyMatch: true, network: 'all' })
    expect(group(filtered).map(getZjMergeCount)).toEqual([1])
    expect(group(rows.filter((r) => r.id !== '1')).map(getZjMergeCount)).toEqual([1, 1])
    expect(partitionZjConnections(rows, active).active).toHaveLength(3)
    expect(group(rows).reduce((sum, r) => sum + getZjMergeCount(r), 0)).toBe(3)
  })
  it('has unique virtual row IDs; fresh calculations never cache stale membership/counts/traffic', () => {
    const a = row('1'), b = row('2'), c = { ...row('3'), rule: 'Match' }
    const groups = group([a, b, c, a])
    expect(new Set(groups.map((r) => r.id)).size).toBe(groups.length)
    expect(groups.reduce((total, r) => total + getZjMergeCount(r), 0)).toBe(3)
    const [updated] = group([a, { ...b, upload: 100 }])
    expect(updated.upload).toBe(105)
    expect(getZjMergeCount(group([a])[0])).toBe(1)
    expect(group([a])[0]).toBe(a)
    const numeric = [group(Array.from({ length: 10 }, (_, i) => row(String(i + 1))))[0], group([row('11'), row('12')])[0]]
    expect(numeric.sort((l, r) => getZjMergeCount(l) - getZjMergeCount(r)).map(getZjMergeCount)).toEqual([2, 10])
  })
  it('does one identity/status/sequence pass, retaining all underlying member references', () => {
    const rows = Array.from({ length: 1000 }, (_, i) => row(String(i + 1), String(1000 + i)))
    const status = vi.fn(active), sequence = vi.fn(seq)
    const [merged] = mergeZjConnections(rows, true, status, sequence)
    expect(status).toHaveBeenCalledTimes(1000)
    expect(sequence).toHaveBeenCalledTimes(1000)
    expect(getZjMerge(merged)?.members).toEqual(rows)
    expect(getZjMerge(merged)?.members[0]).toBe(rows[0])
  })
})
