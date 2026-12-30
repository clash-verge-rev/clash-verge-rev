import { useIconCache } from '@/hooks/use-icon-cache'
import type { ProfileRow } from '@/utils/yaml'

import { SequenceItem } from './sequence-item'

interface Props {
  type: 'prepend' | 'original' | 'delete' | 'append'
  group: ProfileRow
  onDelete: () => void
}

export const GroupItem = ({ type, group, onDelete }: Props) => {
  const icon = group.icon
  const iconCachePath = useIconCache({
    icon,
    cacheKey: group.name.replaceAll(' ', ''),
  })
  const iconSrc = icon?.trim().startsWith('http')
    ? iconCachePath === ''
      ? icon
      : iconCachePath
    : icon?.trim().startsWith('data')
      ? icon
      : icon?.trim().startsWith('<svg')
        ? `data:image/svg+xml;charset=utf-8,${encodeURIComponent(icon)}`
        : undefined

  return (
    <SequenceItem
      type={type}
      name={group.name}
      itemType={group.type}
      onDelete={onDelete}
      iconSrc={iconSrc}
    />
  )
}
