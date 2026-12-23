import { load } from 'js-yaml'

import { isRecord } from '@/utils/values'

import { debugLog } from './debug'

/**
 * 空文档返回 null，解析失败返回 undefined，且不抛出错误。
 */
export function parseYamlSafe(input: string) {
  if (
    input
      .split(/\r?\n/u)
      .every((line) => line.trim() === '' || line.trimStart().startsWith('#'))
  ) {
    return null
  }

  try {
    const parsedYaml: unknown = load(input)
    return parsedYaml == null
      ? null
      : isRecord(parsedYaml)
        ? parsedYaml
        : undefined
  } catch (e) {
    debugLog('parseYamlSafe failed', e)
    return undefined
  }
}

export const yamlList = (value: unknown): unknown[] =>
  Array.isArray(value) ? value : []

export interface ProfileRow {
  name: string
  type?: string | null
  icon?: string | null
}
export interface ProxyRow {
  name: string | 0 | false
  type?: string | null
}

export const isProxyRow = (value: unknown): value is ProxyRow =>
  isRecord(value) &&
  (typeof value.name === 'string' ||
    value.name === 0 ||
    value.name === false) &&
  (value.type == null || typeof value.type === 'string')

export const isProfileRow = (value: unknown): value is ProfileRow =>
  isRecord(value) &&
  typeof value.name === 'string' &&
  (value.type == null || typeof value.type === 'string') &&
  (value.icon == null || typeof value.icon === 'string')

export const policyName = (entry: unknown) =>
  typeof entry === 'string'
    ? entry
    : isRecord(entry) && typeof entry.name === 'string'
      ? entry.name
      : undefined

export const nonemptyPolicyNames = (value: unknown): string[] =>
  yamlList(value)
    .map(policyName)
    .filter(
      (name): name is string => typeof name === 'string' && name.length > 0,
    )

export function rowSequences<T>(
  config: Record<string, unknown> | null,
  accepts: (item: unknown) => item is T,
) {
  const prepend = yamlList(config?.prepend)
  const append = yamlList(config?.append)
  const isRow = (item: unknown) => item === null || accepts(item)
  if (!prepend.every(isRow) || !append.every(isRow)) return undefined
  return { prepend, append }
}
