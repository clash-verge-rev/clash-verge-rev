import { useEffect, useState } from 'react'

import { readProfileFile, saveProfileFile } from '@/services/cmds'
import { mutate } from '@/services/mutate'
import { showNotice } from '@/services/notice-service'

interface UseEditorDocumentOptions {
  open: boolean
  setOpen: (open: boolean) => void
  fileUid: string
  onSave?: (prev: string, curr: string) => void
}

export const useEditorDocument = ({
  open,
  setOpen,
  fileUid,
  onSave,
}: UseEditorDocumentOptions) => {
  const [value, setValue] = useState('')
  const [savedValue, setSavedValue] = useState('')
  const [loading, setLoading] = useState(true)
  const [seenSource, setSeenSource] = useState(() => ({ fileUid, open }))

  // Reset when the document source changes; adjusting state during render is
  // the supported pattern: https://react.dev/reference/react/useState#storing-information-from-previous-renders
  if (seenSource.open !== open || seenSource.fileUid !== fileUid) {
    setSeenSource({ fileUid, open })
    setValue('')
    setSavedValue('')
    setLoading(true)
  }

  useEffect(() => {
    if (!open) return

    let cancelled = false
    readProfileFile(fileUid)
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
  }, [fileUid, open, setOpen])

  const save = async () => {
    const result = await mutate(() => saveProfileFile(fileUid, value), {
      id: `save-profile-file:${fileUid}`,
      errorNotice: false,
    })
    if (!result.ok || !result.value) return false
    onSave?.(savedValue, value)
    setSavedValue(value)
    return true
  }

  const dirty = value !== savedValue

  return {
    value,
    setValue,
    loading,
    dirty,
    save,
  }
}
