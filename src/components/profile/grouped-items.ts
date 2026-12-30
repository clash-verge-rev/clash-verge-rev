import { useMemo } from 'react'

type Category = 'prepend' | 'original' | 'append'

export interface GroupedVirtualItem<T> {
  id: string
  category: Category
  index: number
  item: T
}

function buildGroupedItems<T>(
  category: Category,
  list: T[],
  matches: (item: T) => boolean,
) {
  const items: GroupedVirtualItem<T>[] = []
  list.forEach((item, index) => {
    if (matches(item)) {
      items.push({ id: `${category}:${index}`, category, index, item })
    }
  })
  return items
}

export function useGroupedItems<T>(
  prepend: T[],
  original: T[],
  append: T[],
  matches: (item: T) => boolean,
) {
  const fixed = useMemo(
    () => buildGroupedItems('original', original, matches),
    [original, matches],
  )
  return useMemo(
    () => [
      ...buildGroupedItems('prepend', prepend, matches),
      ...fixed,
      ...buildGroupedItems('append', append, matches),
    ],
    [prepend, fixed, append, matches],
  )
}

export function getGroupedMove<T>(
  snapshot: GroupedVirtualItem<T>[],
  items: GroupedVirtualItem<T>[],
  id: string | number,
) {
  const source = snapshot.find((entry) => entry.id === id)
  const index = items.findIndex((entry) => entry.id === id)
  const target = index < 0 ? undefined : snapshot.at(index)
  if (
    !source ||
    !target ||
    source === target ||
    source.category === 'original' ||
    source.category !== target.category
  )
    return
  return { category: source.category, from: source.index, to: target.index }
}
