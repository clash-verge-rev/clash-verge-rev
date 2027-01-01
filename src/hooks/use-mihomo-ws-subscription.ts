import { useCallback, useEffect, useRef, useState } from 'react'
import type { MihomoWebSocket } from 'tauri-plugin-mihomo-api'

import { setCacheData, useQuery } from '@/services/query-client'

const RECONNECT_DELAY_MS = 1000

interface HandlerResult<Frame extends object> {
  handleMessage: (data: Readonly<Frame>) => void
  onConnected?: (ws: MihomoWebSocket<Frame>) => Promise<void> | void
  cleanup?: () => void
}

interface SharedSubscriptionOwner<Frame extends object>
  extends HandlerResult<Frame> {
  isMounted: () => boolean
}

interface SharedSubscriptionEntry<Frame extends object> {
  ws: MihomoWebSocket<Frame> | null
  reconnectTimer: ReturnType<typeof setTimeout> | null
  connecting: boolean
  owners: Set<SharedSubscriptionOwner<Frame>>
  activeOwner: SharedSubscriptionOwner<Frame> | null
  closed: boolean
  connectWs: () => Promise<void>
  scheduleReconnect: () => Promise<void>
}

const pickActiveOwner = <Frame extends object>(
  entry: SharedSubscriptionEntry<Frame>,
) => {
  if (entry.activeOwner?.isMounted()) return entry.activeOwner

  for (const owner of entry.owners) {
    if (owner.isMounted()) {
      entry.activeOwner = owner
      return owner
    }
  }

  entry.activeOwner = null
  return null
}

const closeSharedSocket = async <Frame extends object>(
  entry: SharedSubscriptionEntry<Frame>,
) => {
  const ws = entry.ws
  if (!ws) return

  entry.ws = null
  await ws.close()
}

const createSharedSubscriptionEntry = <Frame extends object>(
  connect: () => Promise<MihomoWebSocket<Frame>>,
): SharedSubscriptionEntry<Frame> => {
  const entry: SharedSubscriptionEntry<Frame> = {
    ws: null,
    reconnectTimer: null,
    connecting: false,
    owners: new Set(),
    activeOwner: null,
    closed: false,
    connectWs: async () => {},
    scheduleReconnect: async () => {},
  }

  const isClosed = () => entry.closed
  const clearReconnectTimer = () => {
    if (entry.reconnectTimer) {
      clearTimeout(entry.reconnectTimer)
      entry.reconnectTimer = null
    }
  }

  entry.connectWs = async () => {
    if (entry.closed || entry.connecting || entry.ws) return

    entry.connecting = true
    try {
      const ws = await connect()
      if (isClosed()) {
        await ws.close()
        return
      }

      entry.ws = ws
      clearReconnectTimer()
      ws.addErrorListener((error) => {
        if (entry.ws === ws && error.startsWith('Websocket error')) {
          void entry.scheduleReconnect()
        }
      })

      if (entry.ws !== ws) return
      const startListening = () => {
        if (entry.ws !== ws) return
        ws.addListener((data) => {
          if (entry.ws === ws) pickActiveOwner(entry)?.handleMessage(data)
        })
      }
      const ready = pickActiveOwner(entry)?.onConnected?.(ws)
      if (ready) void ready.then(startListening, startListening)
      else startListening()
    } catch {
      if (!isClosed() && !entry.ws) {
        clearReconnectTimer()
        entry.reconnectTimer = setTimeout(entry.connectWs, RECONNECT_DELAY_MS)
      }
    } finally {
      entry.connecting = false
    }
  }

  entry.scheduleReconnect = async () => {
    if (isClosed()) return

    clearReconnectTimer()
    await closeSharedSocket(entry)
    if (!isClosed()) {
      entry.reconnectTimer = setTimeout(entry.connectWs, RECONNECT_DELAY_MS)
    }
  }

  return entry
}

type Updater<T> = (current?: T) => T

type NextFn<T> = (data: T | Updater<T>) => void

interface HandlerContext<T, Frame extends object> {
  next: NextFn<T>
  isMounted: () => boolean
  isCurrentSocket: (ws: MihomoWebSocket<Frame>) => boolean
}

interface UseMihomoWsSubscriptionOptions<T, Frame extends object> {
  subscriptionKey: string | null
  fallbackData: T
  connect: () => Promise<MihomoWebSocket<Frame>>
  throttleMs?: number
  setupHandlers: (ctx: HandlerContext<T, Frame>) => HandlerResult<Frame>
}

export function createDuplicateFrameCheck<T>(
  signatureOf: (frame: T) => string,
) {
  let lastSignature = ''
  let lastTimestamp = 0
  return (frame: T) => {
    const now = Date.now()
    const signature = signatureOf(frame)
    if (signature === lastSignature && now - lastTimestamp <= 50) return true
    lastSignature = signature
    lastTimestamp = now
    return false
  }
}

export function createSubscriptionRegistry<
  T extends object,
  Frame extends object,
>() {
  return {
    entries: new Map<string, SharedSubscriptionEntry<Frame>>(),
    snapshots: new Map<string, T>(),
  }
}

