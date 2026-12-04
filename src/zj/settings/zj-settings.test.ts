// ZJ 定制：ZJ 设置存储的测试（读文件、旧 localStorage 迁移、防抖写回）
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

let fileText = ''
const invoke = vi.fn(async (cmd: string, args?: { content: string }) => {
  if (cmd === 'zj_read_settings') return fileText
  if (cmd === 'zj_write_settings') {
    fileText = args!.content
    return undefined
  }
  throw new Error(`unexpected ${cmd}`)
})
vi.mock('@tauri-apps/api/core', () => ({ invoke }))

const store = new Map<string, string>()
vi.stubGlobal('localStorage', {
  getItem: (k: string) => (store.has(k) ? store.get(k)! : null),
  setItem: (k: string, v: string) => store.set(k, v),
  removeItem: (k: string) => store.delete(k),
})

const {
  getZjSetting,
  initZjSettings,
  resetZjSettingsForTest,
  setZjSetting,
} = await import('./zj-settings')

describe('zj-settings', () => {
  beforeEach(() => {
    fileText = ''
    store.clear()
    invoke.mockClear()
    resetZjSettingsForTest()
  })
  afterEach(() => vi.useRealTimers())

  it('migrates old zj localStorage keys once, keeps official keys, then removes old keys', async () => {
    store.set('zjconnection-table-widths', '{"host":222}')
    store.set('zjconnections-setting', '{"layout":"list"}')
    store.set('zjrules-last-section', 'Apple')
    store.set('connection-table-widths', '{"host":111}') // 官方的键，不能动
    await initZjSettings()
    expect(getZjSetting('zjconnection.table.widths', {})).toEqual({ host: 222 })
    expect(getZjSetting('zjconnections.setting', null)).toEqual({ layout: 'list' })
    expect(getZjSetting('zjrules.lastGroup', '')).toBe('Apple')
    const saved = JSON.parse(fileText)
    expect(saved['zjconnection.table.widths']).toEqual({ host: 222 })
    expect(store.has('zjconnection-table-widths')).toBe(false)
    expect(store.has('zjrules-last-section')).toBe(false)
    expect(store.get('connection-table-widths')).toBe('{"host":111}')
  })

  it('file wins over localStorage and nothing is written when nothing changed', async () => {
    fileText = '{"zjconnection.table.order":["rule","host"]}'
    store.set('zjconnection-table-order', '["host"]')
    await initZjSettings()
    expect(getZjSetting('zjconnection.table.order', [])).toEqual(['rule', 'host'])
    // 其它键也没有旧值 → 只有 order 缺的情况才会补；这里 order 已有，不写文件
    expect(invoke.mock.calls.filter(([c]) => c === 'zj_write_settings')).toHaveLength(0)
  })

  it('debounces writes and keeps other keys', async () => {
    fileText = '{"a":1}'
    await initZjSettings()
    vi.useFakeTimers()
    setZjSetting('b', 2)
    setZjSetting('b', 3)
    await Promise.resolve()
    expect(invoke.mock.calls.filter(([c]) => c === 'zj_write_settings')).toHaveLength(0)
    await vi.advanceTimersByTimeAsync(500)
    const writes = invoke.mock.calls.filter(([c]) => c === 'zj_write_settings')
    expect(writes).toHaveLength(1)
    expect(JSON.parse(fileText)).toEqual({ a: 1, b: 3 })
  })

  it('persists sidebar width and hide-closed preference and restores them from our file', async () => {
    await initZjSettings()
    vi.useFakeTimers()
    setZjSetting('zjconnections.sidebar.width', 336)
    setZjSetting('zjconnections.hideClosed', true)
    setZjSetting('zjconnections.mergeSame', true)
    await Promise.resolve()
    await vi.advanceTimersByTimeAsync(500)
    expect(JSON.parse(fileText)).toMatchObject({
      'zjconnections.sidebar.width': 336,
      'zjconnections.hideClosed': true,
      'zjconnections.mergeSame': true,
    })
    resetZjSettingsForTest()
    await initZjSettings()
    expect(getZjSetting('zjconnections.sidebar.width', 224)).toBe(336)
    expect(getZjSetting('zjconnections.hideClosed', false)).toBe(true)
    expect(getZjSetting('zjconnections.mergeSame', false)).toBe(true)
    expect(store.size).toBe(0)
  })

  it('ignores a broken file and still works', async () => {
    fileText = 'not json'
    await initZjSettings()
    expect(getZjSetting('x', 'fallback')).toBe('fallback')
  })
})
