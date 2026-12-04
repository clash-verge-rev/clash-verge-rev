// ZJ 定制：类别按策略着色（DIRECT 绿 / REJECT 淡红 / 其它蓝），可见性、启用独立着色。
import { blue, cyan, yellow } from '@mui/material/colors'
import { alpha, type Palette } from '@mui/material/styles'

export type ZjRuleCategory = 'direct' | 'reject' | 'other'
export interface ZjRuleVisualState { enabled: boolean; hidden: boolean; policy: string }
export const ZJ_RULE_GRID_COLUMNS = 'minmax(0, 6fr) minmax(0, 1fr) minmax(0, 1fr)'
export const ZJ_RULE_DELETE_WIDTH = 32
export const ZJ_RULE_ROW_HEIGHT = 56

export const zjRuleCategory = (policy: string): ZjRuleCategory => {
  const normalized = policy.trim().toUpperCase()
  if (normalized === 'DIRECT') return 'direct'
  if (normalized === 'REJECT') return 'reject'
  return 'other'
}

export const zjRuleSurface = (palette: Palette, state: ZjRuleVisualState) => {
  const dark = palette.mode === 'dark'
  const shownCyan = dark ? cyan[400] : cyan[700]
  const enabledBlue = dark ? blue[400] : blue[700]
  const surface = (color: string, strength: number) => {
    const layer = (opacity: number) => {
      const tint = alpha(color, opacity)
      return `linear-gradient(${tint}, ${tint}), ${palette.background.paper}`
    }
    return { color, normal: layer(strength), hover: layer(strength + 0.08), selected: layer(strength + 0.1) }
  }
  const category = zjRuleCategory(state.policy)
  const categoryColor = category === 'direct' ? palette.success.main : category === 'reject' ? palette.error.main : palette.info.main
  const categoryStrength = category === 'direct'
    ? (dark ? 0.32 : 0.25)
    : category === 'reject'
      ? (dark ? 0.30 : 0.16)
      : (dark ? 0.32 : 0.22)
  const shownStrength = dark ? 0.34 : 0.30
  return {
    category: surface(categoryColor, categoryStrength),
    visibility: state.hidden ? surface(dark ? yellow[400] : yellow[700], 0.20) : surface(shownCyan, shownStrength),
    enabled: state.enabled ? surface(enabledBlue, dark ? 0.28 : 0.26) : surface(palette.error.main, dark ? 0.20 : 0.12),
  }
}

/** 只切换色层强度，hover / selected / drag 永远保留三个独立语义。 */
export const zjRuleSurfaceVariables = (surface: ReturnType<typeof zjRuleSurface>, variant: 'normal' | 'hover' | 'selected') => ({
  '--zj-rule-category': surface.category[variant],
  '--zj-rule-visibility': surface.visibility[variant],
  '--zj-rule-enabled': surface.enabled[variant],
})

/** 原生 button 自带 Enter / Space；内部仅放装饰图标，不嵌套可交互控件，因此一次只切换一次。 */
export const zjRuleAreaClick = (action: () => void, disabled = false) => (event: { stopPropagation: () => void }) => {
  event.stopPropagation()
  if (!disabled) action()
}
export const zjStopRuleAreaEvent = (event: { stopPropagation: () => void }) => event.stopPropagation()
