// ZJ 定制：从 mihomo 日志里认出 REJECT 请求
import { describe, expect, it, vi } from 'vitest'

vi.mock('tauri-plugin-mihomo-api', () => ({ MihomoWebSocket: {} }))
vi.mock('@tauri-apps/api/core', () => ({ invoke: vi.fn() }))

const { mergeRejectedIntoClosed, parseRejectLog } = await import('./use-zj-reject-log')

describe('parseRejectLog', () => {
  it('parses a rule-matched REJECT line', () => {
    const item = parseRejectLog(
      '[TCP] 198.18.0.1:52345(Safari, uid=501) --> ads.example.com:443 match DomainSuffix(example.com) using REJECT',
    )!
    expect(item.metadata).toMatchObject({
      network: 'tcp',
      host: 'ads.example.com',
      destinationPort: '443',
      sourceIP: '198.18.0.1',
      sourcePort: '52345',
      process: 'Safari',
    })
    expect(item).toMatchObject({ rule: 'DomainSuffix', rulePayload: 'example.com', chains: ['REJECT'] })
  })

  it('parses group chains, IPv6 and REJECT-DROP; ignores non-reject lines', () => {
    const item = parseRejectLog(
      '[UDP] 192.168.1.2:5000 --> [2001:db8::1]:53 match ProcessName(Foo) using 广告拦截[REJECT-DROP]',
    )!
    expect(item.chains).toEqual(['REJECT-DROP', '广告拦截'])
    expect(item.metadata).toMatchObject({ destinationIP: '2001:db8::1', host: '', destinationPort: '53', process: '' })
    expect(item.rule).toBe('ProcessName')
    expect(parseRejectLog('[TCP] 1.1.1.1:1 --> a.com:443 match Match using Proxy[HK]')).toBeNull()
    expect(parseRejectLog('[TCP] 1.1.1.1:1 --> a.com:443 match DomainSuffix(a.com) using DIRECT')).toBeNull()
    expect(parseRejectLog('[DNS] something else')).toBeNull()
    expect(parseRejectLog('[TCP] 1.1.1.1:1 --> 8.8.8.8:443 doesn\'t match any rule using REJECT')).toMatchObject({ rule: 'Match' })
  })

  it('merges without duplicating connections the snapshot already caught', () => {
    const a = parseRejectLog('[TCP] 1.1.1.1:10 --> a.com:443 match Domain(a.com) using REJECT', new Date(2000))!
    const b = parseRejectLog('[TCP] 1.1.1.1:11 --> b.com:443 match Domain(b.com) using REJECT', new Date(1000))!
    const caught = { ...a, id: 'real' }
    const merged = mergeRejectedIntoClosed([caught], [a, b])
    expect(merged.map((c) => c.id)).toEqual([b.id, 'real'])
    expect(mergeRejectedIntoClosed([caught], [])).toEqual([caught])
  })
})

describe('parseErrorLog', () => {
  it('parses dial errors with and without a matched rule, group names with spaces', async () => {
    const { parseErrorLog, getZjLogEntryInfo } = await import('./use-zj-reject-log')
    const a = parseErrorLog(
      '[TCP] dial 🚀 节点 选择 (match DomainSuffix/google.com) 198.18.0.1:5555(Google Chrome, uid=501) --> www.google.com:443 error: connect failed: i/o timeout',
    )!
    expect(a.message).toBe('connect failed: i/o timeout')
    expect(a.item.chains).toEqual(['🚀 节点 选择'])
    expect(a.item).toMatchObject({ rule: 'DomainSuffix', rulePayload: 'google.com' })
    expect(a.item.metadata).toMatchObject({
      host: 'www.google.com',
      destinationPort: '443',
      sourceIP: '198.18.0.1',
      sourcePort: '5555',
      process: 'Google Chrome',
    })
    expect(getZjLogEntryInfo(a.item.id)?.status).toBe('error')
    const b = parseErrorLog('[UDP] dial Proxy 10.0.0.2:53000 --> 1.1.1.1:443 error: dns resolve failed')!
    expect(b.item.metadata).toMatchObject({ destinationIP: '1.1.1.1', process: '' })
    expect(b.item.rule).toBe('')
    expect(parseErrorLog('[TCP] 1.1.1.1:1 --> a.com:443 match Match using Proxy')).toBeNull()
  })
})
