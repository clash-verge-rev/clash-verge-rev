import { MihomoWebSocket, type Traffic } from 'tauri-plugin-mihomo-api'

import {
  createDuplicateFrameCheck,
  createSubscriptionRegistry,
  useMihomoWsSubscription,
} from './use-mihomo-ws-subscription'
import { useTrafficMonitorEnhanced } from './use-traffic-monitor'

const registry = createSubscriptionRegistry<ITrafficItem, Traffic>()

const FALLBACK_TRAFFIC: Traffic = { up: 0, down: 0, upTotal: 0, downTotal: 0 }
const shouldSkipDuplicateTraffic = createDuplicateFrameCheck<Traffic>(
  ({ up, down, upTotal, downTotal }) => `${up}:${down}:${upTotal}:${downTotal}`,
)

export const useTrafficData = (options?: { enabled?: boolean }) => {
  const enabled = options?.enabled ?? true

  const { appendData } = useTrafficMonitorEnhanced({ enabled })
  const { response, refresh } = useMihomoWsSubscription(registry, {
    subscriptionKey: enabled ? 'getClashTraffic' : null,
    fallbackData: FALLBACK_TRAFFIC,
    connect: () => MihomoWebSocket.connect_traffic(),
    throttleMs: 200,
    setupHandlers: ({ next }) => ({
      handleMessage: (data) => {
        if (shouldSkipDuplicateTraffic(data)) return
        appendData(data)
        next(data)
      },
    }),
  })

  return { response, refreshGetClashTraffic: refresh }
}
