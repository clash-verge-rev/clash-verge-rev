import * as yaml from 'js-yaml'
import { type SetStateAction, useCallback, useEffect, useState } from 'react'

import { readProfileFile } from '@/services/cmds'
import { showNotice } from '@/services/notice-service'
import { parseYamlSafe } from '@/utils/yaml'

interface Sequences<T> {
  prepend: T[]
  append: T[]
  delete: (string | null)[]
}

export function useSequenceDraft<T>(
  property: string,
  normalize: (
    config: Record<string, unknown> | null,
  ) => Sequences<T> | undefined,
) {
  const [prevData, setPrevData] = useState<string>()
  const empty: Sequences<T> = { prepend: [], append: [], delete: [] }
  const [draft, setDraft] = useState(() => ({
    sequences: empty,
    visualization: true,
    text: '',
    dirty: false,
  }))

  const loadDraft = useCallback(
    (text: string) => {
      const config = parseYamlSafe(text)
      const validLists =
        config !== undefined &&
        [config?.prepend, config?.append, config?.delete].every(
          (list) => !list || Array.isArray(list),
        )
      const sequences = validLists ? normalize(config) : undefined
      setDraft({
        sequences: sequences ?? { prepend: [], append: [], delete: [] },
        visualization: sequences !== undefined,
        text,
        dirty: false,
      })
    },
    [normalize],
  )

  useEffect(() => {
    let cancelled = false
    readProfileFile(property)
      .then((text) => {
        if (cancelled) return
        loadDraft(text)
        setPrevData(text)
      })
      .catch((error) => {
        if (!cancelled) showNotice.error(error)
      })
    return () => {
      cancelled = true
    }
  }, [loadDraft, property])

  const updateSequence =
    <K extends keyof Sequences<T>>(key: K) =>
    (update: SetStateAction<Sequences<T>[K]>) => {
      setDraft((current) => {
        if (!current.visualization) return current
        const list = current.sequences[key]
        const next = typeof update === 'function' ? update(list) : update
        if (next === list) return current
        return {
          ...current,
          sequences: { ...current.sequences, [key]: next },
          dirty: true,
        }
      })
    }

  const getDraftText = () =>
    draft.dirty ? yaml.dump(draft.sequences, { forceQuotes: true }) : draft.text

  const handleVisualizationToggle = () => {
    if (!draft.visualization) {
      loadDraft(draft.text)
      return
    }
    try {
      setDraft({
        ...draft,
        visualization: false,
        text: getDraftText(),
        dirty: false,
      })
    } catch (error) {
      showNotice.error(error)
    }
  }

  return {
    prevData,
    ready: prevData !== undefined,
    getDraftText,
    handleVisualizationToggle,
    visualization: draft.visualization,
    currData: draft.text,
    setCurrData: (text: string) => setDraft({ ...draft, text }),
    prependSeq: draft.sequences.prepend,
    appendSeq: draft.sequences.append,
    deleteSeq: draft.sequences.delete,
    setPrependSeq: updateSequence('prepend'),
    setAppendSeq: updateSequence('append'),
    setDeleteSeq: updateSequence('delete'),
  }
}
