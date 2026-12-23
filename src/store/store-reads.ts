import {
  getPendingFailures,
  getRuntimeState,
  getSidecarFailure,
  type PendingFailure,
  type RunState,
} from '@/services/cmds'

import type { AppStoreAction } from './app-state'

export const createStoreReads = (
  dispatch: (action: AppStoreAction) => void,
) => {
  let runRevision = 0
  let failureRevision = 0
  let current: RunState | null = null
  let latestRead: Promise<RunState> | null = null
  let pendingFailures: readonly PendingFailure[] | null = null
  const failureListeners = new Set<
    (failures: readonly PendingFailure[] | null) => void
  >()

  const subscribePendingFailures = (
    listener: (failures: readonly PendingFailure[] | null) => void,
  ) => {
    failureListeners.add(listener)
    if (pendingFailures !== null) listener(pendingFailures)
    return () => {
      failureListeners.delete(listener)
    }
  }

  const publishRunState = (runState: RunState): void => {
    current = runState
    dispatch({ type: 'runState/loaded', runState })
  }

  const acceptRunState = (runState: RunState) => {
    runRevision += 1
    latestRead = null
    publishRunState(runState)
  }

  const readRunState = (): Promise<RunState> => {
    const revision = ++runRevision
    const read: Promise<RunState> = getRuntimeState().then((runState) => {
      if (revision === runRevision) publishRunState(runState)
      if (latestRead && latestRead !== read) return latestRead
      return current ?? runState
    })
    latestRead = read
    return read
  }

  const readPendingFailures = () => {
    const revision = ++failureRevision
    pendingFailures = null
    for (const listener of failureListeners) listener(null)
    getSidecarFailure()
      .then((snapshot) => {
        if (revision === failureRevision) {
          dispatch({ type: 'sidecarFailure/loaded', snapshot })
        }
      })
      .catch((error) => {
        console.warn('[app-store] Sidecar failure could not be read:', error)
      })
    getPendingFailures()
      .then((failures) => {
        if (revision === failureRevision) {
          pendingFailures = failures
          dispatch({ type: 'pendingFailures/loaded', failures })
          for (const listener of failureListeners) listener(failures)
        }
      })
      .catch((error) => {
        if (revision === failureRevision) {
          pendingFailures = null
        }
        console.warn('[app-store] pending failures could not be read:', error)
      })
  }

  return {
    acceptRunState,
    readRunState,
    readPendingFailures,
    subscribePendingFailures,
    invalidate: () => {
      runRevision += 1
      failureRevision += 1
      pendingFailures = null
      for (const listener of failureListeners) listener(null)
      latestRead = null
    },
  }
}
