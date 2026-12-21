import { getCurrentWindow } from '@tauri-apps/api/window'
import { useSyncExternalStore } from 'react'

const isDocumentVisible = () =>
  typeof document === 'undefined' || document.visibilityState === 'visible'

let visible = isDocumentVisible()
const listeners = new Set<() => void>()
let activeCleanup: (() => void) | null = null

const setVisible = (next: boolean) => {
  if (visible === next) return
  visible = next
  listeners.forEach((listener) => listener())
}

const startTracking = () => {
  let active = true
  let visibilityTimer: ReturnType<typeof setTimeout> | null = null
  const appWindow = getCurrentWindow()

  const updateVisible = async () => {
    const windowVisible = await appWindow.isVisible().catch(() => true)
    if (active) {
      setVisible(isDocumentVisible() && windowVisible)
    }
  }

  const updateVisibleSoon = () => {
    if (visibilityTimer) {
      window.clearTimeout(visibilityTimer)
    }
    visibilityTimer = window.setTimeout(() => {
      visibilityTimer = null
      void updateVisible()
    }, 50)
  }

  const handleVisibleEvent = () => {
    void updateVisible()
  }

  const handlePointerDown = () => setVisible(true)

  document.addEventListener('pointerdown', handlePointerDown)
  document.addEventListener('visibilitychange', handleVisibleEvent)
  window.addEventListener('focus', handleVisibleEvent)

  const unlistenFocusChanged = appWindow.onFocusChanged(() => {
    if (active) {
      updateVisibleSoon()
    }
  })
  const unlistenCloseRequested = appWindow.onCloseRequested(() => {
    if (!active) return
    setVisible(false)
    updateVisibleSoon()
  })
  void updateVisible()

  return () => {
    active = false
    if (visibilityTimer) {
      window.clearTimeout(visibilityTimer)
      visibilityTimer = null
    }
    document.removeEventListener('pointerdown', handlePointerDown)
    document.removeEventListener('visibilitychange', handleVisibleEvent)
    window.removeEventListener('focus', handleVisibleEvent)
    void unlistenFocusChanged.then((unlisten) => unlisten())
    void unlistenCloseRequested.then((unlisten) => unlisten())
  }
}

const subscribe = (listener: () => void) => {
  if (listeners.size === 0) {
    visible = isDocumentVisible()
    activeCleanup = startTracking()
  }
  listeners.add(listener)

  return () => {
    listeners.delete(listener)
    if (listeners.size === 0) {
      activeCleanup?.()
      activeCleanup = null
    }
  }
}

const getSnapshot = () => visible

export const useVisibility = () => useSyncExternalStore(subscribe, getSnapshot)
