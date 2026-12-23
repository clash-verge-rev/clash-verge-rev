import {
  isLocalStorageDefined,
  readStorageItem,
  removeStorageItem,
  writeStorageItem,
} from '@/hooks/use-local-storage'
import { isRecord } from '@/utils/values'

export type WebdavStatus = 'unknown' | 'ready' | 'failed'

interface WebdavStatusCache {
  signature: string
  status: WebdavStatus
  updatedAt: number
}

const WEBDAV_STATUS_KEY = 'webdav_status_cache'

export const buildWebdavSignature = (
  verge?: Pick<
    IVergeConfig,
    'webdav_url' | 'webdav_username' | 'webdav_password'
  > | null,
) => {
  const url = verge?.webdav_url?.trim() ?? ''
  const username = verge?.webdav_username?.trim() ?? ''
  const password = verge?.webdav_password ?? ''

  if (!url && !username && !password) return ''

  return JSON.stringify([url, username, password])
}

const canUseStorage = () => isLocalStorageDefined()

export const getWebdavStatus = (signature: string): WebdavStatus => {
  if (!signature || !canUseStorage()) return 'unknown'

  const raw = readStorageItem(WEBDAV_STATUS_KEY)
  if (!raw) return 'unknown'

  try {
    const data: unknown = JSON.parse(raw)
    if (!isRecord(data) || !('signature' in data) || !('status' in data))
      return 'unknown'
    if (data.signature !== signature) return 'unknown'
    return data.status === 'ready' || data.status === 'failed'
      ? data.status
      : 'unknown'
  } catch {
    return 'unknown'
  }
}

export const setWebdavStatus = (signature: string, status: WebdavStatus) => {
  if (!canUseStorage()) return
  if (!signature) {
    removeStorageItem(WEBDAV_STATUS_KEY)
    return
  }

  const payload: WebdavStatusCache = {
    signature,
    status,
    updatedAt: Date.now(),
  }

  writeStorageItem(WEBDAV_STATUS_KEY, JSON.stringify(payload))
}
