/* eslint-disable @eslint-react/set-state-in-effect */
import { useCallback, useEffect, useState } from 'react'

import { showNotice } from '@/services/notice-service'

interface UseEditorDocumentOptions {
  open: boolean
  load: () => Promise<string>
}

export const useEditorDocument = ({ open, load }: UseEditorDocumentOptions) => {
  const [value, setValue] = useState('')
  const [savedValue, setSavedValue] = useState('')
  const [loading, setLoading] = useState(true)

  const resetDocumentState = useCallback(() => {
    setValue('')
    setSavedValue('')
    setLoading(true)
  }, [])

  const applyLoadedValue = useCallback(
    (nextValue: string | null | undefined) => {
      const normalized = nextValue ?? ''
      setValue(normalized)
      setSavedValue(normalized)
      return normalized
    },
    [],
  )

  const reload = useCallback(async () => {
    setLoading(true)
    try {
      return applyLoadedValue(await load())
    } catch (error) {
      showNotice.error(error)
      throw error
    } finally {
      setLoading(false)
    }
  }, [applyLoadedValue, load])

  useEffect(() => {
    let cancelled = false
    resetDocumentState()

    if (!open) return

    load()
      .then((nextValue) => {
        if (cancelled) return
        applyLoadedValue(nextValue)
      })
      .catch((error) => {
        if (!cancelled) showNotice.error(error)
      })
      .finally(() => {
        if (!cancelled) setLoading(false)
      })

    return () => {
      cancelled = true
    }
  }, [applyLoadedValue, load, open, resetDocumentState])

  const markSaved = useCallback((nextValue: string) => {
    setSavedValue(nextValue)
  }, [])

  const dirty = value !== savedValue

  return {
    value,
    setValue,
    savedValue,
    loading,
    dirty,
    markSaved,
    reload,
  }
}
