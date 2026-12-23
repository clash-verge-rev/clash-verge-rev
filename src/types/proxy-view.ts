import type {
  ProxyChain_Serialize as SavedChain,
  ProxyViewV1_Serialize as ProxyViewV1,
  ProxyGroupView_Serialize as ProxyGroupView,
  ProxyNodeView_Serialize as ProxyNodeView,
  ProxyMemberRef,
} from '@/services/bindings'
export type {
  ProxyViewV1_Serialize as ProxyViewV1,
  ProxyGroupView_Serialize as ProxyGroupView,
  ProxyNodeView_Serialize as ProxyNodeView,
  ProxyMemberRef,
} from '@/services/bindings'

export type ResolvedProxyMember =
  | {
      kind: 'group'
      ref: Extract<ProxyMemberRef, { kind: 'group' }>
      group: ProxyGroupView
    }
  | {
      kind: 'node'
      ref: Extract<ProxyMemberRef, { kind: 'node' }>
      node: ProxyNodeView
    }
  | {
      kind: 'unresolved'
      ref: Extract<ProxyMemberRef, { kind: 'unresolved' }>
    }

export type InteractableProxyMember = Exclude<
  ResolvedProxyMember,
  { kind: 'unresolved' }
>

export type ProxyMemberOccurrenceBinding =
  | { kind: 'group'; name: string; occurrence: number }
  | {
      kind: 'node'
      name: string
      source: ProxyNodeView['source']
      occurrence: number
    }

export interface InteractableProxyMemberOccurrence {
  memberIndex: number
  member: InteractableProxyMember
}

export const getRecord = (
  view: ProxyViewV1,
  recordId: string,
): ProxyNodeView | undefined => view.records[recordId]

const findGroup = (view: ProxyViewV1, name: string) =>
  view.global?.name === name
    ? view.global
    : view.groups.find((group) => group.name === name)

const GROUP_INDEX_LOOKUPS = 16

export function createMemberResolver(view: ProxyViewV1) {
  let groupLookups = 0
  let index: Map<string, ProxyGroupView> | undefined
  return (member: ProxyMemberRef) => {
    if (member.kind === 'group' && ++groupLookups === GROUP_INDEX_LOOKUPS) {
      index = new Map()
      for (const group of view.groups) {
        if (!index.has(group.name)) index.set(group.name, group)
      }
      if (view.global) index.set(view.global.name, view.global)
    }
    return resolveWithIndex(view, member, index)
  }
}

export const resolveMember = (view: ProxyViewV1, member: ProxyMemberRef) =>
  resolveWithIndex(view, member)

function resolveWithIndex(
  view: ProxyViewV1,
  member: ProxyMemberRef,
  index?: ReadonlyMap<string, ProxyGroupView>,
): ResolvedProxyMember {
  if (member.kind === 'unresolved') {
    return { kind: 'unresolved', ref: member }
  }
  if (member.kind === 'group') {
    const group = index ? index.get(member.name) : findGroup(view, member.name)
    if (!group) throw new Error('Proxy view group not found: ' + member.name)
    return { kind: 'group', ref: member, group }
  }

  const node = getRecord(view, member.recordId)
  if (!node) {
    throw new Error('Proxy view record not found: ' + member.recordId)
  }
  return { kind: 'node', ref: member, node }
}

export const chainDraftKey = (uid: string, group: string, saved?: SavedChain) =>
  `proxy-chain-draft:${JSON.stringify(saved ? [uid, group, saved.name] : [uid, group])}`

export const isChainNodeName = (name: string) => name.startsWith('🔗\u2009')

export const isChainActive = (
  group: ProxyGroupView | undefined,
  chain: SavedChain,
) => group?.now === chain.name

export const isIdleChain = (member: ResolvedProxyMember) =>
  member.kind === 'node' && member.node.type === 'Chain'

export const isInteractableMember = (
  member: ResolvedProxyMember,
): member is InteractableProxyMember => member.kind !== 'unresolved'

export const memberDetails = (member: ResolvedProxyMember) =>
  member.kind === 'node'
    ? member.node
    : member.kind === 'group'
      ? member.group
      : undefined

export function findCurrentGroupMember(
  view: ProxyViewV1,
  group: ProxyGroupView,
): InteractableProxyMemberOccurrence | undefined {
  if (!group.now) return undefined

  const resolve = createMemberResolver(view)
  for (const [memberIndex, memberRef] of group.members.entries()) {
    const member = resolve(memberRef)
    if (isInteractableMember(member) && member.ref.name === group.now) {
      return { memberIndex, member }
    }
  }

  return undefined
}

