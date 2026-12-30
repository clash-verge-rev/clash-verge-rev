import { delayProxyByName, MihomoWebSocket } from 'tauri-plugin-mihomo-api'

const outboundName = (sessionId: number) => `verge-tailscale-${sessionId}`

type Connection =
  | {
      state: 'starting' | 'authorized' | 'connected' | 'unknown' | 'approval'
    }
  | { state: 'login'; url: string }

type TailscaleEvent = Connection | { state: 'exitFailed' }
export type TailscaleStatus = Connection & { exitFailed: boolean }

// Only accept prompts from the managed outbound and the user's chosen control server.
function tailscaleEvent(
  payload: string,
  server: string,
  sessionId: number,
): TailscaleEvent | undefined {
  const prefix = `[Tailscale](${outboundName(sessionId)}) `
  if (!payload.startsWith(prefix)) return
  const line = payload.slice(prefix.length)
  if (line.startsWith('set exit node failed:')) return { state: 'exitFailed' }
  const login = line.match(
    /^To start this tsnet server, .*go to: (https?:\/\/\S+)$/,
  )
  if (login) {
    try {
      const url = new URL(login[1])
      const control = new URL(server || 'https://controlplane.tailscale.com')
      const origin =
        control.origin === 'https://controlplane.tailscale.com'
          ? 'https://login.tailscale.com'
          : control.origin
      if (url.origin === origin && !url.username && !url.password) {
        return { state: 'login', url: url.href }
      }
    } catch {
      return
    }
  }
  const status = line.match(
    /^(?:Switching ipn state \w+ -> |AuthLoop: state is )(\w+)/,
  )?.[1]
  if (status === 'Running') return { state: 'connected' }
  if (status === 'Starting') return { state: 'authorized' }
  if (status === 'NeedsMachineAuth') return { state: 'approval' }
  if (status === 'Stopped') return { state: 'unknown' }
}

// Subscribe before reload. Existing traffic can start the new outbound during the patch.
export async function watchTailscale(
  server: string,
  sessionId: number,
  signal: AbortSignal,
  update: (status: TailscaleStatus) => void,
) {
  let active: Awaited<ReturnType<typeof MihomoWebSocket.connect_logs>> | null =
    null
  let connection: Connection = { state: 'starting' }
  let exitFailed = false
  const aborted = () => signal.aborted
  const publish = (event: TailscaleEvent) => {
    if (aborted()) return
    // A running tailnet (or a successful Quad100 request) cannot confirm the exit.
    if (event.state === 'exitFailed') exitFailed = true
    else connection = event
    update({ ...connection, exitFailed })
  }
  const subscribe = async () => {
    const socket = await MihomoWebSocket.connect_logs('DEBUG').catch(() => null)
    if (!socket) return
    if (aborted()) {
      await socket.close()
      return
    }
    const previous = active
    active = socket
    socket.addListener(({ payload }) => {
      if (active !== socket) return
      const event = tailscaleEvent(payload, server, sessionId)
      if (event) publish(event)
    })
    socket.addErrorListener(() => {
      if (active !== socket) return
      active = null
      void socket.close()
    })
    void previous?.close()
  }
  signal.addEventListener('abort', () => void active?.close(), { once: true })
  await subscribe()
  const needsProbe = () =>
    connection.state === 'starting' || connection.state === 'unknown'
  return async () => {
    if (aborted()) return
    // Core replacement can end a log stream without an error frame. Unless we
    // heard from this save's outbound, attach to the live core before dialing.
    if (!active || needsProbe()) await subscribe()
    if (aborted() || !needsProbe()) return
    const observed = connection
    try {
      const result = await delayProxyByName(
        outboundName(sessionId),
        'http://100.100.100.100/',
        5000,
      )
      if (connection === observed && result.delay > 0)
        publish({ state: 'connected' })
    } catch {
      // An unanswered probe alone cannot distinguish login, ACL and transport failures.
    }
    if (connection === observed) publish({ state: 'unknown' })
  }
}
