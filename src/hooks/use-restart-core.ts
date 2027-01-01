import { useLockFn } from 'ahooks'
import { useState } from 'react'
import type { useTranslation } from 'react-i18next'

import { restartCore } from '@/services/cmds'
import { mutate } from '@/services/mutate'

export function useRestartCore(t: ReturnType<typeof useTranslation>['t']) {
  const [restarting, setRestarting] = useState(false)

  const onRestart = useLockFn(async () => {
    setRestarting(true)
    try {
      await mutate(restartCore, {
        id: 'restart-core',
        successNotice: t(
          'settings.feedback.notifications.clash.restartSuccess',
        ),
      })
    } catch {
    } finally {
      setRestarting(false)
    }
  })

  return { restarting, onRestart }
}
