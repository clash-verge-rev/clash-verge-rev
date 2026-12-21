import { MihomoWebSocket } from 'tauri-plugin-mihomo-api'

import { subscribe, scenario } from './replay'

// Only this perf entry replaces socket transport; the normal application never imports it.
export function installAdapter() {
  const connect = async <T extends object>(kind: string) => {
    const data = document.documentElement.dataset
    data.perfSubscriptions = String(Number(data.perfSubscriptions || 0) + 1)
    const callbacks = new Set<(message: unknown) => void>()
    const unsubscribe = subscribe((frame) => {
      const messages =
        kind === 'logs'
          ? (frame.payload as ILogItem[])
          : [
              kind === 'traffic'
                ? { up: frame.sequence * 1000, down: frame.sequence * 5000 }
                : frame.payload,
            ]
      for (const payload of messages) {
        callbacks.forEach((callback) => {
          callback(payload)
          data.perfDelivered = String(Number(data.perfDelivered || 0) + 1)
        })
      }
    })
    return {
      addListener: (callback: (message: unknown) => void) => {
        callbacks.add(callback)
        return () => callbacks.delete(callback)
      },
      addErrorListener: () => () => {},
      close: async () => {
        unsubscribe()
        callbacks.clear()
        data.perfSubscriptions = String(Number(data.perfSubscriptions) - 1)
      },
    } as unknown as MihomoWebSocket<T>
  }
  MihomoWebSocket.connect_logs = async () => connect('logs')
  MihomoWebSocket.connect_connections = async () => connect('connections')
  MihomoWebSocket.connect_traffic = async () => connect('traffic')
  if (scenario === 'logs')
    localStorage.setItem(
      'clash-log',
      JSON.stringify({
        enable: true,
        logLevel: 'INFO',
        logFilter: 'all',
        logOrder: 'desc',
      }),
    )
}
