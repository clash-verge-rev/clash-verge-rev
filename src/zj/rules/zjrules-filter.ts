// ZJ 定制：编辑器临时显示筛选；仅派生视图，不修改模型/YAML/启用/hidden 或保存状态。
import { ruleHiddenInfo } from './zjhidden'
import { bucketsOf, type ZjRulesModel } from './zjrules-doc'

export interface ZjRulesDisplayFilter { showHidden: boolean; showEnabled: boolean }
// 每次挂载编辑器用 initializer 重新创建；不读写任何持久化设置。
export const createZjRulesDisplayFilter = (): ZjRulesDisplayFilter => ({ showHidden: true, showEnabled: true })
export const zjRulesDragDisabled = (searching: boolean, filter: ZjRulesDisplayFilter) =>
  searching || !filter.showHidden || !filter.showEnabled

export const zjRulesDisplayView = (
  model: ZjRulesModel, filter: ZjRulesDisplayFilter, match?: (text: string) => boolean,
) => {
  const omittedIds = new Set<string>()
  const searchOmittedIds = new Set<string>()
  const shownIds = new Set<string>()
  const buckets = bucketsOf(model).map((bucket) => {
    const groupComment = model.groups.find((g) => g.id === bucket.id)?.comment ?? ''
    const omitted = new Set<string>()
    const searchOmitted = new Set<string>()
    const visible = bucket.rules.filter((rule) => {
      // OR 判断保证同一条即使同时 hidden + enabled 也只计一次；继承组隐藏沿用原来的规则判定。
      if ((!filter.showHidden && ruleHiddenInfo(model, rule).hidden) || (!filter.showEnabled && rule.enabled)) {
        omitted.add(rule.id)
        omittedIds.add(rule.id)
        return false
      }
      if (match && !match(`${rule.type},${rule.value},${rule.policy} ${rule.comment} ${bucket.name} ${groupComment}`)) {
        searchOmitted.add(rule.id)
        searchOmittedIds.add(rule.id)
        return false
      }
      shownIds.add(rule.id)
      return true
    })
    // 永不删除空组或未分组标题，原始 rules 保留用于总数与安全的拖动索引。
    return { ...bucket, visible, omitted: omitted.size, searchOmitted: searchOmitted.size }
  })
  return { buckets, omitted: omittedIds.size, searchOmitted: searchOmittedIds.size, shown: shownIds.size }
}

export const ZJ_RULES_OMITTED_HELP = '“已隐藏”指被本页「显示隐藏 / 显示启用」状态筛选而未显示的规则，不是新增 YAML hidden 标记；同一条只计一次。此计数不含搜索排除或折叠。'
export const ZJ_RULES_DRAG_HELP = '搜索中，或「显示隐藏 / 显示启用」任一关闭时，暂停规则和分组拖动，避免误排未显示的规则。清空搜索并打开两个按钮后恢复；筛选不修改规则文件。'
