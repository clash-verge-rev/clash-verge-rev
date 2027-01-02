import {
  findCurrentGroupMember,
  type InteractableProxyMemberOccurrence,
  type ProxyGroupView,
  type ProxyViewV1,
} from '@/types/proxy-view'

export interface ChainLevel {
  group: Pick<ProxyGroupView, 'name' | 'members' | 'fixed'>
  current?: InteractableProxyMemberOccurrence
}

export const SELECTABLE_GROUP_TYPES = ['Selector', 'URLTest', 'Fallback']

export const resolveChain = (view: ProxyViewV1, entry: ProxyGroupView) => {
  const levels: ChainLevel[] = []
  let group: ProxyGroupView | undefined = entry
  while (group) {
    const current = findCurrentGroupMember(view, group)
    levels.push({ group, current })
    // A load-balance member has no single active node, so the chain ends on it.
    group =
      current?.member.kind === 'group' &&
      SELECTABLE_GROUP_TYPES.includes(current.member.group.type)
        ? current.member.group
        : undefined
  }
  return levels
}
