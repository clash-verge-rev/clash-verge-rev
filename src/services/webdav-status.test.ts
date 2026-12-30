import { afterEach, expect, it, vi } from 'vitest'

import {
  buildWebdavSignature,
  clearLegacyWebdavStatus,
  getWebdavStatus,
  setWebdavStatus,
} from './webdav-status'

afterEach(() => {
  vi.unstubAllGlobals()
  vi.restoreAllMocks()
  setWebdavStatus('', 'unknown')
})

it('removes the legacy status without reading it', () => {
  const storage = { removeItem: vi.fn(), getItem: vi.fn() }
  vi.stubGlobal('localStorage', storage)
  clearLegacyWebdavStatus()
  expect(storage.removeItem).toHaveBeenCalledExactlyOnceWith(
    'webdav_status_cache',
  )
  expect(storage.getItem).not.toHaveBeenCalled()
})

it('keeps startup working when storage is unavailable', () => {
  vi.stubGlobal('localStorage', undefined)
  const warn = vi.spyOn(console, 'warn').mockImplementation(() => {})
  clearLegacyWebdavStatus()
  expect(warn).toHaveBeenCalledOnce()
  setWebdavStatus('test', 'ready')
  expect(getWebdavStatus('test')).toBe('ready')
})

it('keeps WebDAV status in memory for matching credentials only', () => {
  const storage = { getItem: vi.fn(), setItem: vi.fn() }
  vi.stubGlobal('localStorage', storage)
  const config = {
    webdav_url: 'https://example.invalid',
    webdav_username: 'test',
    webdav_password: 'synthetic',
  }
  const signature = buildWebdavSignature(config)
  setWebdavStatus(signature, 'failed')
  expect(storage.setItem).not.toHaveBeenCalled()
  expect(getWebdavStatus(signature)).toBe('failed')
  const changed = buildWebdavSignature({ ...config, webdav_password: 'new' })
  expect(getWebdavStatus(changed)).toBe('unknown')
  setWebdavStatus(changed, 'ready')
  expect(getWebdavStatus(changed)).toBe('ready')
  expect(getWebdavStatus(signature)).toBe('unknown')
  setWebdavStatus(changed, 'unknown')
  expect(getWebdavStatus(changed)).toBe('unknown')
  setWebdavStatus(changed, 'failed')
  setWebdavStatus('', 'unknown')
  expect(getWebdavStatus(changed)).toBe('unknown')
  expect(storage.getItem).not.toHaveBeenCalled()
  expect(storage.setItem).not.toHaveBeenCalled()
})
