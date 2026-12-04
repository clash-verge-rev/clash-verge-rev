// ZJ 定制：连接页加载隐藏规则；编辑器保存/右键隐藏后刷新。显示过滤不影响核心配置。
import { useEffect, useState } from 'react'

import { parseZjRules, readZjRulesText, subscribeZjRules, type ZjRulesModel } from '@/zj/rules/zjrules-doc'

const EMPTY: ZjRulesModel = { groups: [], ungrouped: [] }
export const useZjHidden = () => {
  const [model, setModel] = useState<ZjRulesModel | null>(null)
  useEffect(() => {
    let alive = true
    let version = 0
    const reload = async () => {
      const current = ++version
      try {
        const text = await readZjRulesText()
        if (alive && current === version) setModel(parseZjRules(text).model)
      } catch (err) {
        console.warn('[ZJ] 读取隐藏列表失败', err)
        if (alive && current === version) setModel(EMPTY)
      }
    }
    const unsubscribe = subscribeZjRules(() => { void reload() })
    void reload()
    const focus = () => { void reload() }
    window.addEventListener('focus', focus)
    return () => { alive = false; unsubscribe(); window.removeEventListener('focus', focus) }
  }, [])
  return model
}
