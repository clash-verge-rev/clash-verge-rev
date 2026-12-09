import { useEffect, useRef } from 'react'
import { MihomoWebSocket, Traffic } from 'tauri-plugin-mihomo-api'

import { useMihomoWsSubscription } from './use-mihomo-ws-subscription'
import { useTrafficMonitorEnhanced } from './use-traffic-monitor'

const FALLBACK_TRAFFIC: Traffic = { up: 0, down: 0, upTotal: 0, downTotal: 0 }
const DUPLICATE_TRAFFIC_WINDOW_MS = 50

let lastTrafficSignature = ''
let lastTrafficTimestamp = 0

const shouldSkipDuplicateTraffic = (traffic: Traffic) => {
  const now = Date.now()
  const signature = `${traffic.up}:${traffic.down}:${traffic.upTotal}:${traffic.downTotal}`

  if (
    signature === lastTrafficSignature &&
    now - lastTrafficTimestamp <= DUPLICATE_TRAFFIC_WINDOW_MS
  ) {
    return true
  }

  lastTrafficSignature = signature
  lastTrafficTimestamp = now
  return false
}

type GraphFeedSink = (traffic: Traffic) => void

// The shared traffic subscription delivers messages only to its active owner,
// which may be a feedGraph:false consumer such as the sidebar. Registered sinks
// let that owner forward samples to every mounted graph consumer.
const graphFeedSinks = new Set<GraphFeedSink>()

export const useTrafficData = (options?: {
  enabled?: boolean
  feedGraph?: boolean
}) => {
  const enabled = options?.enabled ?? true
  const feedGraph = options?.feedGraph ?? true
  const pendingGraphDataRef = useRef<Traffic[]>([])

  const {
    graphData: { appendData },
  } = useTrafficMonitorEnhanced({
    subscribe: false,
    enabled: enabled && feedGraph,
  })
  const { response, refresh } = useMihomoWsSubscription<ITrafficItem>({
    subscriptionKey: enabled ? 'getClashTraffic' : null,
    fallbackData: FALLBACK_TRAFFIC,
    connect: () => MihomoWebSocket.connect_traffic(),
    throttleMs: 200,
    setupHandlers: ({ next, scheduleReconnect }) => ({
      handleMessage: (data) => {
        if (data.startsWith('Websocket error')) {
          void scheduleReconnect()
          return
        }

        try {
          const parsed = JSON.parse(data) as Traffic
          if (shouldSkipDuplicateTraffic(parsed)) {
            return
          }
          for (const sink of graphFeedSinks) {
            sink(parsed)
          }
          next(parsed)
        } catch {}
      },
    }),
  })

  useEffect(() => {
    const pendingGraphData = pendingGraphDataRef.current

    if (!enabled || !feedGraph) {
      pendingGraphData.length = 0
      return
    }

    const sink: GraphFeedSink = (traffic) => {
      pendingGraphData.push(traffic)
    }
    graphFeedSinks.add(sink)

    // Tauri channel callbacks run inside evaluateJavaScript. Posting to the
    // worker from there lets WebKit retain a UserGestureToken per message;
    // drain on an independent timer so worker delivery has no eval gesture.
    const timer = window.setInterval(() => {
      if (pendingGraphData.length === 0) return

      const batch = pendingGraphData.splice(0, pendingGraphData.length)
      for (const traffic of batch) {
        appendData(traffic)
      }
    }, 250)

    return () => {
      graphFeedSinks.delete(sink)
      window.clearInterval(timer)
      pendingGraphData.length = 0
    }
  }, [appendData, enabled, feedGraph])

  return { response, refreshGetClashTraffic: refresh }
}
