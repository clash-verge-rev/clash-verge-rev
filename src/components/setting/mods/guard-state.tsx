import { createElement, isValidElement, ReactNode, useRef } from 'react'

import noop from '@/utils/noop'

interface Props<Value, Args extends unknown[]> {
  value: Value
  valueProps?: string
  onChangeProps?: string
  waitTime?: number
  onChange?: (value: Value) => void
  onFormat?: (...args: Args) => Value
  onGuard?: (value: Value, oldValue: Value) => Promise<void>
  onCatch?: (error: unknown) => void
  children: ReactNode
}

export function GuardState<T, Args extends unknown[]>(props: Props<T, Args>) {
  const {
    value,
    children,
    valueProps = 'value',
    onChangeProps = 'onChange',
    waitTime = 0,
    onGuard = noop,
    onCatch = noop,
    onChange = noop,
    onFormat,
  } = props

  const lockRef = useRef(false)
  const saveRef = useRef(value)
  const lastRef = useRef(0)
  const timeRef = useRef<ReturnType<typeof setTimeout>>(undefined)

  if (
    !isValidElement<Record<string, unknown> & { children?: ReactNode }>(
      children,
    )
  ) {
    return children
  }

  const change = async (format: () => T) => {
    if (lockRef.current) return
    lockRef.current = true

    try {
      const newValue = format()
      onChange(newValue)

      const now = Date.now()

      if (waitTime <= 0 || now - lastRef.current >= waitTime) {
        saveRef.current = value
      }

      lastRef.current = now

      if (waitTime <= 0) {
        await onGuard(newValue, value)
        lockRef.current = false
      } else {
        clearTimeout(timeRef.current)

        timeRef.current = setTimeout(async () => {
          try {
            await onGuard(newValue, saveRef.current)
          } catch (err) {
            onChange(saveRef.current)
            onCatch(err)
          } finally {
            lockRef.current = false
          }
        }, waitTime)
      }
    } catch (err) {
      onChange(saveRef.current)
      onCatch(err)
      lockRef.current = false
    }
  }
  const { children: nestedChildren, ...childProps } = children.props
  return createElement(
    children.type,
    {
      ...childProps,
      [valueProps]: value,
      [onChangeProps]: onFormat
        ? (...args: Args) => change(() => onFormat(...args))
        : (next: T) => change(() => next),
    },
    nestedChildren,
  )
}
