import { useCallback, useMemo, useState } from 'react'

import type { SearchState } from '@/components/base'
import { compileStringMatcher } from '@/utils/search-matcher'

const initialSearch: SearchState = {
  text: '',
  matchCase: false,
  matchWholeWord: false,
  useRegularExpression: false,
}

// ZJ 定制：独立的过滤条件存储，不和官方页面共用
const searches: Record<'zjconnections', SearchState> = {
  zjconnections: initialSearch,
}

const saveSearch = (page: keyof typeof searches, state: SearchState) => {
  searches[page] = state
}

export const useZjPageSearch = (page: keyof typeof searches) => {
  const [searchState, setSearchState] = useState(() => searches[page])
  const match = useMemo(
    () => compileStringMatcher(searchState.text, searchState).matcher,
    [searchState],
  )
  const onSearch = useCallback(
    (_match: (content: string) => boolean, state: SearchState) => {
      saveSearch(page, state)
      setSearchState(state)
    },
    [page],
  )

  return { searchState, match, onSearch }
}
