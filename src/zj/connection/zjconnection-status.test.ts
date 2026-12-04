// ZJ 定制：状态列判断
import { describe, expect, it, vi } from 'vitest'

vi.mock('tauri-plugin-mihomo-api', () => ({ MihomoWebSocket: {} }))
vi.mock('@tauri-apps/api/core', () => ({ invoke: vi.fn() }))

const { getZjConnStatus } = await import('./zjconnection-status')

describe('getZjConnStatus', () => {
  const active = new Set(['a1'])
  it('maps active / closed / rejected / log entries', () => {
    expect(getZjConnStatus('a1', 'direct', active).status).toBe('active')
    expect(getZjConnStatus('c1', null, active).status).toBe('closed')
    expect(getZjConnStatus('c2', 'reject', active).status).toBe('rejected')
    expect(getZjConnStatus('a1', 'reject', active).status).toBe('rejected')
    expect(getZjConnStatus('zjlog-reject-x-1', null, active).status).toBe('rejected')
    expect(getZjConnStatus('zjlog-error-x-1', null, active).status).toBe('error')
  })
})
