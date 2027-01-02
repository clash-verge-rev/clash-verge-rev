import { useCallback, useRef } from 'react'

import { getProfiles } from '@/services/cmds'
import { profilesQueryKey } from '@/services/profiles'
import { useQuery } from '@/services/query-client'
import { debugLog } from '@/utils/debug'

export const useProfiles = () => {
  const {
    data: profiles,
    refetch,
    error,
    isFetching: isValidating,
  } = useQuery({
    queryKey: profilesQueryKey,
    queryFn: async () => {
      const data = await getProfiles()
      debugLog(
        '[useProfiles] 配置数据更新成功，配置数量:',
        data.items?.length || 0,
      )
      return data
    },
    refetchOnWindowFocus: false,
    refetchOnReconnect: false,
    staleTime: 500,
    retry: 3,
    retryDelay: 1000,
    refetchInterval: false,
  })

  const refetchRef = useRef(refetch)
  refetchRef.current = refetch
  const mutateProfiles = useCallback(async () => {
    await refetchRef.current()
  }, [])

  return {
    profiles,
    current: profiles?.items?.find((p) => p.uid === profiles.current),
    mutateProfiles,
    isLoading: isValidating,
    error,
    isStale: !profiles && !error && !isValidating,
  }
}
