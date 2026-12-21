import dayjs from 'dayjs'
import { useEffect, useRef } from 'react'
import {
  MihomoWebSocket,
  type Log,
  type LogLevel,
} from 'tauri-plugin-mihomo-api'

import { getClashLogs } from '@/services/cmds'

import { useClashLog } from './use-clash-log'
import { useMihomoWsSubscription } from './use-mihomo-ws-subscription'

const MAX_LOG_NUM = 1000
const FLUSH_DELAY_MS = 50
type LogType = ILogItem['type']

const DEFAULT_LOG_TYPES: LogType[] = ['debug', 'info', 'warning', 'error']
// Shared empty fallback: a fresh [] would give `refresh` a new identity on
// every render and re-run the snapshot effect while logs stream.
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
  if (!current?.length && incoming.length <= MAX_LOG_NUM) return incoming
  const base = current ?? EMPTY_LOGS
  const total = base.length + incoming.length
  if (total <= MAX_LOG_NUM) return base.concat(incoming)
  const dropFromBase = total - MAX_LOG_NUM
  if (dropFromBase >= base.length) {
    return incoming.slice(incoming.length - MAX_LOG_NUM)
  }
  const result = new Array<ILogItem>(MAX_LOG_NUM)
  let index = 0
  for (let i = dropFromBase; i < base.length; i++) result[index++] = base[i]
  for (const log of incoming) result[index++] = log
  return result
}

export const useLogData = (options?: { enabled?: boolean }) => {
  const enabled = options?.enabled ?? true
  const [clashLog] = useClashLog()
  const enableLog = clashLog.enable
  const logLevel = clashLog.logLevel.toUpperCase() as LogLevel
  const allowedTypes = LOG_LEVEL_FILTERS[logLevel] ?? DEFAULT_LOG_TYPES
  const hasLoadedInitialLogsRef = useRef(false)

  const { response, refresh, setData } = useMihomoWsSubscription<
    ILogItem[],
    Log
  >({
    subscriptionKey: enableLog && enabled ? 'getClashLog' : null,
    fallbackData: EMPTY_LOGS,
    connect: () => MihomoWebSocket.connect_logs(logLevel),
    setupHandlers: ({ next, getSnapshot, isMounted, isCurrentSocket }) => {
      let flushTimer: ReturnType<typeof setTimeout> | null = null
      let buffer: ILogItem[] = []
      let flushTimeStr: string | null = null

      const clearFlushTimer = () => {
        if (flushTimer) {
          clearTimeout(flushTimer)
          flushTimer = null
        }
      }

      const flush = () => {
        if (!buffer.length || !isMounted()) {
          flushTimer = null
          return
        }
        const pendingLogs = buffer
        buffer = []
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
          if (hasLoadedInitialLogsRef.current) {
            return
          }
          if (getSnapshot()?.length) {
            hasLoadedInitialLogsRef.current = true
            return
          }
          const initialLogs = await getClashLogs().catch(() => undefined)
          if (!initialLogs || !isCurrentSocket(ws)) return
          hasLoadedInitialLogsRef.current = true
          next((current) => {
            if (!current || current.length === 0) {
              return clampLogs(filterLogsByLevel(initialLogs, allowedTypes))
            }
            return current
          })
        },
        cleanup: clearFlushTimer,
      }
    },
  })

  const previousLogLevelRef = useRef<LogLevel | undefined>(logLevel)

  useEffect(() => {
    if (!logLevel) {
      previousLogLevelRef.current = logLevel ?? undefined
      return
    }

    if (previousLogLevelRef.current === logLevel) {
      return
    }

    previousLogLevelRef.current = logLevel
    hasLoadedInitialLogsRef.current = false
    refresh()
  }, [logLevel, refresh])

  const refreshGetClashLog = (clear = false) => {
    if (clear) {
      setData([])
    } else {
      hasLoadedInitialLogsRef.current = false
      refresh()
    }
  }

  return { response, refreshGetClashLog }
}
