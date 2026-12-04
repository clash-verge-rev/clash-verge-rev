// ZJ 定制：ZJ 规则编辑器（仿官方「编辑规则」rules-editor-viewer，编辑 profiles/zj-rules.yaml）
// 左边添加规则，右边按分组显示；支持备注、分组（组名 + 组备注）增删改/折叠/拖动排序、规则拖动（可跨分组）、
// 启用开关、点击编辑、高级（原文）模式。保存后编辑器不关闭。
import { move } from '@dnd-kit/helpers'
import {
  DragDropProvider,
  type DragEndEvent,
  type DragOverEvent,
  type DragStartEvent,
  KeyboardSensor,
  PointerSensor,
} from '@dnd-kit/react'
import { VisibilityRounded, VisibilityOffRounded } from '@mui/icons-material'
import {
  ChevronRightRounded,
  CreateNewFolderRounded,
  DeleteOutlineRounded,
  DragIndicatorRounded,
  DriveFileRenameOutlineRounded,
  ExpandMoreRounded,
  UnfoldLessRounded,
  UnfoldMoreRounded,
  VerticalAlignBottomRounded,
  VerticalAlignTopRounded,
} from '@mui/icons-material'
import {
  Alert,
  Box,
  Button,
  Checkbox,
  Chip,
  CircularProgress,
  Dialog,
  DialogActions,
  DialogContent,
  DialogTitle,
  FormControlLabel,
  IconButton,
  TextField,
  Tooltip,
  Typography,
} from '@mui/material'
import { useLockFn } from 'ahooks'
import { useEffect, useMemo, useRef, useState } from 'react'

import { BaseSearchBox, MonacoEditor } from '@/components/base'
import { useProxiesData } from '@/providers/app-data-context'
import { useThemeMode } from '@/services/states'
import { MONACO_FONT_FAMILY } from '@/utils/font-family'

import { ZjLogicBuilder } from './zj-logic-builder'
import {
  createSimpleNode,
  defaultLogicChildren,
  formatLogicValue,
  isLogicRuleType,
} from './zj-logic-rule'
import { ZjPolicySelect } from './zj-policy-select'
import { collectPolicies, knownPolicySet } from './zj-rule-utils'
import {
  ZjConfirmDialog,
  ZjRuleGroupDeleteDialog,
  ZjRuleGroupDialog,
  type ZjRuleGroupTarget,
} from './zjgroup-dialogs'
import { groupIsHidden, ruleHiddenInfo, toggleHiddenGroup, toggleHiddenRule } from './zjhidden'
import { ZjHiddenDialog } from './zjhidden-dialog'
import { ZjRuleEditDialog, type ZjRuleEditTarget } from './zjrule-edit-dialog'
import { ZjRuleItemView } from './zjrule-item'
import {
  ZjSortableGroup,
  ZjSortableRule,
  ZjUngroupedDropZone,
  ZJ_DND_GROUP,
} from './zjrules-dnd'
import {
  addRuleGroup,
  applyLayout,
  bucketsOf,
  deleteRuleGroup,
  errorText,
  getLastRuleGroup,
  insertRule,
  layoutOf,
  locateRule,
  newZjId,
  parseZjRules,
  processChoicesOf,
  readZjRulesText,
  removeRule,
  resolveRuleGroup,
  ruleGroupNameError,
  ruleKey,
  ruleTypeInfo,
  saveZjRulesText,
  saveZjRulesDisplayText,
  serializeZjRules,
  setLastRuleGroup,
  supportsNoResolve,
  UNGROUPED_ID,
  UNGROUPED_LABEL,
  updateRule,
  updateRuleGroup,
  validateZjRule,
  type ZjRuleItem,
  type ZjRulesLayout,
  type ZjRulesModel,
  type ZjRulesState,
  zjRulesPath,
} from './zjrules-doc'
import {
  ZjProcessModeHint,
  ZjRuleGroupPicker,
  ZjRuleTypeSelect,
} from './zjrules-fields'
import { ZJ_RULE_EDITOR_FORM_LAYOUT, ZJ_RULE_TYPE_VALUE_LAYOUT } from './zjrules-fields-layout'
import { createZjRulesDisplayFilter, zjRulesDisplayView, zjRulesDragDisabled, ZJ_RULES_DRAG_HELP, ZJ_RULES_OMITTED_HELP } from './zjrules-filter'
import { ZjToast, type ZjToastState, type ZjToastType } from './zjrules-toast'

interface Props {
  open: boolean
  onClose: () => void
}

export const ZjRulesEditor = ({ open, onClose }: Props) =>
  open ? <ZjRulesEditorBody onClose={onClose} /> : null

