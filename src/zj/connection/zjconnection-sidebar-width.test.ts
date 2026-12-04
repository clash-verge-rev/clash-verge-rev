import { describe, expect, it } from 'vitest'

import { clampZjSidebarWidth, isZjSidebarWidth, ZJ_SIDEBAR_DEFAULT_WIDTH, ZJ_SIDEBAR_HANDLE_WIDTH, zjSidebarWidthBounds, zjSplitPaneTracks } from './zjconnection-sidebar-width'

describe('ZJ resizable sidebar bounds', () => {
  it('uses a sensible default and clamps wide/narrow preferences in normal windows', () => {
    expect(clampZjSidebarWidth(ZJ_SIDEBAR_DEFAULT_WIDTH, 1200)).toBe(224)
    expect(clampZjSidebarWidth(2000, 1200)).toBe(480)
    expect(clampZjSidebarWidth(10, 1200)).toBe(168)
    expect(clampZjSidebarWidth(Number.NaN, 1200)).toBe(224)
    expect(clampZjSidebarWidth(Infinity, 1200)).toBe(224)
  })
  it('preserves main area and tolerates tiny windows without invalid min/max', () => {
    for (const width of [8, 80, 300, 535, 600, 900, 1200, 4000]) {
      const bounds = zjSidebarWidthBounds(width)
      const value = clampZjSidebarWidth(480, width)
      expect(bounds.min).toBeLessThanOrEqual(bounds.max)
      expect(value).toBeGreaterThanOrEqual(bounds.min)
      expect(value).toBeLessThanOrEqual(bounds.max)
      expect(value + ZJ_SIDEBAR_HANDLE_WIDTH).toBeLessThanOrEqual(width)
      if (width >= 600) expect(width - value - ZJ_SIDEBAR_HANDLE_WIDTH).toBeGreaterThanOrEqual(360)
    }
  })
  it('does not overwrite preferred width when window shrinks (restore on grow)', () => {
    const savedPreference = 420
    expect(clampZjSidebarWidth(savedPreference, 600)).toBeLessThan(420)
    expect(clampZjSidebarWidth(savedPreference, 1200)).toBe(420)
    expect(zjSidebarWidthBounds(0)).toEqual(zjSidebarWidthBounds(1024))
    expect(isZjSidebarWidth(310)).toBe(true)
    for (const bad of [0, -1, '224', null, Infinity, NaN]) expect(isZjSidebarWidth(bad)).toBe(false)
  })
})


describe('ZJ split pane border-box width budget', () => {
  it('reserves a separate divider track, padding and scrollbar stay INSIDE the sidebar', () => {
    const layout = zjSplitPaneTracks(224, 1000)
    expect(layout).toEqual({ sidebar: 224, handle: 8, main: 768, content: 208, list: 200, columns: '224px 8px minmax(0, 1fr)' })
  })
  it('never allocates overlapping tracks or negative inner widths at min/max/window changes', () => {
    for (const container of [8, 80, 300, 535, 600, 900, 1200, 4000]) {
      for (const preference of [0, 168, 224, 480, 9000]) {
        const layout = zjSplitPaneTracks(preference, container)
        expect(layout.sidebar + layout.handle + layout.main).toBe(container)
        expect(layout.content).toBeGreaterThanOrEqual(0)
        expect(layout.list).toBeGreaterThanOrEqual(0)
        expect(layout.content).toBeLessThanOrEqual(layout.sidebar)
        expect(layout.list).toBeLessThanOrEqual(layout.content)
      }
    }
    // At the regular minimum the two compact four-character tabs fit;
    // the local container query stacks them when window constraints go below it.
    expect(zjSplitPaneTracks(168, 600).content).toBe(152)
    expect(zjSplitPaneTracks(168, 300).content).toBeLessThan(145)
  })
})