const writeSubscriptionSnapshot = <T>(
  snapshots: Map<string, T>,
  key: string,
  data: T,
) => {
  snapshots.set(key, data)
  void setCacheData<T>([key], data)
}

export function useMihomoWsSubscription<T extends object, Frame extends object>(
  registry: ReturnType<typeof createSubscriptionRegistry<T, Frame>>,
  options: UseMihomoWsSubscriptionOptions<T, Frame>,
) {
  const { entries: sharedSubscriptions, snapshots: subscriptionSnapshots } =
    registry
  const { subscriptionKey, fallbackData, connect, throttleMs, setupHandlers } =
    options

  const subscriptionCacheKey = subscriptionKey
    ? `$sub$${subscriptionKey}`
    : null
  const lastSubscriptionCacheKeyRef = useRef<string | null>(null)
  if (subscriptionCacheKey) {
    lastSubscriptionCacheKeyRef.current = subscriptionCacheKey
  }
  const responseCacheKey =
    subscriptionCacheKey ?? lastSubscriptionCacheKeyRef.current

  const [refreshEpoch, setRefreshEpoch] = useState(0)

  const readSnapshot = () =>
    subscriptionSnapshots.get(responseCacheKey ?? '$sub$__disabled__') ??
    fallbackData

  const response = useQuery<T>({
    queryKey: responseCacheKey ? [responseCacheKey] : ['$sub$__disabled__'],
    queryFn: readSnapshot,
    initialData: readSnapshot,
    staleTime: Infinity,
    enabled: subscriptionCacheKey !== null,
  })

  useEffect(() => {
    if (!subscriptionCacheKey) return

    let isMounted = true
    let entry = sharedSubscriptions.get(subscriptionCacheKey)
    if (!entry) {
      entry = createSharedSubscriptionEntry(connect)
      sharedSubscriptions.set(subscriptionCacheKey, entry)
    }

    let throttleCleanup: (() => void) | undefined
    let wrappedNext: NextFn<T>

    const baseNext: NextFn<T> = (data) => {
      const resolved =
        typeof data === 'function'
          ? data(subscriptionSnapshots.get(subscriptionCacheKey))
          : data
      writeSubscriptionSnapshot(
        subscriptionSnapshots,
        subscriptionCacheKey,
        resolved,
      )
    }

    if (throttleMs && throttleMs > 0) {
      let pendingData: T | Updater<T> | undefined
      let timerId: ReturnType<typeof setTimeout> | null = null

      const flush = () => {
        timerId = null
        if (pendingData !== undefined) {
          const data = pendingData
          pendingData = undefined
          baseNext(data)
        }
      }

      wrappedNext = (data) => {
        if (!timerId) {
          baseNext(data)
          timerId = setTimeout(flush, throttleMs)
        } else {
          pendingData = data
        }
      }

      throttleCleanup = () => {
        if (timerId) {
          clearTimeout(timerId)
          timerId = null
        }
      }
    } else {
      wrappedNext = baseNext
    }

    const { handleMessage, onConnected, cleanup } = setupHandlers({
      next: wrappedNext,
      isMounted: () => isMounted,
      isCurrentSocket: (ws) => isMounted && entry.ws === ws,
    })

    const owner: SharedSubscriptionOwner<Frame> = {
      handleMessage,
      onConnected,
      cleanup: () => {
        throttleCleanup?.()
        cleanup?.()
      },
      isMounted: () => isMounted,
    }

    entry.owners.add(owner)
    if (!entry.activeOwner) {
      entry.activeOwner = owner
    }
    void entry.connectWs()

    return () => {
      isMounted = false
      entry.owners.delete(owner)
      owner.cleanup?.()

      if (entry.activeOwner === owner) {
        entry.activeOwner = null
        const nextOwner = pickActiveOwner(entry)
        if (entry.ws && nextOwner?.onConnected) {
          void nextOwner.onConnected(entry.ws)
        }
      }

      if (entry.owners.size === 0) {
        entry.closed = true
        if (entry.reconnectTimer) {
          clearTimeout(entry.reconnectTimer)
          entry.reconnectTimer = null
        }
        sharedSubscriptions.delete(subscriptionCacheKey)
        void closeSharedSocket(entry)
      }
    }

    // eslint-disable-next-line react-compiler/react-compiler
    // eslint-disable-next-line react-hooks/exhaustive-deps, @eslint-react/exhaustive-deps
  }, [subscriptionCacheKey, refreshEpoch])

  const refresh = useCallback(() => {
    if (subscriptionCacheKey) {
      writeSubscriptionSnapshot(
        subscriptionSnapshots,
        subscriptionCacheKey,
        fallbackData,
      )
    }
    setRefreshEpoch((epoch) => epoch + 1)
  }, [subscriptionSnapshots, subscriptionCacheKey, fallbackData])

  const setData = useCallback(
    (data: T) => {
      if (responseCacheKey) {
        writeSubscriptionSnapshot(subscriptionSnapshots, responseCacheKey, data)
      }
    },
    [subscriptionSnapshots, responseCacheKey],
  )

  return { response, refresh, setData }
}
