const DEFAULT_HOME_CARD_ORDER = [
  'profile',
  'proxy',
  'network',
  'mode',
  'traffic',
  'test',
  'ip',
  'clashinfo',
  'systeminfo',
] as const

export type HomeCardId = (typeof DEFAULT_HOME_CARD_ORDER)[number]

const homeCardIds: ReadonlySet<string> = new Set(DEFAULT_HOME_CARD_ORDER)

export const resolveHomeCardOrder = (
  storedOrder?: string[] | null,
): HomeCardId[] => {
  const order = (storedOrder ?? []).filter((id): id is HomeCardId =>
    homeCardIds.has(id),
  )
  return [...new Set([...order, ...DEFAULT_HOME_CARD_ORDER])]
}
