/* eslint-disable @eslint-react/set-state-in-effect */
import { useEffect, useState } from 'react'

import { showNotice } from '@/services/notice-service'

interface UseEditorDocumentOptions {
  open: boolean
  setOpen: (open: boolean) => void
  load: () => Promise<string>
}

export const useEditorDocument = ({
  open,
  setOpen,
  load,
}: UseEditorDocumentOptions) => {
  const [value, setValue] = useState('')
  const [savedValue, setSavedValue] = useState('')
  const [loading, setLoading] = useState(true)

  useEffect(() => {
    let cancelled = false
    setValue('')
    setSavedValue('')
    setLoading(true)

    if (!open) return

    load()
      .then((nextValue) => {
        if (cancelled) return
        const normalized = nextValue ?? ''
        setValue(normalized)
        setSavedValue(normalized)
        setLoading(false)
      })
      .catch((error) => {
        if (cancelled) return
        setOpen(false)
        showNotice.error(error)
      })

    return () => {
      cancelled = true
    }
  }, [load, open, setOpen])

  const dirty = value !== savedValue

  return {
    value,
    setValue,
    savedValue,
    loading,
    dirty,
    markSaved: setSavedValue,
  }
}
