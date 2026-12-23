import { useCallback, useMemo, useSyncExternalStore } from 'react'

interface StorageEntry {
  listeners: Set<() => void>
  raw: string | null
}

const entries = new Map<string, StorageEntry>()

const readRaw = (key: string): string | null => {
  try {
    return window.localStorage.getItem(key)
  } catch (error) {
    console.warn(`[useLocalStorage] Failed to read "${key}"`, error)
    return null
  }
}

const getRaw = (key: string): string | null => {
  const entry = entries.get(key)
  return entry ? entry.raw : readRaw(key)
}

const handleStorageEvent = (event: StorageEvent) => {
  if (event.storageArea !== window.localStorage) return

  if (event.key === null) {
    entries.forEach((entry) => {
      entry.raw = null
      entry.listeners.forEach((listener) => listener())
    })
    return
  }

  const entry = entries.get(event.key)
  if (!entry) return
  entry.raw = event.newValue
  entry.listeners.forEach((listener) => listener())
}

const subscribeKey = (key: string, listener: () => void) => {
  if (entries.size === 0) {
    window.addEventListener('storage', handleStorageEvent)
  }

  let entry = entries.get(key)
  if (!entry) {
    entry = {
      listeners: new Set(),
      raw: readRaw(key),
    }
    entries.set(key, entry)
  }
  entry.listeners.add(listener)

  return () => {
    const current = entries.get(key)
    if (current) {
      current.listeners.delete(listener)
      if (current.listeners.size === 0) entries.delete(key)
    }
    if (entries.size === 0) {
      window.removeEventListener('storage', handleStorageEvent)
    }
  }
}

function createReader<T>(key: string, deserialize: (raw: string) => T) {
  let cache: { raw: string; value: T } | undefined
  return (raw: string | null, fallback: T): T => {
    if (raw === null) {
      cache = undefined
      return fallback
    }
    if (cache?.raw === raw) return cache.value
    try {
      const value = deserialize(raw)
      cache = { raw, value }
      return value
    } catch (error) {
      console.warn(`[useLocalStorage] Failed to deserialize "${key}"`, error)
      return fallback
    }
  }
}

export const useLocalStorage = <
  T extends object | string | number | boolean | null,
>(
  key: string,
  defaultValue: T,
  deserializer: (value: string) => T = JSON.parse,
): [T, (value: T | ((prev: T) => T)) => void] => {
  const subscribe = useCallback(
    (listener: () => void) => subscribeKey(key, listener),
    [key],
  )

  const raw = useSyncExternalStore(subscribe, () => getRaw(key))

  const read = useMemo(
    () => createReader(key, deserializer),
    [key, deserializer],
  )
  const value = useMemo<T>(
    () => read(raw, defaultValue),
    [read, raw, defaultValue],
  )

  const setValue = useCallback(
    (next: T | ((prev: T) => T)) => {
      try {
        const entry = entries.get(key)
        const currentRaw = entry ? entry.raw : readRaw(key)
        const resolved =
          typeof next === 'function'
            ? next(read(currentRaw, defaultValue))
            : next

        const serialized = JSON.stringify(resolved)
        if (currentRaw === serialized) return
        window.localStorage.setItem(key, serialized)
        if (entry) {
          entry.raw = serialized
          entry.listeners.forEach((listener) => listener())
        }
      } catch (error) {
        console.warn(`[useLocalStorage] Failed to write "${key}"`, error)
      }
    },
    [key, defaultValue, read],
  )

  return [value, setValue]
}
