import dayjs from 'dayjs'
import { useEffect, useRef } from 'react'
import {
  MihomoWebSocket,
  type Log,
  type LogLevel,
} from 'tauri-plugin-mihomo-api'

import { getClashLogs } from '@/services/cmds'
import { connectUnknownLogLevel } from '@/services/log-stream'

import { useClashLog } from './use-clash-log'
import {
  createSubscriptionRegistry,
  useMihomoWsSubscription,
} from './use-mihomo-ws-subscription'

const registry = createSubscriptionRegistry<ILogItem[], Log>()

const MAX_LOG_NUM = 1000
const FLUSH_DELAY_MS = 50
type LogType = ILogItem['type']

const DEFAULT_LOG_TYPES: LogType[] = ['debug', 'info', 'warning', 'error']
const EMPTY_LOGS: ILogItem[] = []
const LOG_LEVEL_FILTERS: Record<LogLevel, LogType[]> = {
  DEBUG: DEFAULT_LOG_TYPES,
  INFO: ['info', 'warning', 'error'],
  WARNING: ['warning', 'error'],
  ERROR: ['error'],
  SILENT: [],
}

const clampLogs = (logs: ILogItem[]): ILogItem[] =>
  logs.length > MAX_LOG_NUM ? logs.slice(-MAX_LOG_NUM) : logs

const filterLogsByLevel = (
  logs: ILogItem[],
  allowedTypes: LogType[],
): ILogItem[] => {
  if (allowedTypes.length === 0) return []
  if (allowedTypes.length === DEFAULT_LOG_TYPES.length) return logs
  return logs.filter((log) => allowedTypes.includes(log.type))
}

const appendLogs = (
  current: ILogItem[] | undefined,
  incoming: ILogItem[],
): ILogItem[] => {
  const base = current ?? []
  const total = base.length + incoming.length
  if (total <= MAX_LOG_NUM) return base.concat(incoming)
  const dropFromBase = total - MAX_LOG_NUM
  if (dropFromBase >= base.length) {
    return incoming.slice(incoming.length - MAX_LOG_NUM)
  }
  return base.slice(dropFromBase).concat(incoming)
}

export const useLogData = (options?: { enabled?: boolean }) => {
  const enabled = options?.enabled ?? true
  const [clashLog] = useClashLog()
  const enableLog = clashLog.enable
  const configuredLevel = clashLog.logLevel.toUpperCase()
  const logLevel = (
    ['DEBUG', 'INFO', 'WARNING', 'ERROR', 'SILENT'] as const
  ).find((level) => level === configuredLevel)
  const allowedTypes = logLevel
    ? LOG_LEVEL_FILTERS[logLevel]
    : DEFAULT_LOG_TYPES
  const hasLoadedInitialLogsRef = useRef(false)
  const discardPendingRef = useRef<(() => void) | null>(null)

  const { response, refresh, setData } = useMihomoWsSubscription(registry, {
    subscriptionKey: enableLog && enabled ? 'getClashLog' : null,
    fallbackData: EMPTY_LOGS,
    connect: () =>
      logLevel === undefined
        ? connectUnknownLogLevel(configuredLevel)
        : MihomoWebSocket.connect_logs(logLevel),
    setupHandlers: ({ next, isMounted, isCurrentSocket }) => {
      let flushTimer: ReturnType<typeof setTimeout> | null = null
      const buffer: ILogItem[] = []
      let flushTimeStr: string | null = null

      discardPendingRef.current = () => {
        buffer.length = 0
        flushTimeStr = null
        if (flushTimer !== null) {
          clearTimeout(flushTimer)
          flushTimer = null
        }
      }

      const flush = () => {
        if (!buffer.length || !isMounted()) {
          flushTimer = null
          return
        }
        const pendingLogs = buffer.splice(0, buffer.length)
        flushTimeStr = null
        next((current) => appendLogs(current, pendingLogs))
        flushTimer = null
      }

      return {
        handleMessage: (data) => {
          if (allowedTypes.length > 0 && !allowedTypes.includes(data.type)) {
            return
          }
          flushTimeStr ??= dayjs().format('MM-DD HH:mm:ss')
          buffer.push({ ...data, time: flushTimeStr })
          if (buffer.length > MAX_LOG_NUM) {
            buffer.splice(0, buffer.length - MAX_LOG_NUM)
          }
          if (!flushTimer) {
            flushTimer = setTimeout(flush, FLUSH_DELAY_MS)
          }
        },
        async onConnected(ws) {
          const initialLoaded = () => hasLoadedInitialLogsRef.current
          if (initialLoaded()) {
            return
          }
          const logs = await getClashLogs().catch(() => undefined)
          if (!logs || !isCurrentSocket(ws) || initialLoaded()) return
          hasLoadedInitialLogsRef.current = true
          next((current) => {
            if (!current || current.length === 0) {
              return clampLogs(filterLogsByLevel(logs, allowedTypes))
            }
            return current
          })
        },
        cleanup: () => {
          discardPendingRef.current?.()
          discardPendingRef.current = null
        },
      }
    },
  })

  const previousLogLevelRef = useRef(configuredLevel)

  useEffect(() => {
    if (!configuredLevel) {
      previousLogLevelRef.current = configuredLevel
      return
    }

    if (previousLogLevelRef.current === configuredLevel) {
      return
    }

    previousLogLevelRef.current = configuredLevel
    hasLoadedInitialLogsRef.current = false
    refresh()
  }, [configuredLevel, refresh])

  const clearLogs = () => {
    hasLoadedInitialLogsRef.current = true
    discardPendingRef.current?.()
    setData([])
  }

  return { response, clearLogs }
}
