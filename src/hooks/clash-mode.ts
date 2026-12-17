export const CLASH_MODES = ['rule', 'global', 'direct'] as const
export type ClashMode = (typeof CLASH_MODES)[number]

export const resolveClashMode = (
  live?: string | null,
  saved?: string | null,
  runtime?: unknown,
): ClashMode | undefined => {
  // Runtime config can lag behind the saved mode after a successful switch.
  for (const value of [live, saved, runtime]) {
    if (typeof value !== 'string') continue
    const normalized = value.toLowerCase()
    const mode = CLASH_MODES.find((candidate) => candidate === normalized)
    if (mode) return mode
  }
}
