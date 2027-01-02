import { type Memory, MihomoWebSocket } from 'tauri-plugin-mihomo-api'

import {
  createDuplicateFrameCheck,
  createSubscriptionRegistry,
  useMihomoWsSubscription,
} from './use-mihomo-ws-subscription'

export interface IMemoryUsageItem {
  inuse: number
  oslimit?: number
}

const registry = createSubscriptionRegistry<IMemoryUsageItem, Memory>()

const FALLBACK_MEMORY_USAGE: IMemoryUsageItem = { inuse: 0 }
const shouldSkipDuplicateMemory = createDuplicateFrameCheck<IMemoryUsageItem>(
  (memory) => `${memory.inuse}:${memory.oslimit ?? ''}`,
)

export const useMemoryData = (options?: { enabled?: boolean }) => {
  const enabled = options?.enabled ?? true

  const { response, refresh } = useMihomoWsSubscription(registry, {
    subscriptionKey: enabled ? 'getClashMemory' : null,
    fallbackData: FALLBACK_MEMORY_USAGE,
    connect: () => MihomoWebSocket.connect_memory(),
    throttleMs: 500,
    setupHandlers: ({ next }) => ({
      handleMessage: (data) => {
        if (!shouldSkipDuplicateMemory(data)) next(data)
      },
    }),
  })

  return { response, refreshGetClashMemory: refresh }
}
