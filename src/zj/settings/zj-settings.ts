// ZJ 定制：ZJ 页面自己的设置存储（profiles/zj-settings.json），不用 localStorage、不碰官方的键。
// - 第一次用到时从文件读一次，之后读内存；改动后稍等一下再整份写回文件（防抖）。
// - 一次性迁移：文件里没有某个设置、而旧版本存在 localStorage 里有，就搬过来，搬完删掉旧的 zj 键。
// eslint-disable-next-line no-restricted-imports -- ZJ 自有命令没有生成到 bindings 里，直接调用
import { invoke } from '@tauri-apps/api/core'
import { useCallback, useSyncExternalStore } from 'react'

export type ZjSettings = Record<string, unknown>

/** 设置键 → 旧版本 localStorage 里的键（只有 ZJ 自己的键）；raw 表示旧值是纯文本不是 JSON */
export const ZJ_LEGACY_LOCAL_KEYS: Record<string, { keys: string[]; raw?: boolean }> = {
  'zjconnections.setting': { keys: ['zjconnections-setting'] },
  'zjconnection.table.widths': { keys: ['zjconnection-table-widths'] },
  'zjconnection.table.visibility': { keys: ['zjconnection-table-visibility'] },
  'zjconnection.table.order': { keys: ['zjconnection-table-order'] },
  'zjrules.lastGroup': {
    keys: ['zjrules-last-group', 'zjrules-last-section'],
    raw: true,
  },
}

const WRITE_DELAY_MS = 400

let cache: ZjSettings | null = null
/** 文件已经读过（成功或失败都算） */
let loaded = false
let loading: Promise<void> | null = null
let writeTimer: ReturnType<typeof setTimeout> | null = null
const listeners = new Set<() => void>()

const notify = () => listeners.forEach((listener) => listener())

const parseFile = (text: string): ZjSettings => {
  if (!text.trim()) return {}
  try {
    const value = JSON.parse(text)
    return value && typeof value === 'object' && !Array.isArray(value) ? value : {}
  } catch (err) {
    console.warn('[ZJ] zj-settings.json 格式有误，已忽略', err)
    return {}
  }
}

const readLegacy = (key: string): { found: boolean; value?: unknown } => {
  const legacy = ZJ_LEGACY_LOCAL_KEYS[key]
  if (!legacy) return { found: false }
  try {
    for (const localKey of legacy.keys) {
      const text = localStorage.getItem(localKey)
      if (text === null) continue
      if (legacy.raw) return { found: true, value: text }
      try {
        return { found: true, value: JSON.parse(text) }
      } catch {
        // 旧值坏了就跳过
      }
    }
  } catch {
    // localStorage 不可用
  }
  return { found: false }
}

const removeLegacy = () => {
  try {
    for (const { keys } of Object.values(ZJ_LEGACY_LOCAL_KEYS)) {
      for (const key of keys) localStorage.removeItem(key)
    }
  } catch {
    // 忽略
  }
}

/** 文件里缺的设置从旧 localStorage 补上；返回是否有补 */
export const migrateLegacySettings = (settings: ZjSettings) => {
  let changed = false
  for (const key of Object.keys(ZJ_LEGACY_LOCAL_KEYS)) {
    if (key in settings) continue
    const legacy = readLegacy(key)
    if (legacy.found) {
      settings[key] = legacy.value
      changed = true
    }
  }
  return changed
}

const writeNow = async () => {
  if (writeTimer) {
    clearTimeout(writeTimer)
    writeTimer = null
  }
  if (!cache) return
  await invoke('zj_write_settings', { content: JSON.stringify(cache) })
}

const scheduleWrite = () => {
  if (writeTimer) clearTimeout(writeTimer)
  writeTimer = setTimeout(() => {
    writeNow().catch((err) => console.warn('[ZJ] 保存 zj-settings.json 失败', err))
  }, WRITE_DELAY_MS)
}

/** 读一次文件（多次调用只读一次）；读失败时用空设置，不影响页面使用 */
export const initZjSettings = () => {
  if (loaded) return Promise.resolve()
  loading ??= (async () => {
    let settings: ZjSettings = {}
    let readOk = true
    try {
      settings = parseFile(await invoke<string>('zj_read_settings'))
    } catch (err) {
      readOk = false
      console.warn('[ZJ] 读取 zj-settings.json 失败', err)
    }
    // 读文件期间页面可能已经改过设置，以页面的为准
    const pending = cache ?? {}
    const migrated = migrateLegacySettings(settings)
    cache = { ...settings, ...pending }
    loaded = true
    notify()
    if (readOk && (migrated || Object.keys(pending).length > 0)) {
      try {
        await writeNow()
        if (migrated) removeLegacy()
      } catch (err) {
        console.warn('[ZJ] 保存 zj-settings.json 失败', err)
      }
    }
  })()
  return loading
}

export const getZjSetting = <T>(key: string, fallback: T): T =>
  cache && key in cache ? (cache[key] as T) : fallback

export const setZjSetting = <T>(key: string, value: T) => {
  const current = cache ?? {}
  if (Object.is(current[key], value)) return
  cache = { ...current, [key]: value }
  notify()
  // 还没读完文件时先记在内存里，读完后合并再写
  void initZjSettings().then(scheduleWrite)
}

const subscribe = (listener: () => void) => {
  listeners.add(listener)
  void initZjSettings()
  return () => {
    listeners.delete(listener)
  }
}

/**
 * 像 useState 一样用：[值, 设置函数]。设置函数也接受 (旧值) => 新值。
 * fallback 请传模块级常量（每次渲染都是同一个对象），validate 用来挡掉格式不对的旧值。
 */
export const useZjSetting = <T>(
  key: string,
  fallback: T,
  validate?: (value: unknown) => value is T,
) => {
  const raw = useSyncExternalStore(
    subscribe,
    () => getZjSetting<unknown>(key, fallback),
    () => fallback,
  )
  const value = validate && raw !== fallback && !validate(raw) ? fallback : (raw as T)
  const setValue = useCallback(
    (next: T | ((prev: T) => T)) => {
      const prevRaw = getZjSetting<unknown>(key, fallback)
      const prev = validate && !validate(prevRaw) ? fallback : (prevRaw as T)
      setZjSetting(
        key,
        typeof next === 'function' ? (next as (prev: T) => T)(prev) : next,
      )
    },
    [key, fallback, validate],
  )
  return [value, setValue] as const
}

/** 只给测试用：清空内存状态 */
export const resetZjSettingsForTest = () => {
  cache = null
  loaded = false
  loading = null
  if (writeTimer) clearTimeout(writeTimer)
  writeTimer = null
  listeners.clear()
}

/** 只给测试用：马上写文件 */
export const flushZjSettingsForTest = writeNow
