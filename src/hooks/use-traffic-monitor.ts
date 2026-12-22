import { useCallback, useEffect, useRef } from 'react'
import { Traffic } from 'tauri-plugin-mihomo-api'

import { useVisibility } from '@/hooks/use-visibility'
import { debugLog } from '@/utils/debug'

class ReferenceCounter {
  private count = 0

  increment(): () => void {
    this.count++
    debugLog(`[ReferenceCounter] 引用计数增加: ${this.count}`)

    return () => {
      this.count--
      debugLog(`[ReferenceCounter] 引用计数减少: ${this.count}`)
    }
  }

  getCount(): number {
    return this.count
  }
}

const WORKER_CONFIG = {
  rawDataMinutes: 10,
  compressedDataMinutes: 60,
  compressionRatio: 5,
  snapshotIntervalMs: 200,
  defaultRangeMinutes: 10,
}

class TrafficWorkerClient {
  private worker: Worker | null = null
  private listeners = new Set<
    (snapshot: ITrafficWorkerSnapshotMessage) => void
  >()
  private currentRange = WORKER_CONFIG.defaultRangeMinutes

  start(rangeMinutes?: number) {
    if (typeof window === 'undefined') {
      debugLog('[TrafficWorkerClient] Window not available, skip start')
      return
    }

    this.currentRange = rangeMinutes ?? this.currentRange

    if (this.worker) return

    const initMessage: TrafficWorkerRequestMessage = {
      type: 'init',
      config: { ...WORKER_CONFIG, defaultRangeMinutes: this.currentRange },
    }

    this.worker = new Worker(
      new URL('../services/traffic-monitor-worker.ts', import.meta.url),
      { type: 'module' },
    )

    this.worker.onmessage = (
      event: MessageEvent<TrafficWorkerResponseMessage>,
    ) => {
      const message = event.data
      if (message.type === 'snapshot') {
        if (import.meta.env.MODE === 'perf') {
          document.documentElement.dataset.perfWorker = String(
            message.lastTimestamp ?? 0,
          )
          document.documentElement.dataset.perfPoints = String(
            message.dataPoints.length,
          )
          const last = message.dataPoints.at(-1)
          document.documentElement.dataset.perfLastUp = String(last?.up ?? 0)
          document.documentElement.dataset.perfLastDown = String(
            last?.down ?? 0,
          )
        }
        this.listeners.forEach((listener) => {
          listener(message)
        })
      }
    }

    this.worker.onerror = (error) => {
      debugLog('[TrafficWorkerClient] Worker error:', error.message)
    }

    this.post(initMessage)
  }

  stop() {
    this.worker?.terminate()
    this.worker = null
  }

  onSnapshot(listener: (snapshot: ITrafficWorkerSnapshotMessage) => void) {
    this.listeners.add(listener)
    return () => {
      this.listeners.delete(listener)
    }
  }

  private post(message: TrafficWorkerRequestMessage) {
    this.worker?.postMessage(message)
  }

  private ensureStarted() {
    if (!this.worker) {
      this.start(this.currentRange)
    }
  }

  appendData(traffic: Traffic) {
    this.ensureStarted()
    this.post({
      type: 'append',
      payload: {
        up: traffic?.up ?? 0,
        down: traffic?.down ?? 0,
        timestamp: Date.now(),
      },
    })
  }

  setRange(minutes: number) {
    this.currentRange = minutes
    this.post({ type: 'setRange', minutes })
  }

  requestSnapshot() {
    this.ensureStarted()
    this.post({ type: 'requestSnapshot' })
  }
}

const refCounter = new ReferenceCounter()
let workerClient: TrafficWorkerClient | null = null
const getWorkerClient = () => {
  if (!workerClient) {
    workerClient = new TrafficWorkerClient()
  }
  return workerClient
}

export const useTrafficMonitorEnhanced = (options?: {
  enabled?: boolean
  onSnapshot?: (message: ITrafficWorkerSnapshotMessage) => void
}) => {
  const enabled = options?.enabled ?? true
  const onSnapshot = options?.onSnapshot
  const hasOnSnapshot = Boolean(onSnapshot)
  const isVisible = useVisibility()

  const clientRef = useRef<TrafficWorkerClient | null>(getWorkerClient())
  const currentRangeRef = useRef<number>(WORKER_CONFIG.defaultRangeMinutes)
  const onSnapshotRef = useRef(onSnapshot)
  onSnapshotRef.current = onSnapshot

  useEffect(() => {
    if (!enabled) return

    const client = getWorkerClient()
    clientRef.current = client

    const cleanup = refCounter.increment()
    client.start(currentRangeRef.current)

    let unsubscribe: (() => void) | undefined
    if (hasOnSnapshot) {
      unsubscribe = client.onSnapshot((message) => {
        onSnapshotRef.current?.(message)
      })
    }

    return () => {
      unsubscribe?.()
      cleanup()
      if (refCounter.getCount() === 0) {
        client.stop()
      }
    }
  }, [enabled, hasOnSnapshot])

  useEffect(() => {
    if (enabled && isVisible && hasOnSnapshot) {
      clientRef.current?.requestSnapshot()
    }
  }, [enabled, hasOnSnapshot, isVisible])

  const appendData = useCallback(
    (traffic: Traffic) => {
      if (!enabled) return
      clientRef.current?.appendData(traffic)
    },
    [enabled],
  )

  const requestRange = useCallback(
    (minutes: number) => {
      if (!enabled) return
      currentRangeRef.current = minutes
      clientRef.current?.setRange(minutes)
    },
    [enabled],
  )

  return { requestRange, appendData }
}
