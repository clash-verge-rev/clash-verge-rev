import { useRef, useState } from 'react'
import {
  updateProxyProvider,
  updateRuleProvider,
} from 'tauri-plugin-mihomo-api'

import { useAppRefreshers } from '@/providers/app-data-context'
import { syncRuntimeProviders } from '@/services/cmds'
import { mutate } from '@/services/mutate'
import { showNotice } from '@/services/notice-service'

const messages = {
  proxy: {
    none: 'proxies.feedback.notifications.provider.none',
    updated: 'proxies.feedback.notifications.provider.updateSuccess',
    failed: 'proxies.feedback.notifications.provider.updateFailed',
    error: 'proxies.feedback.notifications.provider.genericError',
    all: 'proxies.feedback.notifications.provider.allUpdated',
  },
  rule: {
    none: 'rules.feedback.notifications.provider.none',
    updated: 'rules.feedback.notifications.provider.updateSuccess',
    failed: 'rules.feedback.notifications.provider.updateFailed',
    error: 'rules.feedback.notifications.provider.genericError',
    all: 'rules.feedback.notifications.provider.allUpdated',
  },
} as const

export function useProviderUpdates(
  kind: 'rule' | 'proxy',
  getNames: () => string[],
) {
  const { refreshProxy, refreshRules, refreshRuleProviders } =
    useAppRefreshers()
  const [updating, setUpdating] = useState<Set<string>>(() => new Set())
  const pendingRef = useRef<{ names: Set<string>; all: boolean } | null>(null)
  const notice = messages[kind]
  const update = kind === 'rule' ? updateRuleProvider : updateProxyProvider

  const enqueue = async (name?: string) => {
    const names = name === undefined ? getNames() : [name]
    if (!names.length) {
      showNotice.info(notice.none)
      return
    }
    const active = pendingRef.current
    const batch = active ?? { names: new Set<string>(), all: false }
    for (const key of names) batch.names.add(key)
    batch.all ||= name === undefined
    setUpdating(new Set(batch.names))
    if (active) return

    pendingRef.current = batch
    const successes: string[] = []
    const failures: { name: string; message: string }[] = []
    let needsRefresh = false
    let refreshFailed = false
    for (const key of batch.names) {
      try {
        await mutate(() => update(key), {
          id: `update-${kind}-provider-${key}`,
          errorNotice: false,
        })
        successes.push(key)
        needsRefresh = true
      } catch (error) {
        failures.push({ name: key, message: String(error) })
      }
      if (
        !needsRefresh ||
        successes.length + failures.length < batch.names.size
      )
        continue
      needsRefresh = false
      const results = await Promise.allSettled([
        mutate(syncRuntimeProviders, {
          id: 'sync-runtime-providers',
          errorNotice: false,
        }),
        ...(kind === 'rule'
          ? [refreshRules(), refreshRuleProviders()]
          : [refreshProxy()]),
      ])
      const failed = results.find((result) => result.status === 'rejected')
      if (failed) {
        refreshFailed = true
        showNotice.error(notice.error, { message: String(failed.reason) })
      }
    }
    pendingRef.current = null
    setUpdating(new Set())
    if (failures.length === 1) {
      showNotice.error(notice.failed, failures[0])
    } else if (failures.length) {
      showNotice.error(notice.error, {
        message: failures
          .map(({ name, message }) => `${name}: ${message}`)
          .join('\n'),
      })
    }
    if (!successes.length || refreshFailed) return
    if (batch.all && !failures.length) {
      showNotice.success(notice.all)
    } else if (!batch.all) {
      showNotice.success(notice.updated, { name: successes.join(', ') })
    }
  }

  return {
    updating,
    updateProvider: (name: string) => enqueue(name),
    updateAllProviders: () => enqueue(),
  }
}
