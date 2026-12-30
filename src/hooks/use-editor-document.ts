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
  const [seenSource, setSeenSource] = useState(() => ({ load, open }))

  // Reset when the document source changes; adjusting state during render is
  // the supported pattern: https://react.dev/reference/react/useState#storing-information-from-previous-renders
  if (seenSource.open !== open || seenSource.load !== load) {
    setSeenSource({ load, open })
    setValue('')
    setSavedValue('')
    setLoading(true)
  }

  useEffect(() => {
    if (!open) return

    let cancelled = false
    load()
      .then((nextValue) => {
        if (cancelled) return
        setValue(nextValue)
        setSavedValue(nextValue)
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
