import './assets/styles/index.scss'

import { ResizeObserver } from '@juggle/resize-observer'
import React from 'react'
import { createRoot } from 'react-dom/client'
import { RouterProvider } from 'react-router'
import { SWRConfig } from 'swr'
import { MihomoWebSocket } from 'tauri-plugin-mihomo-api'

import { BaseErrorBoundary } from './components/base'
import { router } from './pages/_routers'
import { preloadHomePageCards } from './pages/home'
import { AppDataProvider } from './providers/app-data-provider'
import { WindowProvider } from './providers/window'
import { FALLBACK_LANGUAGE, initializeLanguage } from './services/i18n'
import {
  preloadAppData,
  resolveThemeMode,
  getPreloadConfig,
} from './services/preload'
import { swrConfig } from './services/query-client'
import { ThemeModeProvider, UpdateStateProvider } from './services/states'
import { clearLegacyWebdavStatus } from './services/webdav-status'
import { AppStoreProvider } from './store/app-store'
import { disableWebViewShortcuts } from './utils/disable-webview-shortcuts'

if (typeof window.ResizeObserver === 'undefined') {
  window.ResizeObserver = ResizeObserver
}

const mainElementId = 'root'
const container = document.getElementById(mainElementId)

if (!container) {
  throw new Error(`No container '${mainElementId}' found to render application`)
}

disableWebViewShortcuts()

const initializeApp = (initialThemeMode: 'light' | 'dark') => {
  const root = createRoot(container)
  root.render(
    <React.StrictMode>
      <ThemeModeProvider initialState={initialThemeMode}>
        <AppStoreProvider>
          <UpdateStateProvider>
            <BaseErrorBoundary>
              <SWRConfig value={swrConfig}>
                <WindowProvider>
                  <AppDataProvider>
                    <RouterProvider router={router} />
                  </AppDataProvider>
                </WindowProvider>
              </SWRConfig>
            </BaseErrorBoundary>
          </UpdateStateProvider>
        </AppStoreProvider>
      </ThemeModeProvider>
    </React.StrictMode>,
  )
}

const bootstrap = async () => {
  clearLegacyWebdavStatus()
  const appDataPromise = preloadAppData()
  void preloadHomePageCards()

  const { initialThemeMode } = await appDataPromise
  initializeApp(initialThemeMode)
}

bootstrap().catch((error) => {
  console.error(
    '[main.tsx] App bootstrap failed, falling back to default language:',
    error,
  )
  initializeLanguage(FALLBACK_LANGUAGE)
    .catch((fallbackError) => {
      console.error(
        '[main.tsx] Fallback language initialization failed:',
        fallbackError,
      )
    })
    .finally(() => {
      initializeApp(resolveThemeMode(getPreloadConfig()))
    })
})

window.addEventListener('error', (event) => {
  console.error('[main.tsx] Global error:', event.error)
})

window.addEventListener('unhandledrejection', (event) => {
  console.error('[main.tsx] Unhandled promise rejection:', event.reason)
})

window.addEventListener('beforeunload', () => {
  MihomoWebSocket.cleanupAll().catch(console.warn)
})

window.addEventListener('DOMContentLoaded', () => {
  MihomoWebSocket.cleanupAll().catch(console.warn)
})
