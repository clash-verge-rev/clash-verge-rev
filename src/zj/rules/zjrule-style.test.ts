import { blue, cyan, yellow } from '@mui/material/colors'
import { createTheme, alpha } from '@mui/material/styles'
import { describe, expect, it, vi } from 'vitest'

import { ZJ_RULE_DELETE_WIDTH, ZJ_RULE_GRID_COLUMNS, ZJ_RULE_ROW_HEIGHT, zjRuleAreaClick, zjRuleCategory, zjStopRuleAreaEvent, zjRuleSurface, zjRuleSurfaceVariables } from './zjrule-style'

describe('ZJ independent rule-row segments', () => {
  it('reserves 3/4 + 1/8 + 1/8 of the body, with a separate fixed delete slot and fixed height', () => {
    expect(ZJ_RULE_GRID_COLUMNS).toBe('minmax(0, 6fr) minmax(0, 1fr) minmax(0, 1fr)')
    expect(ZJ_RULE_ROW_HEIGHT).toBe(56)
    expect(ZJ_RULE_DELETE_WIDTH).toBe(32)
    for (const width of [120, 168, 240, 300, 420, 600, 900]) {
      const body = width - ZJ_RULE_DELETE_WIDTH
      const unit = body / 8
      expect(unit * 6 + unit + unit + ZJ_RULE_DELETE_WIDTH).toBeCloseTo(width)
      expect(unit * 6 / body).toBe(0.75)
      expect(unit / body).toBe(0.125)
    }
  })
  it('classifies the category color by policy', () => {
    expect(zjRuleCategory('DIRECT')).toBe('direct')
    expect(zjRuleCategory(' direct ')).toBe('direct')
    expect(zjRuleCategory('REJECT')).toBe('reject')
    expect(zjRuleCategory(' reject ')).toBe('reject')
    expect(zjRuleCategory('REJECT-DROP')).toBe('other')
    expect(zjRuleCategory('Proxy')).toBe('other')
  })
  for (const mode of ['light', 'dark'] as const) {
    it(`${mode}: category follows DIRECT/REJECT/other while visibility and enabled stay independent`, () => {
      const { palette } = createTheme({ palette: { mode } })
      const policies = {
        DIRECT: { color: palette.success.main, strength: mode === 'dark' ? 0.32 : 0.25 },
        REJECT: { color: palette.error.main, strength: mode === 'dark' ? 0.30 : 0.16 },
        Proxy: { color: palette.info.main, strength: mode === 'dark' ? 0.32 : 0.22 },
      }
      const defaults = zjRuleSurface(palette, { enabled: true, hidden: false, policy: 'DIRECT' })
      const shownCyan = defaults.visibility
      const enabledBlue = defaults.enabled
      expect(shownCyan.color).toBe(mode === 'dark' ? cyan[400] : cyan[700])
      expect(enabledBlue.color).toBe(mode === 'dark' ? blue[400] : blue[700])
      expect(new Set([defaults.category.color, shownCyan.color, enabledBlue.color]).size).toBe(3)
      expect(new Set([defaults.category.normal, shownCyan.normal, enabledBlue.normal]).size).toBe(3)
      for (const [policy, expected] of Object.entries(policies)) {
        for (const enabled of [false, true]) {
          for (const hidden of [false, true]) {
            const surface = zjRuleSurface(palette, { enabled, hidden, policy })
            expect(surface.category.color).toBe(expected.color)
            const categoryTint = alpha(expected.color, expected.strength)
            expect(surface.category.normal).toBe(`linear-gradient(${categoryTint}, ${categoryTint}), ${palette.background.paper}`)
            if (hidden) expect(surface.visibility.normal).toContain(alpha(mode === 'dark' ? yellow[400] : yellow[700], 0.20))
            if (!enabled) expect(surface.enabled.normal).toContain(alpha(palette.error.main, mode === 'dark' ? 0.20 : 0.12))
            const otherPolicy = policy === 'DIRECT' ? 'REJECT' : 'DIRECT'
            expect(surface.category).toEqual(zjRuleSurface(palette, { enabled: !enabled, hidden: !hidden, policy }).category)
            expect(surface.visibility).toEqual(zjRuleSurface(palette, { enabled: !enabled, hidden, policy: otherPolicy }).visibility)
            expect(surface.enabled).toEqual(zjRuleSurface(palette, { enabled, hidden: !hidden, policy: otherPolicy }).enabled)
            expect(surface.visibility.color).toBe(hidden ? mode === 'dark' ? yellow[400] : yellow[700] : shownCyan.color)
            expect(surface.enabled.color).toBe(enabled ? enabledBlue.color : palette.error.main)
            expect(shownCyan.color).not.toBe(palette.success.main)
            expect(shownCyan.normal).not.toBe(surface.category.normal)
            for (const variant of ['normal', 'hover', 'selected'] as const) {
              expect(zjRuleSurfaceVariables(surface, variant)).toEqual({
                '--zj-rule-category': surface.category[variant],
                '--zj-rule-visibility': surface.visibility[variant],
                '--zj-rule-enabled': surface.enabled[variant],
              })
              for (const segment of Object.values(surface)) {
                const rgb = alpha(segment.color, 1).replace(', 1)', '').replace('rgba(', '')
                expect(segment[variant]).toContain(rgb)
                // Opaque underlying paper keeps colours unchanged when dragged over other rows.
                expect(segment[variant].endsWith(`, ${palette.background.paper}`)).toBe(true)
              }
            }
          }
        }
      }
    })
  }
})


describe('ZJ whole-area native button activation', () => {
  it('one area click toggles once and never propagates to row edit', () => {
    const toggle = vi.fn()
    const event = { stopPropagation: vi.fn(), preventDefault: vi.fn() }
    zjRuleAreaClick(toggle)(event)
    expect(toggle).toHaveBeenCalledTimes(1)
    expect(event.stopPropagation).toHaveBeenCalledTimes(1)
    expect(event.preventDefault).not.toHaveBeenCalled()
  })
  it('group-inherited hidden remains inert and still stops row edit', () => {
    const toggle = vi.fn()
    const event = { stopPropagation: vi.fn() }
    zjRuleAreaClick(toggle, true)(event)
    expect(toggle).not.toHaveBeenCalled()
    expect(event.stopPropagation).toHaveBeenCalledOnce()
  })
  it('pointer/key events stop propagation, but preserve native button Enter/Space default activation', () => {
    const event = { stopPropagation: vi.fn(), preventDefault: vi.fn() }
    zjStopRuleAreaEvent(event)
    expect(event.stopPropagation).toHaveBeenCalledOnce()
    expect(event.preventDefault).not.toHaveBeenCalled()
  })
})
