import { describe, expect, it } from 'vitest'

import { resolveHomeCardOrder } from './home-card-order'

describe('resolveHomeCardOrder', () => {
  it('retains the original Home layout for existing configs without an order', () => {
    expect(resolveHomeCardOrder()).toEqual([
      'profile',
      'proxy',
      'network',
      'mode',
      'traffic',
      'test',
      'ip',
      'clashinfo',
      'systeminfo',
    ])
  })

  it('keeps the saved order and adds missing cards in their default order', () => {
    expect(
      resolveHomeCardOrder(['ip', 'profile', 'ip', 'removed-card']),
    ).toEqual([
      'ip',
      'profile',
      'proxy',
      'network',
      'mode',
      'traffic',
      'test',
      'clashinfo',
      'systeminfo',
    ])
  })
})
