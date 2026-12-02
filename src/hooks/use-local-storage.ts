import { useCallback, useMemo, useSyncExternalStore } from 'react'

interface StorageEntry {
  listeners: Set<() => void>
  raw: string | null
  parsedRaw: string | null
  parsed: unknown
  deserializer?: (value: string) => unknown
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
      entry.parsedRaw = null
      entry.parsed = undefined
      entry.listeners.forEach((listener) => listener())
    })
    return
  }

  const entry = entries.get(event.key)
  if (!entry) return
  entry.raw = event.newValue
  entry.parsedRaw = null
  entry.parsed = undefined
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
      parsedRaw: null,
      parsed: undefined,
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

const parseRaw = <T>(
  key: string,
  raw: string | null,
  defaultValue: T,
  deserializer: (value: string) => T,
): T => {
  if (raw === null) return defaultValue
  const entry = entries.get(key)
  if (entry && entry.parsedRaw === raw && entry.deserializer === deserializer) {
    return entry.parsed as T
  }
  try {
    const value = deserializer(raw)
    if (entry) {
      entry.parsedRaw = raw
      entry.parsed = value
      entry.deserializer = deserializer
    }
    return value
  } catch (error) {
    console.warn(`[useLocalStorage] Failed to deserialize "${key}"`, error)
    return defaultValue
  }
}

export const useLocalStorage = <T>(
  key: string,
  defaultValue: T,
  deserializer: (value: string) => T = JSON.parse,
): [T, (value: T | ((prev: T) => T)) => void] => {
  const subscribe = useCallback(
    (listener: () => void) => subscribeKey(key, listener),
    [key],
  )

  const raw = useSyncExternalStore(subscribe, () => getRaw(key))

  const value = useMemo<T>(
    () => parseRaw(key, raw, defaultValue, deserializer),
    [key, raw, defaultValue, deserializer],
  )

  const setValue = useCallback(
    (next: T | ((prev: T) => T)) => {
      try {
        const entry = entries.get(key)
        const currentRaw = entry ? entry.raw : readRaw(key)
        const resolved =
          typeof next === 'function'
            ? (next as (prev: T) => T)(
                parseRaw(key, currentRaw, defaultValue, deserializer),
              )
            : next

        const serialized = JSON.stringify(resolved)
        if (currentRaw === serialized) return
        window.localStorage.setItem(key, serialized)
        if (entry) {
          entry.raw = serialized
          entry.parsedRaw = null
          entry.parsed = undefined
          entry.listeners.forEach((listener) => listener())
        }
      } catch (error) {
        console.warn(`[useLocalStorage] Failed to write "${key}"`, error)
      }
    },
    [key, defaultValue, deserializer],
  )

  return [value, setValue]
}
