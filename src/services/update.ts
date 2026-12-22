import {
  check,
  type CheckOptions,
  type Update,
} from '@tauri-apps/plugin-updater'

export const checkForUpdate = async (
  options?: CheckOptions,
): Promise<Update | null> => {
  return check(options ?? {})
}
