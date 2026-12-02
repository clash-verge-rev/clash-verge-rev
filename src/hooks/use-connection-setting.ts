import { useLocalStorage } from './use-local-storage'

const defaultConnectionSetting: IConnectionSetting = { layout: 'table' }

export const useConnectionSetting = () =>
  useLocalStorage<IConnectionSetting>(
    'connections-setting',
    defaultConnectionSetting,
  )
