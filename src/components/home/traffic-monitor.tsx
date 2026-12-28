import { getCurrentWindow } from '@tauri-apps/api/window'
import { useEffect, useRef } from 'react'
import { MihomoWebSocket, type Traffic } from 'tauri-plugin-mihomo-api'

import { useMihomoWsSubscription } from '@/hooks/use-mihomo-ws-subscription'
import { getProxyView } from '@/services/cmds'
import { useQuery } from '@/services/query-client'
import { memberDetails } from '@/types/proxy-view'
import parseTraffic from '@/utils/parse-traffic'
import { resolveChain } from '@/utils/proxy-chain-levels'

const params = new URLSearchParams(location.hash.slice(1))
const groupName = params.get('group')
const monitor = getCurrentWindow()

const readSelection = async () => {
  const view = await getProxyView()
  const group =
    view.global?.name === groupName
      ? view.global
      : view.groups.find((item) => item.name === groupName)
  const current = group && resolveChain(view, group).at(-1)?.current
  const details = current && memberDetails(current.member)
  return { name: details?.name, delay: details?.history.at(-1)?.delay }
}

const rate = (bytes?: number) =>
  bytes === undefined ? '—' : `${parseTraffic(bytes).join(' ')}/s`

export const TrafficMonitor = () => {
  const lastFrameRef = useRef(0)
  const selection = useQuery({
    queryKey: ['monitor', groupName],
    queryFn: readSelection,
    refetchInterval: 10000,
    retryDelay: 10000,
  })
  const { name, delay } = selection.error ? {} : (selection.data ?? {})

  const { response, refresh } = useMihomoWsSubscription<
    Traffic | null,
    Traffic
  >({
    subscriptionKey: 'monitorTraffic',
    fallbackData: null,
    connect: () => MihomoWebSocket.connect_traffic(),
    setupHandlers: ({ next }) => ({
      onConnected: () => {
        lastFrameRef.current = Date.now()
      },
      handleMessage: (frame) => {
        lastFrameRef.current = Date.now()
        next(frame)
      },
    }),
  })
  const traffic = response.data

  // A main window reload clears the core's sockets across all webviews.
  useEffect(() => {
    const timer = window.setInterval(() => {
      if (lastFrameRef.current && Date.now() - lastFrameRef.current > 5000) {
        lastFrameRef.current = 0
        refresh()
      }
    }, 5000)
    return () => window.clearInterval(timer)
  }, [refresh])

  return (
    <main data-tauri-drag-region>
      <header>
        <span data-tauri-drag-region title={groupName ?? ''}>
          {groupName}
        </span>
        <button
          type="button"
          aria-label={params.get('close') ?? undefined}
          onClick={() => void monitor.close()}
        >
          ×
        </button>
      </header>
      <section>
        <strong data-tauri-drag-region title={name}>
          {name ?? '—'}
        </strong>
        <small>{delay ? `${delay} ms` : '—'}</small>
      </section>
      <footer>
        <span>
          <b>↑</b> {rate(traffic?.up)}
        </span>
        <span>
          <b>↓</b> {rate(traffic?.down)}
        </span>
      </footer>
    </main>
  )
}
