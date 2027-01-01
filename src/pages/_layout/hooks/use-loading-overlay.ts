import { useEffect } from 'react'

import { hideInitialOverlay } from '../utils'

export const useLoadingOverlay = () => {
  useEffect(() => {
    const timer = hideInitialOverlay()
    return () => {
      if (timer !== undefined) window.clearTimeout(timer)
    }
  }, [])
}
