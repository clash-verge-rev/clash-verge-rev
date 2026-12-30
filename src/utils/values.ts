import type { JsonValue } from '@/services/bindings'

export const isRecord = (value: unknown): value is Record<string, unknown> =>
  typeof value === 'object' && value !== null && !Array.isArray(value)

export const isStringList = (value: unknown): value is string[] =>
  Array.isArray(value) && value.every((entry) => typeof entry === 'string')

export const isOpaqueSource = (
  value: JsonValue | undefined,
): value is string | number | boolean | { [x: string]: JsonValue } =>
  value !== null && value !== undefined && !Array.isArray(value)

export function jsonValueText(value: JsonValue | undefined): string {
  if (Array.isArray(value))
    return value
      .map((item) => (item === null ? '' : jsonValueText(item)))
      .join(',')
  if (typeof value === 'object' && value !== null) {
    if (Object.hasOwn(value, 'toString'))
      throw new TypeError('Cannot convert object to primitive value')
    return Object.prototype.toString.call(value)
  }
  return String(value)
}

export const stringValue = (value: unknown) =>
  typeof value === 'string' ? value : undefined

export const booleanValue = (value: unknown) =>
  typeof value === 'boolean' ? value : undefined

export const numberValue = (value: unknown) =>
  typeof value === 'number' ? value : undefined

export const stringEntries = (value: JsonValue | undefined) =>
  Array.isArray(value)
    ? value.filter((item) => typeof item === 'string')
    : undefined

export const jsonFields = (
  value: JsonValue | undefined,
): Partial<Record<string, JsonValue>> =>
  value !== null && typeof value === 'object' && !Array.isArray(value)
    ? value
    : {}

function isJsonValue(value: unknown): value is JsonValue {
  return (
    value === null ||
    typeof value === 'string' ||
    typeof value === 'number' ||
    typeof value === 'boolean' ||
    (Array.isArray(value)
      ? value.every(isJsonValue)
      : isRecord(value) && Object.values(value).every(isJsonValue))
  )
}
export function isJsonMapping(
  value: unknown,
): value is Record<string, JsonValue> {
  return isRecord(value) && Object.values(value).every(isJsonValue)
}
