import { getNetworkInterfacesInfo } from '@/services/cmds'
import { useQuery } from '@/services/query-client'

export const useNetworkInterfaces = () => {
  const { data, isFetching, isLoading } = useQuery({
    queryKey: ['getNetworkInterfacesInfo'],
    queryFn: getNetworkInterfacesInfo,
    refetchOnWindowFocus: false,
    refetchOnReconnect: false,
    placeholderData: [],
  })

  return {
    networkInterfaces: data || [],
    loading: isLoading || isFetching,
  }
}
