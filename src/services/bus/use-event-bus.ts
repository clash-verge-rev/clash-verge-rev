import { listen, type UnlistenFn } from '@tauri-apps/api/event'
import { getCurrentWindow } from '@tauri-apps/api/window'
import { useEffect } from 'react'

import { revalidateQueries } from '@/services/query-client'
import { useAppDispatch, useAppReads } from '@/store/app-store-context'

import { createEventBus } from './create-bus-handlers'

function subscribeHandlers<Payloads>(
  handlers: { [Name in keyof Payloads]: (payload: Payloads[Name]) => void },
  register: (unlisten: UnlistenFn) => void,
) {
  const registrations = []
  for (const name in handlers) {
    registrations.push(
      listen<Payloads[typeof name]>(name, ({ payload }) =>
        handlers[name](payload),
      ).then(register),
    )
  }
  return registrations
}

export const useEventBus = (
  handleNotice: (payload: [string, string]) => void,
) => {
  const dispatch = useAppDispatch()
  const reads = useAppReads()

  useEffect(() => {
    const revalidateKeys = (keys: readonly string[]) => {
      void revalidateQueries(keys.map((key) => [key]))
    }
    const { readPendingFailures } = reads
    const readRunState = () => {
      void reads.readRunState().catch(() => {})
    }

    const bus = createEventBus({
      dispatch,
      handleNotice,
      revalidateKeys,
      readPendingFailures,
      readRunState,
    })

    let disposed = false
    const unlisteners: UnlistenFn[] = []
    const registrations = subscribeHandlers(bus.handlers, (unlisten) => {
      if (disposed) unlisten()
      else unlisteners.push(unlisten)
    })

    void Promise.all(registrations).then(() => {
      if (disposed) return
      bus.onSubscribed()
    })

    const unlistenFocus = getCurrentWindow().onFocusChanged(({ payload }) => {
      if (payload) bus.onWindowFocus()
    })

    return () => {
      disposed = true
      for (const unlisten of unlisteners.splice(0)) unlisten()
      void unlistenFocus.then((unlisten) => unlisten())
    }
  }, [dispatch, handleNotice, reads])
}