export const providerNameOf = (node: ProxyNodeView) =>
  node.source.kind === 'provider' ? node.source.providerName : undefined

const resolveStandaloneNodes = (view: ProxyViewV1) =>
  view.standalone.map((recordId) => {
    const node = getRecord(view, recordId)
    if (!node) throw new Error('Proxy view record not found: ' + recordId)
    return node
  })

export function hasDialerChain(
  view: ProxyViewV1,
  exit: ProxyNodeView,
  nodes: string[],
) {
  let previous = exit.dialerProxy
  if (nodes.length > 2) {
    const hops = new Map(
      resolveStandaloneNodes(view).map((node) => [node.name, node]),
    )
    for (let index = nodes.length - 2; index > 0; index--) {
      if (previous !== `${exit.name} · ${index}`) return false
      previous = hops.get(previous)?.dialerProxy
    }
  }
  return previous === nodes[0]
}

const selectRuntimeStandaloneNodes = (
  view: ProxyViewV1,
  runtimeProxies: unknown,
) => {
  const coreNodes = new Map(
    resolveStandaloneNodes(view).flatMap((node) =>
      node.source.kind === 'core' ? [[node.source.proxyName, node]] : [],
    ),
  )
  return (Array.isArray(runtimeProxies) ? runtimeProxies : []).flatMap(
    (proxy) => {
      const name =
        typeof proxy === 'object' && proxy !== null && 'name' in proxy
          ? proxy.name
          : undefined
      const node = typeof name === 'string' ? coreNodes.get(name) : undefined
      return node && !isChainNodeName(node.name) ? [node] : []
    },
  )
}

export const selectChainMembers = (
  view: ProxyViewV1,
  groupName: string,
  runtimeProxies: unknown,
): Array<{ memberIndex: number; member: ResolvedProxyMember }> => {
  const group = findGroup(view, groupName)
  if (!group) return []

  const candidates = new Set(
    selectRuntimeStandaloneNodes(view, runtimeProxies).map(
      (node) => node.recordId,
    ),
  )
  const resolve = createMemberResolver(view)
  return group.members.flatMap((memberRef, memberIndex) => {
    const member = resolve(memberRef)
    return member.kind === 'node' && candidates.has(member.node.recordId)
      ? [{ memberIndex, member }]
      : []
  })
}

const sameSource = (
  left: ProxyNodeView['source'],
  right: ProxyNodeView['source'],
) =>
  left.kind === right.kind &&
  left.proxyName === right.proxyName &&
  (left.kind === 'core' ||
    (right.kind === 'provider' && left.providerName === right.providerName))

const matchesMemberBinding = (
  member: ResolvedProxyMember,
  binding: ProxyMemberOccurrenceBinding,
) =>
  member.kind === binding.kind &&
  member.ref.name === binding.name &&
  (member.kind !== 'node' ||
    (binding.kind === 'node' && sameSource(member.node.source, binding.source)))

export function toMemberOccurrenceBinding(
  members: readonly ResolvedProxyMember[],
  memberIndex: number,
): ProxyMemberOccurrenceBinding | undefined {
  if (!Number.isInteger(memberIndex) || memberIndex < 0) return undefined
  const member = members.at(memberIndex)
  if (!member || !isInteractableMember(member)) return undefined

  const binding: ProxyMemberOccurrenceBinding =
    member.kind === 'node'
      ? {
          kind: 'node',
          name: member.ref.name,
          source: member.node.source,
          occurrence: 0,
        }
      : { kind: 'group', name: member.ref.name, occurrence: 0 }

  for (let index = 0; index < memberIndex; index += 1) {
    if (matchesMemberBinding(members[index], binding)) {
      binding.occurrence += 1
    }
  }

  return binding
}

export function rebindMemberOccurrence(
  members: readonly ResolvedProxyMember[],
  binding: ProxyMemberOccurrenceBinding,
): InteractableProxyMemberOccurrence | undefined {
  let occurrence = 0

  for (const [memberIndex, member] of members.entries()) {
    if (
      !isInteractableMember(member) ||
      !matchesMemberBinding(member, binding)
    ) {
      continue
    }
    if (occurrence === binding.occurrence) return { memberIndex, member }
    occurrence += 1
  }

  return undefined
}
