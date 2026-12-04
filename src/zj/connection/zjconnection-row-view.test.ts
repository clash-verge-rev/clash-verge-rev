// ZJ 定制：规则列上色用的类型判断
import { describe, expect, it, vi } from 'vitest'

vi.mock('@tauri-apps/api/core', () => ({ invoke: vi.fn() }))

const { getConnectionChainKind, getConnectionHostParts, getConnectionRuleKind } = await import(
  './zjconnection-row-view'
)

describe('getConnectionRuleKind', () => {
  it('maps mihomo rule names', () => {
    for (const r of ['Domain', 'DomainSuffix', 'DomainKeyword', 'DomainWildcard', 'DomainRegex', 'GeoSite', 'DOMAIN-SUFFIX'])
      expect(getConnectionRuleKind(r)).toBe('domain')
    for (const r of ['ProcessName', 'ProcessPath', 'ProcessNameRegex', 'ProcessPathRegex', 'PROCESS-NAME'])
      expect(getConnectionRuleKind(r)).toBe('process')
    for (const r of ['Match', 'GeoIP', 'IPCIDR', 'RuleSet', 'DstPort', '', undefined])
      expect(getConnectionRuleKind(r)).toBeNull()
  })
})

const conn = (host: string, ip = '', port = '443') =>
  ({ metadata: { host, destinationIP: ip, destinationPort: port } }) as unknown as IConnectionsItem

describe('host parts and chain kind', () => {
  it('bolds the registrable domain only', () => {
    expect(getConnectionHostParts(conn('44-courier.push.apple.com', '', '5223'))).toEqual({
      prefix: '44-courier.push.',
      core: 'apple.com',
      suffix: ':5223',
    })
    expect(getConnectionHostParts(conn('www.baidu.com.cn'))).toEqual({ prefix: 'www.', core: 'baidu.com.cn', suffix: ':443' })
    expect(getConnectionHostParts(conn('Apple.COM'))).toEqual({ prefix: '', core: 'Apple.COM', suffix: ':443' })
    expect(getConnectionHostParts(conn('', '17.1.2.3'))).toEqual({ prefix: '17.1.2.3', core: '', suffix: ':443' })
    expect(getConnectionHostParts(conn('1.2.3.4'))).toEqual({ prefix: '1.2.3.4', core: '', suffix: ':443' })
  })
  it('detects DIRECT / REJECT final hop', () => {
    expect(getConnectionChainKind(['DIRECT'])).toBe('direct')
    expect(getConnectionChainKind(['REJECT', 'AdBlock'])).toBe('reject')
    expect(getConnectionChainKind(['REJECT-DROP'])).toBe('reject')
    expect(getConnectionChainKind(['HK 01', 'Proxy'])).toBeNull()
    expect(getConnectionChainKind([])).toBeNull()
  })
})
