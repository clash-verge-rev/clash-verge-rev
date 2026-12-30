import { delayProxyByName, MihomoWebSocket } from 'tauri-plugin-mihomo-api'
import { beforeEach, describe, expect, it, vi } from 'vitest'

import { watchTailscale, type TailscaleStatus } from './tailscale'

vi.mock('tauri-plugin-mihomo-api', () => ({
  delayProxyByName: vi.fn(),
  MihomoWebSocket: { connect_logs: vi.fn() },
}))

const prefix = '[Tailscale](verge-tailscale-17) '
const oldPrefix = '[Tailscale](verge-tailscale-16) '
const prompt =
  'To start this tsnet server, restart with TS_AUTHKEY set, or go to: '

function queueSocket() {
  let send: (log: import('tauri-plugin-mihomo-api').Log) => void = () => {}
  let fail = (_error: string) => {}
  const close = vi.fn()
  const socket = {
    close,
    addErrorListener: (fn: typeof fail) => {
      fail = fn
      return () => {}
    },
    addListener: (fn: typeof send) => {
      send = fn
      return () => {}
    },
  }
  vi.mocked(MihomoWebSocket.connect_logs, {
    partial: true,
  }).mockResolvedValueOnce(socket)
  return {
    close,
    send: (payload: string) => send({ payload, type: 'info' }),
    fail: () => fail('Websocket error'),
  }
}

async function startMonitor(server = '') {
  const socket = queueSocket()
  const controller = new AbortController()
  const update = vi.fn<(status: TailscaleStatus) => void>()
  const probe = await watchTailscale(server, 17, controller.signal, update)
  return { controller, ...socket, update, probe }
}

async function parse(payload: string, server = '') {
  const { controller, send, update } = await startMonitor(server)
  send(payload)
  controller.abort()
  return update.mock.lastCall?.[0]
}

describe('Tailscale enrollment', () => {
  beforeEach(() => {
    vi.clearAllMocks()
  })
  it('accepts prompts only from the managed outbound and matching server', async () => {
    const url = 'https://login.tailscale.com/a/example'
    expect(await parse(prefix + prompt + url)).toEqual({
      state: 'login',
      url,
      exitFailed: false,
    })
    expect(await parse(prompt + url)).toBeUndefined()
    expect(
      await parse(
        prefix + prompt + 'https://login.tailscale.com.attacker.invalid/a/key',
      ),
    ).toBeUndefined()
    const headscale = 'https://headscale.example.org'
    expect(
      (await parse(prefix + prompt + headscale + '/register/key', headscale))
        ?.state,
    ).toBe('login')
  })

  it('distinguishes starting, approval and a running node', async () => {
    expect(
      (await parse(prefix + 'AuthLoop: state is Starting; done'))?.state,
    ).toBe('authorized')
    expect(
      (await parse(prefix + 'Switching ipn state Starting -> NeedsMachineAuth'))
        ?.state,
    ).toBe('approval')
    expect(
      (
        await parse(
          prefix +
            'Switching ipn state Starting -> Running (WantRunning=true, nm=true)',
        )
      )?.state,
    ).toBe('connected')
  })

  it('reports an invalid exit separately from the tailnet connection', async () => {
    const line = 'set exit node failed: no node found in netmap'
    expect(await parse(prefix + line)).toEqual({
      state: 'starting',
      exitFailed: true,
    })
    expect(await parse(line)).toBeUndefined()
  })

  it('isolates reload events by outbound and closes the listener on cancel', async () => {
    const { controller, close, send, update, probe } = await startMonitor()
    const url = 'https://login.tailscale.com/a/example'
    send(oldPrefix + 'set exit node failed: invalid node')
    send(prefix + prompt + url)
    send(oldPrefix + 'Switching ipn state Running -> Stopped')
    await probe()
    expect(update).toHaveBeenCalledExactlyOnceWith({
      state: 'login',
      url,
      exitFailed: false,
    })
    expect(delayProxyByName).not.toHaveBeenCalled()
    expect(MihomoWebSocket.connect_logs).toHaveBeenCalledOnce()
    controller.abort()
    expect(close).toHaveBeenCalledOnce()
    send(prefix + 'Switching ipn state Starting -> Running')
    expect(update).toHaveBeenCalledOnce()
  })

  it.each(['silent', 'error'])(
    'subscribes to the replacement core before probing after %s disconnection',
    async (kind) => {
      const { controller, send, fail, close, update, probe } =
        await startMonitor()
      const replacement = queueSocket()
      if (kind === 'error') fail()
      const url = 'https://login.tailscale.com/a/replacement'
      vi.mocked(delayProxyByName).mockImplementationOnce(async () => {
        replacement.send(prefix + prompt + url)
        send(prefix + 'Switching ipn state Running -> Stopped')
        return { delay: 1 }
      })
      await probe()
      expect(close).toHaveBeenCalledOnce()
      expect(delayProxyByName).toHaveBeenCalledExactlyOnceWith(
        'verge-tailscale-17',
        'http://100.100.100.100/',
        5000,
      )
      expect(update).toHaveBeenCalledExactlyOnceWith({
        state: 'login',
        url,
        exitFailed: false,
      })
      controller.abort()
      expect(replacement.close).toHaveBeenCalledOnce()
    },
  )

  it('does not overwrite a more recent stop with a delayed probe result', async () => {
    const { controller, update, probe } = await startMonitor()
    const socket = queueSocket()
    vi.mocked(delayProxyByName).mockImplementationOnce(async () => {
      socket.send(prefix + 'Switching ipn state Starting -> Running')
      socket.send(prefix + 'Switching ipn state Running -> Stopped')
      return { delay: 1 }
    })
    await probe()
    expect(update).toHaveBeenLastCalledWith({
      state: 'unknown',
      exitFailed: false,
    })
    controller.abort()
  })

  it('keeps an exit error separate from the current tailnet connection', async () => {
    const { controller, update, probe } = await startMonitor()
    const socket = queueSocket()
    vi.mocked(delayProxyByName).mockImplementationOnce(async () => {
      socket.send(prefix + 'set exit node failed: not advertising an exit node')
      socket.send(prefix + 'Switching ipn state Starting -> Running')
      return { delay: 1 }
    })
    await probe()
    expect(update).toHaveBeenLastCalledWith({
      state: 'connected',
      exitFailed: true,
    })
    controller.abort()
  })
})
