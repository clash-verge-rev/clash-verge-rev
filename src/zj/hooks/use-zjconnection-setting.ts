// ZJ 定制：ZJ连接页的布局设置，存在 profiles/zj-settings.json（不和官方页面共用）
import { useZjSetting } from '@/zj/settings/zj-settings'

const defaultConnectionSetting: IConnectionSetting = { layout: 'table' }

const isConnectionSetting = (value: unknown): value is IConnectionSetting =>
  !!value &&
  typeof value === 'object' &&
  ['table', 'list'].includes((value as IConnectionSetting).layout)

export const useZjConnectionSetting = () =>
  useZjSetting('zjconnections.setting', defaultConnectionSetting, isConnectionSetting)
