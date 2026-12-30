import { removeStorageItem } from '@/hooks/use-local-storage'

export type WebdavStatus = 'unknown' | 'ready' | 'failed'

let cached: { signature: string; status: WebdavStatus } | undefined

export function clearLegacyWebdavStatus() {
  try {
    removeStorageItem('webdav_status_cache')
  } catch {
    console.warn('Could not remove the legacy WebDAV status cache')
  }
}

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

export const getWebdavStatus = (signature: string): WebdavStatus =>
  cached?.signature === signature ? cached.status : 'unknown'

export const setWebdavStatus = (signature: string, status: WebdavStatus) => {
  cached = signature && status !== 'unknown' ? { signature, status } : undefined
}
