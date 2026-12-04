// 服务端静态结构检查，不启动 App 或浏览器，不代替 GUI 测试。
import { createElement } from 'react'
import { renderToStaticMarkup } from 'react-dom/server'
import { describe, expect, it } from 'vitest'

import { ZjRuleItemView } from './zjrule-item'

const markup = (comment = '完整备注可用 tooltip 查看', inheritedHidden = true) => renderToStaticMarkup(createElement(ZjRuleItemView, {
  rule: { id: 'r', type: 'DOMAIN-SUFFIX', value: 'example.com', policy: 'DIRECT', comment, enabled: false, noResolve: false },
  warnings: [], hidden: false, inheritedHidden, handleRef: () => {}, onVisibility: () => {}, onOpen: () => {}, onToggle: () => {}, onDelete: () => {},
}))

describe('ZJ rule-row body and separate actions', () => {
  it('puts whole-area native buttons inside 6:1:1 body and deletion outside', () => {
    const html = markup()
    const category = html.indexOf('data-zj-rule-segment="category"')
    const visibility = html.indexOf('data-zj-rule-segment="visibility"')
    const enabled = html.indexOf('data-zj-rule-segment="enabled"')
    const deletion = html.indexOf('data-zj-rule-delete-slot')
    expect(category).toBeGreaterThan(-1)
    expect(visibility).toBeGreaterThan(category)
    expect(enabled).toBeGreaterThan(visibility)
    expect(deletion).toBeGreaterThan(enabled)
    expect(html.slice(category, visibility)).toContain('example.com')
    expect(html.slice(category, visibility)).toContain('拖动调整顺序')
    expect(html.slice(visibility, enabled)).toContain('VisibilityOffRoundedIcon')
    expect(html.slice(visibility, enabled)).toContain('aria-disabled="true"')
    expect(html.slice(enabled, deletion)).toContain('aria-label="启用规则"')
    expect(html.slice(html.lastIndexOf('<button', enabled), deletion)).toContain('role="switch"')
    expect(html.slice(enabled, deletion)).toContain('aria-checked="false"')
    expect(html.slice(visibility, deletion)).not.toContain('<input')
    expect(html.slice(visibility, deletion)).not.toContain('aria-label="删除规则"')
    expect(html.slice(0, visibility)).toMatch(/<button[^>]+type="button"[^>]+$/)
    expect(html.slice(deletion)).toContain('aria-label="删除规则"')
    expect(html).not.toContain('line-through')
    expect(html).toContain(':focus-visible')
  })
  it('keeps comments after policy in the same non-wrapping metadata line, same height with/without comment', () => {
    const withComment = markup()
    expect(withComment).toContain('title="完整备注可用 tooltip 查看"')
    const policy = withComment.indexOf('>DIRECT</span>')
    const comment = withComment.indexOf('data-zj-rule-comment')
    expect(comment).toBeGreaterThan(policy)
    // No metadata container closes between policy and comment.
    expect(withComment.slice(policy, comment)).not.toContain('</div>')
    for (const html of [withComment, markup('', false)]) {
      expect(html).toContain('height:56px;min-height:56px;max-height:56px;')
      expect(html).toContain('flex-wrap:nowrap')
      expect(html).not.toContain('-webkit-line-clamp')
    }
    expect(markup('', false)).not.toMatch(/<button[^>]+aria-disabled="true"/)
  })
})
