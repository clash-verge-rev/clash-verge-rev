// ZJ 定制：AND / OR / NOT 逻辑规则解析、翻译、校验、隐藏身份匹配与日志解析测试
import { describe, expect, it, vi } from 'vitest'

vi.mock('@tauri-apps/api/core', () => ({ invoke: vi.fn() }))
vi.mock('@/services/cmds', () => ({ enhanceProfiles: vi.fn() }))
vi.mock('tauri-plugin-mihomo-api', () => ({ MihomoWebSocket: {} }))

const {
  describeLogicValue,
  extractConnectionConditions,
  formatLogicValue,
  parseLogicValue,
  translateLogicToMihomo,
  validateLogicRuleValue,
} = await import('./zj-logic-rule')
const { parseZjRules, serializeZjRules, validateZjRule } = await import('./zjrules-doc')
const { connectionHidden, runtimeRuleIdentity } = await import('./zjhidden')
const { parseErrorLog, parseRejectLog } = await import('@/zj/hooks/use-zj-reject-log')

describe('zj-logic-rule', () => {
  it('parses, round-trips, and translates nested AND / OR / NOT with Surge process syntax', () => {
    const raw =
      '((PROCESS-NAME,/Applications/Google Chrome.app/),(NETWORK,udp),(OR,((DST-PORT,3478),(DST-PORT,19302))))'
    const parsed = parseLogicValue('AND', raw)
    expect(parsed.ok).toBe(true)
    if (!parsed.ok) return
    expect(formatLogicValue(parsed.children)).toBe(raw)

    const translated = translateLogicToMihomo('AND', raw)
    expect(translated).toEqual({
      ok: true,
      payload:
        '((PROCESS-PATH-REGEX,^/Applications/Google Chrome\\.app/),(NETWORK,udp),(OR,((DST-PORT,3478),(DST-PORT,19302))))',
    })

    const desc = describeLogicValue('AND', raw)
    expect(desc?.count).toBe(3)
    expect(desc?.summary).toContain('Google Chrome.app/')
    expect(desc?.summary).toContain('UDP')
    expect(validateZjRule('AND', raw, 'REJECT-DROP')).toBe('')
  })

  it('supports NOT with IP-CIDR6 no-resolve nesting', () => {
    const raw = '((NOT,((PROCESS-NAME,easytier*))),(IP-CIDR6,::/0,no-resolve))'
    expect(validateLogicRuleValue('AND', raw)).toBe('')
    expect(translateLogicToMihomo('AND', raw)).toEqual({
      ok: true,
      payload: '((NOT,((PROCESS-NAME-REGEX,^easytier.*$))),(IP-CIDR6,::/0,no-resolve))',
    })
  })

  it('rejects malformed logic expressions', () => {
    expect(validateLogicRuleValue('NOT', '((DOMAIN,a.com),(DOMAIN,b.com))')).not.toBe('')
    expect(validateLogicRuleValue('AND', '()')).not.toBe('')
    expect(validateLogicRuleValue('AND', '(DOMAIN,a.com)')).not.toBe('')
    expect(validateLogicRuleValue('AND', '((DOMAIN,a.com,no-resolve),(NETWORK,udp))')).not.toBe('')
    expect(validateLogicRuleValue('AND', '((NETWORK,icmp),(DST-PORT,443))')).not.toBe('')
    expect(validateLogicRuleValue('AND', '((DST-PORT,abc))')).not.toBe('')
    expect(validateLogicRuleValue('AND', '((IP-CIDR,999.1.1.1/32))')).not.toBe('')
  })

  it('matches hidden logic rules against runtime Mihomo translated payload', () => {
    const yaml = `hidden:
  - type: AND
    value: '((PROCESS-NAME,/Applications/Google Chrome.app/),(NETWORK,udp))'
groups:
  - name: WebRTC
    rules:
      - type: AND
        value: '((PROCESS-NAME,/Applications/Google Chrome.app/),(NETWORK,udp))'
        policy: REJECT-DROP
`
    const state = parseZjRules(yaml)
    expect(serializeZjRules(state)).toContain('((PROCESS-NAME,/Applications/Google Chrome.app/),(NETWORK,udp))')
    expect(runtimeRuleIdentity(state.model.groups[0].rules[0])).toEqual({
      type: 'and',
      value: '((PROCESS-PATH-REGEX,^/Applications/Google Chrome\\.app/),(NETWORK,udp))',
    })

    const runtimeConn: IConnectionsItem = {
      id: 'c1',
      rule: 'AND',
      rulePayload: '((PROCESS-PATH-REGEX,^/Applications/Google Chrome\\.app/),(NETWORK,udp))',
      chains: ['REJECT-DROP'],
      upload: 0,
      download: 0,
      start: '',
      metadata: {
        network: 'udp',
        type: 'TUN',
        host: 'ipleak.net',
        sourceIP: '198.18.0.1',
        sourcePort: '51234',
        destinationPort: '3478',
        destinationIP: '1.2.3.4',
        process: 'Google Chrome',
        processPath: '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
      },
    }
    expect(connectionHidden(state.model, runtimeConn)).toBe(true)

    const options = extractConnectionConditions(runtimeConn)
    expect(options.map((o) => o.key)).toEqual(['process', 'host', 'network', 'dstPort', 'inType'])
  })

  it('parses Mihomo reject and dial error logs for AND rules', () => {
    const rej = parseRejectLog(
      '[UDP] 198.18.0.1:51234(Google Chrome, uid=501) --> ipleak.net:3478 match AND(((PROCESS-PATH-REGEX,^/Applications/Google Chrome\\.app/),(NETWORK,udp))) using REJECT-DROP',
    )!
    expect(rej.rule).toBe('AND')
    expect(rej.rulePayload).toBe('((PROCESS-PATH-REGEX,^/Applications/Google Chrome\\.app/),(NETWORK,udp))')
    expect(rej.chains).toEqual(['REJECT-DROP'])

    const err = parseErrorLog(
      '[UDP] dial Melody (match AND/((PROCESS-PATH-REGEX,^/Applications/Google Chrome\\.app/),(NETWORK,udp))) 198.18.0.1:51234(Google Chrome) --> ipleak.net:3478 error: timeout',
    )!
    expect(err.item.rule).toBe('AND')
    expect(err.item.rulePayload).toBe('((PROCESS-PATH-REGEX,^/Applications/Google Chrome\\.app/),(NETWORK,udp))')
  })
})
