import { Channel, invoke } from '@tauri-apps/api/core'
import type { Log } from 'tauri-plugin-mihomo-api'

export async function connectUnknownLogLevel(level: string): Promise<never> {
  const id = await invoke<string>('plugin:mihomo|ws_logs', {
    level,
    onMessage: new Channel<Log | string>(),
  })
  await invoke('plugin:mihomo|ws_disconnect', { id, forceTimeout: 1000 })
  throw new Error(`Unsupported log level: ${level}`)
}