const coreSignature = (model: ZjRulesModel) => JSON.stringify({
  groups: model.groups.map((g) => ({ name: g.name, rules: g.rules.map(ruleData) })),
  rules: model.ungrouped.map(ruleData),
})
const ruleData = ({ type, value, policy, enabled, noResolve }: ZjRuleItem) => ({ type, value, policy, enabled, noResolve })

const EMPTY_MODEL: ZjRulesModel = { groups: [], ungrouped: [] }

/** 折叠状态按分组名记（未分组用固定 id），切换原文模式后也能保持 */
const collapseKey = (bucketId: string, name: string) =>
  bucketId === UNGROUPED_ID ? UNGROUPED_ID : `g:${name}`

const ZjRulesEditorBody = ({ onClose }: { onClose: () => void }) => {
  const themeMode = useThemeMode()
  const { proxyView } = useProxiesData()
  const policies = useMemo(() => collectPolicies(proxyView), [proxyView])
  const knownPolicies = useMemo(
    () => (proxyView ? knownPolicySet(policies) : null),
    [proxyView, policies],
  )

  const stateRef = useRef<ZjRulesState | null>(null)
  const savedCoreRef = useRef<string | null>(null)
  const [model, setModel] = useState<ZjRulesModel>(EMPTY_MODEL)
  const [loading, setLoading] = useState(true)
  const [hasDoc, setHasDoc] = useState(false)
  const [loadError, setLoadError] = useState('')
  const [mode, setMode] = useState<'visual' | 'raw'>('visual')
  const [rawText, setRawText] = useState('')
  const [dirty, setDirty] = useState(false)
  const [path, setPath] = useState('')
  const [search, setSearch] = useState<{
    text: string
    match: (content: string) => boolean
  }>({ text: '', match: () => true })
  const [displayFilter, setDisplayFilter] = useState(createZjRulesDisplayFilter)
  const [collapsed, setCollapsed] = useState<Set<string>>(() => new Set())
  const [editTarget, setEditTarget] = useState<ZjRuleEditTarget | null>(null)
  const [groupTarget, setGroupTarget] = useState<ZjRuleGroupTarget | null>(
    null,
  )
  /** 拖动中的临时排列；松手后才写回模型 */
  const [drag, setDrag] = useState<{
    kind: 'rule' | 'group'
    start: ZjRulesLayout
    layout: ZjRulesLayout
  } | null>(null)
  const [deleteTarget, setDeleteTarget] = useState<{
    id: string
    name: string
    count: number
  } | null>(null)
  const [hiddenListOpen, setHiddenListOpen] = useState(false)
  const [confirmClose, setConfirmClose] = useState(false)
  const [toast, setToast] = useState<ZjToastState | null>(null)
  const notify = (type: ZjToastType, text: string) =>
    setToast({ id: Date.now(), type, text })

  // 左边“添加规则”表单
  const [formType, setFormType] = useState('DOMAIN-SUFFIX')
  const [formValue, setFormValue] = useState('')
  const [formPolicy, setFormPolicy] = useState(
    () => policies.groups[0] ?? 'DIRECT',
  )
  const [formGroup, setFormGroup] = useState('')
  const [formComment, setFormComment] = useState('')
  const [formNoResolve, setFormNoResolve] = useState(true)

  useEffect(() => {
    let alive = true
    Promise.all([readZjRulesText(), zjRulesPath()])
      .then(([text, filePath]) => {
        if (!alive) return
        setPath(filePath)
        setRawText(text)
        try {
          const state = parseZjRules(text)
          savedCoreRef.current = coreSignature(state.model)
          stateRef.current = state
          setHasDoc(true)
          setModel(state.model)
          const last = getLastRuleGroup()
          setFormGroup(
            state.model.groups.some((g) => g.name === last) ? last : '',
          )
        } catch (err) {
          // 文件格式有问题时，像官方一样直接进原文模式让你修
          setMode('raw')
          setLoadError(errorText(err))
        }
        setLoading(false)
      })
      .catch((err) => {
        if (!alive) return
        setLoadError(errorText(err))
        setLoading(false)
      })
    return () => {
      alive = false
    }
  }, [])

  const change = (fn: (m: ZjRulesModel) => ZjRulesModel) => {
    setModel((prev) => fn(prev))
    setDirty(true)
  }

  const buckets = bucketsOf(model)
  const groupNames = model.groups.map((g) => g.name)
  const allRules = buckets.flatMap((b) =>
    b.rules.map((rule) => ({ rule, bucket: b.name })),
  )
  const keyCounts = new Map<string, number>()
  for (const { rule } of allRules) {
    const key = ruleKey(rule.type, rule.value)
    keyCounts.set(key, (keyCounts.get(key) ?? 0) + 1)
  }
  const duplicateOf = (rule: Pick<ZjRuleItem, 'id' | 'type' | 'value'>) => {
    const key = ruleKey(rule.type, rule.value)
    return (
      allRules.find(
        (item) =>
          item.rule.id !== rule.id && ruleKey(item.rule.type, item.rule.value) === key,
      )?.bucket ?? ''
    )
  }
  const warningsOf = (rule: ZjRuleItem) => {
    const list: string[] = []
    const invalid = validateZjRule(rule.type, rule.value, rule.policy)
    if (invalid) list.push(`写法有问题：${invalid}`)
    if (knownPolicies && rule.policy && !knownPolicies.has(rule.policy.trim()))
      list.push(`策略「${rule.policy}」在当前配置里不存在，这条规则不会生效`)
    if ((keyCounts.get(ruleKey(rule.type, rule.value)) ?? 0) > 1)
      list.push('和其它规则重复（类型和值都一样），只有排在前面的那条起作用')
    return list
  }

  const totalCount = allRules.length
  const enabledCount = allRules.filter(({ rule }) => rule.enabled).length
  const searching = search.text.trim() !== ''

  // ---------- 添加 ----------
  const isFormLogic = isLogicRuleType(formType)
  const handleFormTypeChange = (nextType: string) => {
    const wasLogic = isLogicRuleType(formType)
    const willBeLogic = isLogicRuleType(nextType)
    setFormType(nextType)
    if (!wasLogic && willBeLogic) {
      const trimmedVal = formValue.trim()
      if (trimmedVal) {
        const first = createSimpleNode(
          formType,
          trimmedVal,
          supportsNoResolve(formType) && formNoResolve,
        )
        const children =
          nextType === 'NOT'
            ? [first]
            : [first, createSimpleNode('NETWORK', 'udp')]
        setFormValue(formatLogicValue(children))
      } else {
        setFormValue(formatLogicValue(defaultLogicChildren(nextType)))
      }
    } else if (wasLogic && !willBeLogic) {
      setFormValue('')
    }
  }

  const formError = validateZjRule(formType, formValue, formPolicy)
  const formDuplicate = formError
    ? ''
    : duplicateOf({ id: '', type: formType, value: formValue })

  const addFromForm = (atTop: boolean) => {
    if (formError) {
      notify('error', formError)
      return
    }
    if (formDuplicate) {
      notify('error', `同样的规则已经在「${formDuplicate}」里了`)
      return
    }
    const rule: ZjRuleItem = {
      id: newZjId(),
      type: formType,
      value: formValue.trim(),
      policy: formPolicy,
      comment: formComment.trim(),
      enabled: true,
      noResolve: supportsNoResolve(formType) && formNoResolve,
    }
    change((m) => {
      const resolved = resolveRuleGroup(m, formGroup)
      return insertRule(resolved.model, resolved.id, rule, atTop)
    })
    setLastRuleGroup(formGroup)
    const key = formGroup.trim()
      ? collapseKey('', formGroup.trim())
      : UNGROUPED_ID
    setCollapsed((prev) => {
      const next = new Set(prev)
      next.delete(key)
      return next
    })
    setFormValue(isLogicRuleType(formType) ? formatLogicValue(defaultLogicChildren(formType)) : '')
    setFormComment('')
  }

  // ---------- 模式切换 / 保存 / 关闭 ----------
  const toggleMode = () => {
    if (mode === 'visual') {
      const state = stateRef.current
      if (state) setRawText(serializeZjRules({ doc: state.doc, model }))
      setMode('raw')
      return
    }
    try {
      const state = parseZjRules(rawText)
      stateRef.current = state
      setHasDoc(true)
      setModel(state.model)
      setLoadError('')
      setMode('visual')
    } catch (err) {
      notify('error', errorText(err))
    }
  }

  const canSave = mode === 'raw' || hasDoc
  const handleSave = useLockFn(async () => {
    const state = stateRef.current
    let content = rawText
    if (mode === 'visual') {
      if (!state) return
      content = serializeZjRules({ doc: state.doc, model })
    }
    try {
      const signature = coreSignature(parseZjRules(content).model)
      const displayOnly = signature === savedCoreRef.current
      if (displayOnly) await saveZjRulesDisplayText(content)
      else await saveZjRulesText(content)
      savedCoreRef.current = signature
      // 保存后不关闭：用刚保存的原文重新载入（新规则也拿到 YAML 节点），继续编辑
      setRawText(content)
      try {
        const next = parseZjRules(content)
        stateRef.current = next
        setHasDoc(true)
        setModel(next.model)
        setLoadError('')
      } catch {
        // 原文模式下保存的内容，Rust 端已校验过，这里一般不会失败
      }
      setDirty(false)
      notify('success', displayOnly ? '显示设置已保存（无需重新生成核心配置）' : 'ZJ规则已保存，已重新生成配置')
    } catch (err) {
      notify('error', errorText(err))
    }
  })

  const requestClose = () => {
    if (dirty) setConfirmClose(true)
    else onClose()
  }

  // ---------- 列表 ----------
  const toggleCollapse = (key: string) =>
    setCollapsed((prev) => {
      const next = new Set(prev)
      if (next.has(key)) next.delete(key)
      else next.add(key)
      return next
    })

  const allKeys = buckets.map((b) => collapseKey(b.id, b.name))
  const anyCollapsed = allKeys.some((key) => collapsed.has(key))

  // ---------- 拖动 ----------
  const dragDisabled = zjRulesDragDisabled(searching, displayFilter)
  // 拖动事件里要拿到最新的排列，同时存一份在 ref 里
  const dragRef = useRef<typeof drag>(null)
  const updateDrag = (next: typeof drag) => {
    dragRef.current = next
    setDrag(next)
  }
  const onDragStart = (event: DragStartEvent) => {
    if (dragDisabled) { updateDrag(null); return }
    const start = layoutOf(model)
    const kind = event.operation.source?.type === ZJ_DND_GROUP ? 'group' : 'rule'
    updateDrag({ kind, start, layout: start })
  }
  const onDragOver = (event: DragOverEvent) => {
    if (dragDisabled) { updateDrag(null); return }
    // 分组的位置松手时再算；规则跨分组要实时挪过去，目标分组里才会让出位置
    const current = dragRef.current
    if (!current || event.operation.source?.type === ZJ_DND_GROUP) return
    const buckets = move(current.layout.buckets, event)
    if (buckets === current.layout.buckets) return
    updateDrag({ ...current, layout: { ...current.layout, buckets } })
  }
  const onDragEnd = (event: DragEndEvent) => {
    const current = dragRef.current
    updateDrag(null)
    if (dragDisabled || !current || event.canceled) return
    const layout =
      event.operation.source?.type === ZJ_DND_GROUP
        ? { ...current.layout, order: move(current.layout.order, event) }
        : current.layout
    if (JSON.stringify(layout) === JSON.stringify(current.start)) return
    change((m) => applyLayout(m, layout))
  }

  const viewModel = drag && !dragDisabled ? applyLayout(model, drag.layout) : model
  const displayView = zjRulesDisplayView(viewModel, displayFilter, searching ? search.match : undefined)
  const viewBuckets = displayView.buckets

  const renderBucket = (
    bucket: (typeof viewBuckets)[number],
    groupIndex: number,
    handleRef?: (element: Element | null) => void,
  ) => {
    const isGroup = bucket.id !== UNGROUPED_ID
    const group = isGroup ? viewModel.groups[groupIndex] : undefined
    const { visible, omitted, searchOmitted } = bucket
    const key = collapseKey(bucket.id, bucket.name)
    const isCollapsed = !searching && collapsed.has(key)
    const enabled = bucket.rules.filter((r) => r.enabled).length
    const openGroupDialog = () =>
      group &&
      setGroupTarget({
        mode: 'edit',
        id: group.id,
        name: group.name,
        comment: group.comment,
      })
    return (
      <>
        <Box
          sx={{
            position: 'sticky',
            top: 0,
            zIndex: 2,
            bgcolor: 'background.paper',
            display: 'flex',
            alignItems: 'center',
            gap: 0.5,
            flexWrap: 'wrap',
            py: 0.5,
            borderBottom: 1,
            borderColor: 'divider',
            mb: 0.75,
          }}
        >
          {handleRef && (
            <Box
              ref={handleRef}
              title="拖动调整分组顺序"
              sx={{
                display: 'flex',
                alignItems: 'center',
                cursor: 'grab',
                color: 'text.secondary',
                touchAction: 'none',
              }}
            >
              <DragIndicatorRounded fontSize="small" />
            </Box>
          )}
          <IconButton size="small" onClick={() => toggleCollapse(key)}>
            {isCollapsed ? <ChevronRightRounded /> : <ExpandMoreRounded />}
          </IconButton>
          <Typography
            noWrap
            title={isGroup ? '双击编辑分组名和备注' : undefined}
            onDoubleClick={openGroupDialog}
            sx={{
              fontWeight: 700,
              cursor: 'pointer',
              flexShrink: 1,
              minWidth: 0,
              maxWidth: '45%',
              color: isGroup ? 'text.primary' : 'text.secondary',
            }}
            onClick={() => toggleCollapse(key)}
          >
            {bucket.name || '（未命名）'}
          </Typography>
          {omitted > 0 && <Tooltip title={ZJ_RULES_OMITTED_HELP}><Typography component="span" variant="caption" color="text.secondary" sx={{ flexShrink: 0 }}>（已隐藏 {omitted} 条）</Typography></Tooltip>}
          <Chip size="small" label={`显示 ${visible.length}/${bucket.rules.length}`}
            title={`符合状态筛选和搜索 ${visible.length} 条 / 共 ${bucket.rules.length} 条，启用 ${enabled} 条；状态筛选排除 ${omitted} 条，搜索另排除 ${searchOmitted} 条；折叠不影响计数`}
            sx={{ height: 20, fontSize: 12, flexShrink: 0 }} />
          <Typography
            variant="caption"
            color="text.secondary"
            noWrap
            title={group?.comment || undefined}
            onDoubleClick={openGroupDialog}
            sx={{ flex: 1, minWidth: 0, ml: 0.5, cursor: isGroup ? 'pointer' : undefined }}
          >
            {group?.comment ?? ''}
          </Typography>
          {group && (
            <>
              <Tooltip title={groupIsHidden(model, group.name) ? '此分组已隐藏，点击取消分组隐藏' : '隐藏分组所有规则命中的连接'}>
                <IconButton size="small" color={groupIsHidden(model, group.name) ? 'default' : 'primary'} onClick={() => change((m) => toggleHiddenGroup(m, group.name))}>
                  {groupIsHidden(model, group.name) ? <VisibilityOffRounded fontSize="small" /> : <VisibilityRounded fontSize="small" />}
                </IconButton>
              </Tooltip>
              <Tooltip title="编辑分组（组名、备注）">
                <IconButton size="small" onClick={openGroupDialog}>
                  <DriveFileRenameOutlineRounded fontSize="small" />
                </IconButton>
              </Tooltip>
              <Tooltip title="删除分组">
                <IconButton
                  size="small"
                  onClick={() =>
                    setDeleteTarget({
                      id: group.id,
                      name: group.name,
                      count: group.rules.length,
                    })
                  }
                >
                  <DeleteOutlineRounded fontSize="small" />
                </IconButton>
              </Tooltip>
            </>
          )}
        </Box>
        {!isCollapsed &&
          (visible.length === 0 ? (
            <Typography
              variant="caption"
              color="text.secondary"
              sx={{ display: 'block', pl: 5, pb: 1 }}
            >
              {drag?.kind === 'rule'
                ? '拖到这里放进这个分组'
                : bucket.rules.length > 0
                  ? `当前筛选没有可见规则（状态筛选排除 ${omitted} 条，搜索另排除 ${searchOmitted} 条）`
                  : isGroup
                    ? '空分组：把规则拖进来，或在左边选中这个分组后添加'
                    : '没有规则'}
            </Typography>
          ) : (
            visible.map((rule) => {
              const index = bucket.rules.indexOf(rule)
              return (
                <ZjSortableRule
                  key={rule.id}
                  id={rule.id}
                  index={index}
                  group={bucket.id}
                  disabled={dragDisabled}
                >
                  {({ handleRef: ruleHandleRef }) => (
                    <ZjRuleItemView
                      rule={rule}
                      warnings={warningsOf(rule)}
                      hidden={ruleHiddenInfo(model, rule).hidden}
                      inheritedHidden={ruleHiddenInfo(model, rule).inherited}
                      onVisibility={() => change((m) => toggleHiddenRule(m, rule, !ruleHiddenInfo(m, rule).hidden))}
                      handleRef={dragDisabled ? undefined : ruleHandleRef}
                      onOpen={() =>
                        setEditTarget({
                          rule,
                          groupName: isGroup ? bucket.name : '',
                          hidden: ruleHiddenInfo(model, rule).hidden,
                          inheritedHidden: ruleHiddenInfo(model, rule).inherited,
                        })
                      }
                      onToggle={(value) =>
                        change((m) => {
                          const found = locateRule(m, rule.id)
                          if (!found) return m
                          return updateRule(
                            m,
                            { ...found.rule, enabled: value },
                            found.bucket.id,
                          )
                        })
                      }
                      onDelete={() => change((m) => removeRule(m, rule.id))}
                    />
                  )}
                </ZjSortableRule>
              )
            })
          ))}
      </>
    )
  }

  const renderList = () => (
    <DragDropProvider
      sensors={[PointerSensor, KeyboardSensor]}
      onDragStart={onDragStart}
      onDragOver={onDragOver}
      onDragEnd={onDragEnd}
    >
      {viewBuckets.map((bucket, index) => {
        const isGroup = bucket.id !== UNGROUPED_ID
        // 标题始终保留（包含未分组），即使搜索或状态筛选让本组没有可见行。
        if (!isGroup) {
          return (
            <ZjUngroupedDropZone key={bucket.id} id={bucket.id} disabled={dragDisabled}>
              {renderBucket(bucket, index)}
            </ZjUngroupedDropZone>
          )
        }
        return (
          <ZjSortableGroup
            key={bucket.id}
            id={bucket.id}
            index={index}
            disabled={dragDisabled}
          >
            {({ handleRef }) =>
              renderBucket(bucket, index, dragDisabled ? undefined : handleRef)
            }
          </ZjSortableGroup>
        )
      })}
    </DragDropProvider>
  )

  const typeInfo = ruleTypeInfo(formType)

  return (
    <Dialog
      open
      onClose={requestClose}
      maxWidth="xl"
      fullWidth
      disableEnforceFocus={mode === 'raw'}
    >
      <DialogTitle>
        <Box
          sx={{
            display: 'flex',
            justifyContent: 'space-between',
            flexWrap: 'wrap',
            alignItems: 'center',
            gap: 2,
          }}
        >
          <Box sx={{ display: 'flex', flexWrap: 'wrap', alignItems: 'baseline', gap: 1.5 }}>
            ZJ规则
            <Typography variant="body2" color="text.secondary">
              共 {totalCount} 条，启用 {enabledCount} 条，{model.groups.length}{' '}
              个分组
            </Typography>
            {dirty && (
              <Chip size="small" color="warning" label="未保存" sx={{ height: 20 }} />
            )}
          </Box>
          <Box sx={{ display: 'flex', flexWrap: 'wrap', alignItems: 'center', gap: 1 }}>
            <Tooltip title="高亮时显示标记为 hidden 的规则（含分组继承）；关闭只过滤此列表，不修改 YAML 或规则生效状态">
              <span><Button size="small" variant={displayFilter.showHidden ? 'contained' : 'outlined'} aria-pressed={displayFilter.showHidden} disabled={mode !== 'visual' || loading}
                onClick={() => { updateDrag(null); setDisplayFilter((prev) => ({ ...prev, showHidden: !prev.showHidden })) }}>显示隐藏</Button></span>
            </Tooltip>
            <Tooltip title="高亮时显示已启用规则；关闭隐藏 enabled=true，仅保留停用规则。不修改启用状态">
              <span><Button size="small" variant={displayFilter.showEnabled ? 'contained' : 'outlined'} aria-pressed={displayFilter.showEnabled} disabled={mode !== 'visual' || loading}
                onClick={() => { updateDrag(null); setDisplayFilter((prev) => ({ ...prev, showEnabled: !prev.showEnabled })) }}>显示启用</Button></span>
            </Tooltip>
            <Button variant="contained" size="small" onClick={toggleMode}>
              {mode === 'visual' ? '高级（原文）' : '可视化'}
            </Button>
          </Box>
        </Box>
      </DialogTitle>

      <DialogContent
        sx={{ display: 'flex', width: 'auto', height: 'calc(100vh - 185px)' }}
      >
        {loading ? (
          <Box sx={{ m: 'auto' }}>
            <CircularProgress />
          </Box>
        ) : mode === 'raw' ? (
          <Box
            sx={{
              display: 'flex',
              flexDirection: 'column',
              width: '100%',
              gap: 1,
            }}
          >
            {loadError && <Alert severity="warning">{loadError}</Alert>}
            <Box sx={{ flex: 1, minHeight: 0 }}>
              <MonacoEditor
                height="100%"
                language="yaml"
                value={rawText}
                theme={themeMode === 'light' ? 'light' : 'vs-dark'}
                options={{
                  tabSize: 2,
                  minimap: { enabled: false },
                  mouseWheelZoom: true,
                  fontFamily: MONACO_FONT_FAMILY,
                  fontLigatures: false,
                  smoothScrolling: true,
                  padding: { top: 8 },
                }}
                onChange={(value) => {
                  setRawText(value ?? '')
                  setDirty(true)
                }}
              />
            </Box>
          </Box>
        ) : (
          <>
            {/* 左：添加规则 */}
            <Box
              sx={{
                ...ZJ_RULE_EDITOR_FORM_LAYOUT,
                px: 1.25,
                pt: 1,
                display: 'flex',
                flexDirection: 'column',
                gap: 2,
                overflowY: 'auto',
              }}
            >
              {loadError && <Alert severity="error">{loadError}</Alert>}
              <Typography variant="subtitle2" color="text.secondary">
                添加规则
              </Typography>
              <Box sx={ZJ_RULE_TYPE_VALUE_LAYOUT}>
                <ZjRuleTypeSelect value={formType} onChange={handleFormTypeChange} />
                {!isFormLogic && (
                  <TextField
                    size="small"
                    label="值"
                    sx={{ minWidth: 0 }}
                    fullWidth
                    value={formValue}
                    placeholder={typeInfo?.example}
                    onChange={(e) => setFormValue(e.target.value)}
                    error={!!formValue && (!!formError || !!formDuplicate)}
                    helperText={
                      (formValue &&
                        (formError ||
                          (formDuplicate &&
                            `同样的规则已经在「${formDuplicate}」里了`))) ||
                      ' '
                    }
                    slotProps={{
                      htmlInput: {
                        autoCorrect: 'off',
                        autoCapitalize: 'off',
                        spellCheck: false,
                      },
                    }}
                  />
                )}
              </Box>
              {isFormLogic && (
                <ZjLogicBuilder
                  op={formType}
                  value={formValue}
                  policy={formPolicy}
                  onChange={setFormValue}
                  showPresets
                  onApplyPreset={(preset) => {
                    setFormType(preset.op)
                    setFormValue(preset.value)
                    if (preset.policy && (!knownPolicies || knownPolicies.has(preset.policy))) {
                      setFormPolicy(preset.policy)
                    }
                    if (preset.comment && !formComment.trim()) {
                      setFormComment(preset.comment)
                    }
                  }}
                  error={formValue.trim() ? formError : ''}
                  duplicateWarning={
                    formDuplicate ? `同样的规则已经在「${formDuplicate}」里了` : ''
                  }
                />
              )}
              {formType === 'PROCESS-NAME' && (
                <ZjProcessModeHint
                  value={formValue}
                  choices={processChoicesOf(formValue)}
                  onPick={setFormValue}
                />
              )}
              <ZjPolicySelect
                value={formPolicy}
                onChange={setFormPolicy}
                options={policies}
              />
              <ZjRuleGroupPicker
                value={formGroup}
                onChange={setFormGroup}
                groups={groupNames}
              />
              <TextField
                size="small"
                label="备注"
                fullWidth
                value={formComment}
                onChange={(e) => setFormComment(e.target.value)}
              />
              {supportsNoResolve(formType) && (
                <FormControlLabel
                  control={
                    <Checkbox
                      checked={formNoResolve}
                      onChange={(e) => setFormNoResolve(e.target.checked)}
                    />
                  }
                  label="不为域名连接做 DNS 解析（no-resolve）"
                />
              )}
              <Box sx={{ display: 'flex', gap: 1.5 }}>
                <Button
                  fullWidth
                  variant="contained"
                  startIcon={<VerticalAlignTopRounded />}
                  disabled={!!formError || !!formDuplicate}
                  onClick={() => addFromForm(true)}
                >
                  加到分组最前
                </Button>
                <Button
                  fullWidth
                  variant="contained"
                  startIcon={<VerticalAlignBottomRounded />}
                  disabled={!!formError || !!formDuplicate}
                  onClick={() => addFromForm(false)}
                >
                  加到分组最后
                </Button>
              </Box>
              <Typography variant="caption" color="text.secondary">
                规则从上往下匹配：各分组按顺序，最后是「{UNGROUPED_LABEL}」，全部排在订阅规则前面。
                左侧绿色是域名/IP、蓝色是进程；右侧显示区青色/隐藏浅黄，启用区蓝色/停用浅红。点一条规则可以编辑，
                清空搜索且两个显示按钮均打开时，按住左边的 ⋮⋮ 手柄可以拖动排序（也能拖到别的分组），分组标题的手柄可以拖动调整分组顺序。
                改动要点「保存」才会写入文件并生效，保存后编辑器不会关闭。
              </Typography>
            </Box>

            {/* 右：分组列表 */}
            <Box
              sx={{
                flex: 1,
                minWidth: 0,
                px: 1.25,
                display: 'flex',
                flexDirection: 'column',
              }}
            >
              <Box sx={{ display: 'flex', alignItems: 'center', gap: 0.5 }}>
                <Box sx={{ flex: 1 }}>
                  <BaseSearchBox
                    placeholder="搜索 值 / 类型 / 策略 / 备注 / 分组"
                    onSearch={(match, state) => {
                      updateDrag(null)
                      setSearch({ text: state.text, match })
                    }}
                  />
                </Box>
                <Tooltip title="新建分组">
                  <IconButton
                    onClick={() => setGroupTarget({ mode: 'add', name: '', comment: '' })}
                  >
                    <CreateNewFolderRounded />
                  </IconButton>
                </Tooltip>
                <Tooltip title={anyCollapsed ? '全部展开' : '全部折叠'}>
                  <IconButton
                    onClick={() =>
                      setCollapsed(anyCollapsed ? new Set() : new Set(allKeys))
                    }
                  >
                    {anyCollapsed ? <UnfoldMoreRounded /> : <UnfoldLessRounded />}
                  </IconButton>
                </Tooltip>
              </Box>
              <Box sx={{ display: 'flex', flexWrap: 'wrap', alignItems: 'baseline', gap: 0.5, mt: 0.75 }}>
                <Typography variant="subtitle2">规则列表</Typography>
                <Tooltip title="显示数是同时符合状态筛选和搜索的规则数 / 文件中的总条数；折叠不影响计数">
                  <Typography variant="caption" color="text.secondary">显示 {displayView.shown} / 共 {totalCount} 条</Typography>
                </Tooltip>
                {displayView.omitted > 0 && <Tooltip title={ZJ_RULES_OMITTED_HELP}><Typography component="span" variant="caption" color="text.secondary">（已隐藏 {displayView.omitted} 条）</Typography></Tooltip>}
                {displayView.searchOmitted > 0 && <Typography variant="caption" color="text.secondary">搜索另排除 {displayView.searchOmitted} 条</Typography>}
                {dragDisabled && <Tooltip title={ZJ_RULES_DRAG_HELP}><Typography variant="caption" color="text.secondary" sx={{ cursor: 'help' }}>筛选中 · 暂停拖动</Typography></Tooltip>}
              </Box>
              <Box sx={{ flex: 1, minHeight: 0, overflowY: 'auto', mt: 1, pr: 0.5 }}>
                {totalCount === 0 && model.groups.length === 0 ? (
                  <Typography
                    color="text.secondary"
                    sx={{ textAlign: 'center', mt: 6 }}
                  >
                    还没有 ZJ 规则。可以在左边添加，或在 ZJ连接 里右键某条连接添加。
                  </Typography>
                ) : (
                  renderList()
                )}
              </Box>
            </Box>
          </>
        )}
      </DialogContent>

      <DialogActions>
        <Typography
          variant="caption"
          color="text.secondary"
          noWrap
          title={path}
          sx={{ flex: 1, minWidth: 0, pl: 1.5, userSelect: 'text' }}
        >
          文件：{path || 'profiles/zj-rules.yaml'}（可写 # 注释，保存时保留）
        </Typography>
        <Button onClick={() => setHiddenListOpen(true)}>隐藏列表（{model.hidden?.length ?? 0}）</Button>
        <Button onClick={requestClose} variant="outlined">
          取消
        </Button>
        <Button onClick={handleSave} variant="contained" disabled={!canSave}>
          保存
        </Button>
      </DialogActions>

      <ZjRuleEditDialog
        target={editTarget}
        groups={groupNames}
        policies={policies}
        duplicateOf={duplicateOf}
        onClose={() => setEditTarget(null)}
        onSave={(rule, groupName, hidden) => {
          change((m) => {
            const resolved = resolveRuleGroup(m, groupName)
            const updated = updateRule(resolved.model, rule, resolved.id)
            return toggleHiddenRule(updated, rule, hidden)
          })
          setEditTarget(null)
        }}
        onDelete={(rule) => {
          change((m) => removeRule(m, rule.id))
          setEditTarget(null)
        }}
      />
      <ZjRuleGroupDialog
        target={groupTarget}
        validate={(name, selfId) => ruleGroupNameError(model, name, selfId)}
        onClose={() => setGroupTarget(null)}
        onSubmit={(target, name, comment) => {
          if (target.mode === 'add') {
            change((m) => addRuleGroup(m, name, comment).model)
          } else if (target.id) {
            const id = target.id
            const oldName = target.name
            change((m) => updateRuleGroup(m, id, { name, comment }))
            // 左边表单正选着这个分组时，跟着改名
            if (formGroup.trim() === oldName.trim()) setFormGroup(name)
            if (oldName.trim() !== name) {
              setCollapsed((prev) => {
                const oldKey = collapseKey(id, oldName)
                if (!prev.has(oldKey)) return prev
                const next = new Set(prev)
                next.delete(oldKey)
                next.add(collapseKey(id, name))
                return next
              })
            }
          }
          setGroupTarget(null)
        }}
      />
      <ZjRuleGroupDeleteDialog
        target={deleteTarget}
        onClose={() => setDeleteTarget(null)}
        onConfirm={(id, keepRules) => {
          change((m) => deleteRuleGroup(m, id, keepRules))
          setDeleteTarget(null)
        }}
      />
      <ZjConfirmDialog
        open={confirmClose}
        title="放弃未保存的改动？"
        text="关闭后，这次在 ZJ规则 里做的改动都不会保存。"
        confirmText="放弃并关闭"
        onClose={() => setConfirmClose(false)}
        onConfirm={() => {
          setConfirmClose(false)
          onClose()
        }}
      />
      <ZjHiddenDialog open={hiddenListOpen} entries={model.hidden ?? []} onClose={() => setHiddenListOpen(false)}
        onDelete={(id) => change((m) => ({ ...m, hidden: (m.hidden ?? []).filter((h) => h.id !== id) }))} />
      <ZjToast toast={toast} onClose={() => setToast(null)} />
    </Dialog>
  )
}
