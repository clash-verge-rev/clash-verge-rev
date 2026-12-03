import { useLocalStorage } from './use-local-storage'

const defaultClashLog: IClashLog = {
  enable: true,
  logLevel: 'INFO',
  logFilter: 'all',
  logOrder: 'asc',
}

export const useClashLog = () =>
  useLocalStorage<IClashLog>('clash-log', defaultClashLog)
