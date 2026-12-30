import type { ProxyRow } from '@/utils/yaml'

import { SequenceItem } from './sequence-item'

interface Props {
  type: 'prepend' | 'original' | 'delete' | 'append'
  proxy: ProxyRow & { name: string }
  onDelete: () => void
}

export const ProxyItem = ({ type, proxy, onDelete }: Props) => (
  <SequenceItem
    type={type}
    name={proxy.name}
    itemType={proxy.type}
    onDelete={onDelete}
    title={proxy.name}
  />
)
