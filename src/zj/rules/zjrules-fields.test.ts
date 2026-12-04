import { createElement } from 'react'
import { renderToStaticMarkup } from 'react-dom/server'
import { describe, expect, it } from 'vitest'

import { ZJ_RULE_TYPES } from './zjrules-doc'
import { ZjRuleTypeLabel, ZjRuleTypeSelect } from './zjrules-fields'
import { ZJ_RULE_EDITOR_FORM_LAYOUT, ZJ_RULE_TYPE_WIDTH, ZJ_RULE_TYPE_VALUE_LAYOUT } from './zjrules-fields-layout'

describe('ZJ shared type selector selected Chinese description', () => {
  it('uses the original dropdown Chinese label for every selected type (including restricted connection forms)', () => {
    for (const info of ZJ_RULE_TYPES) {
      const html = renderToStaticMarkup(createElement(ZjRuleTypeSelect, { value: info.name, onChange: () => {}, types: [info.name] }))
      expect(html).toContain(info.name)
      expect(html).toContain(info.label)
      expect(html).toContain('role="combobox"')
      const sharedLabel = renderToStaticMarkup(createElement(ZjRuleTypeLabel, { name: info.name }))
      expect(sharedLabel.lastIndexOf(`>${info.label}</span>`)).toBeGreaterThan(sharedLabel.indexOf(`>${info.name}</span>`))
    }
  })
  it('uses compact standard process-name label while retaining accurate extended syntax help', () => {
    const info = ZJ_RULE_TYPES.find((item) => item.name === 'PROCESS-NAME')!
    expect(info.label).toBe('进程名')
    const selected = renderToStaticMarkup(createElement(ZjRuleTypeSelect, { value: 'PROCESS-NAME', onChange: () => {} }))
    expect(selected).toContain('ZJ 进程规则扩展说明')
    expect(selected).not.toContain('进程（Surge 写法）')
  })
  it('keeps custom/unknown types verbatim with no fabricated Chinese label', () => {
    const html = renderToStaticMarkup(createElement(ZjRuleTypeSelect, { value: 'CUSTOM-UNKNOWN', onChange: () => {} }))
    expect(html).toContain('CUSTOM-UNKNOWN')
    const sharedLabel = renderToStaticMarkup(createElement(ZjRuleTypeLabel, { name: 'CUSTOM-UNKNOWN' }))
    expect(sharedLabel).not.toContain('MuiTypography-caption')
  })
  it('doubles the CURRENT 187px preference, keeping value on its own next line', () => {
    expect(ZJ_RULE_TYPE_WIDTH).toBe(187 * 2)
    expect(ZJ_RULE_TYPE_VALUE_LAYOUT.gridTemplateColumns).toBe('minmax(0, 1fr)')
    expect(ZJ_RULE_TYPE_VALUE_LAYOUT.minWidth).toBe(0)
    const html = renderToStaticMarkup(createElement(ZjRuleTypeSelect, { value: 'PROCESS-PATH-REGEX', onChange: () => {} }))
    expect(html).toContain('width:374px')
    expect(html).toContain('max-width:100%')
    expect(html).toContain('进程路径正则')
  })
  it('budgets padding and scrollbar inside the editor form without overflowing narrow windows', () => {
    expect(ZJ_RULE_EDITOR_FORM_LAYOUT).toMatchObject({ width: 'max(calc(38% + 20px), 402px)', maxWidth: '52%', minWidth: 0, boxSizing: 'border-box' })
    for (const parent of [800, 988, 1200, 1424]) {
      const outer = Math.min(Math.max(parent * 0.38 + 20, ZJ_RULE_TYPE_WIDTH + 28), parent * 0.52)
      expect(outer - 28).toBeGreaterThanOrEqual(374)
      expect(parent - outer).toBeGreaterThanOrEqual(parent * 0.48)
    }
    for (const parent of [240, 400, 600, 760]) {
      const outer = Math.min(Math.max(parent * 0.38 + 20, ZJ_RULE_TYPE_WIDTH + 28), parent * 0.52)
      const selected = Math.min(ZJ_RULE_TYPE_WIDTH, Math.max(0, outer - 28))
      expect(selected + 28).toBeLessThanOrEqual(outer)
      expect(outer).toBeLessThanOrEqual(parent)
    }
  })
})
