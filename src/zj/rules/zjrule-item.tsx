// ZJ 定制：着色主体 6:1:1，删除独占末尾 32px 空白槽；整块状态区可点击，行高固定。
import {
  DeleteForeverRounded,
  DragIndicatorRounded,
  WarningAmberRounded,
  ToggleOnRounded,
  ToggleOffRounded,
  VisibilityRounded,
  VisibilityOffRounded,
} from '@mui/icons-material'
import {
  Box,
  IconButton,
  ListItem,
  Tooltip,
  alpha,
  styled,
} from '@mui/material'

import { describeLogicValue, isLogicRuleType, translateLogicToMihomo } from './zj-logic-rule'
import { ZJ_RULE_DELETE_WIDTH, ZJ_RULE_GRID_COLUMNS, ZJ_RULE_ROW_HEIGHT, zjRuleAreaClick, zjStopRuleAreaEvent, zjRuleSurface, zjRuleSurfaceVariables } from './zjrule-style'
import {
  detectProcessMode,
  PROCESS_MODE_LABEL,
  supportsNoResolve,
  type ZjRuleItem,
} from './zjrules-doc'

interface Props {
  rule: ZjRuleItem
  warnings: string[]
  hidden: boolean
  inheritedHidden: boolean
  onVisibility: () => void
  /** 拖动手柄；不传时不显示手柄（比如搜索中） */
  handleRef?: (element: Element | null) => void
  onOpen: () => void
  onToggle: (enabled: boolean) => void
  onDelete: () => void
}

export const ZjRuleItemView = ({
  rule,
  warnings,
  hidden,
  inheritedHidden,
  onVisibility,
  handleRef,
  onOpen,
  onToggle,
  onDelete,
}: Props) => {
  const logicOp = isLogicRuleType(rule.type) ? rule.type : null
  const logicInfo = logicOp ? describeLogicValue(logicOp, rule.value) : null
  const logicTranslated = logicOp ? translateLogicToMihomo(logicOp, rule.value) : null
  const primaryText = logicInfo?.summary || rule.value || '-'
  const primaryTitle = logicOp
    ? `${rule.type},${rule.value}\nMihomo: ${logicTranslated?.ok ? `${logicOp},${logicTranslated.payload},${rule.policy}` : '表达式有误'}`
    : rule.value
  const modeTag =
    rule.type === 'PROCESS-NAME'
      ? PROCESS_MODE_LABEL[detectProcessMode(rule.value)]
      : logicInfo
        ? `${logicInfo.count} 条件`
        : ''
  const ruleHidden = hidden || inheritedHidden
  const areaStyle = {
    minWidth: 0, width: '100%', height: '100%', p: 0, m: 0, border: 0,
    boxSizing: 'border-box', appearance: 'none', borderRadius: 0, display: 'flex', alignItems: 'center', justifyContent: 'center',
    font: 'inherit', cursor: 'pointer', color: 'text.primary',
    '&:focus-visible': { outline: '2px solid', outlineColor: 'primary.main', outlineOffset: '-3px' },
    '&[aria-disabled="true"]': { cursor: 'not-allowed', color: 'text.secondary' },
  } as const
  return (
    <ListItem dense onClick={onOpen} sx={({ palette }) => {
      const surface = zjRuleSurface(palette, { enabled: rule.enabled, hidden: ruleHidden, policy: rule.policy })
      return {
        display: 'grid', gridTemplateColumns: `minmax(0, 1fr) ${ZJ_RULE_DELETE_WIDTH}px`,
        height: ZJ_RULE_ROW_HEIGHT, minHeight: ZJ_RULE_ROW_HEIGHT, maxHeight: ZJ_RULE_ROW_HEIGHT,
        width: '100%', boxSizing: 'border-box', minWidth: 0, p: 0, gap: 0,
        borderRadius: '8px', overflow: 'hidden', mb: '6px', alignItems: 'stretch',
        cursor: 'pointer', color: palette.text.primary,
        ...zjRuleSurfaceVariables(surface, 'normal'),
        '&:hover': zjRuleSurfaceVariables(surface, 'hover'),
        '&.Mui-selected, &:focus-visible, &.Mui-selected:hover': zjRuleSurfaceVariables(surface, 'selected'),
      }
    }}>
      <Box data-zj-rule-body sx={{ display: 'grid', gridTemplateColumns: ZJ_RULE_GRID_COLUMNS, minWidth: 0, height: '100%', overflow: 'hidden', borderRadius: '8px', p: 0, gap: 0 }}>
      <Box data-zj-rule-segment="category" sx={{ background: 'var(--zj-rule-category)', display: 'flex', alignItems: 'center', minWidth: 0, boxSizing: 'border-box', px: 0.5, py: 0.5, gap: 0.25, overflow: 'hidden' }}>
        {handleRef && <Box ref={handleRef} title="拖动调整顺序，可拖到其它分组" onClick={(e) => e.stopPropagation()}
          sx={{ display: 'flex', alignItems: 'center', alignSelf: 'stretch', flexShrink: 0, cursor: 'grab', color: 'text.secondary', touchAction: 'none' }}>
          <DragIndicatorRounded fontSize="small" />
        </Box>}
        <Box sx={{ flex: 1, minWidth: 0 }}>
          <StyledPrimary title={primaryTitle}>{primaryText}</StyledPrimary>
          <Box sx={{ display: 'flex', flexWrap: 'nowrap', alignItems: 'center', gap: 0.5, minWidth: 0, height: 20, overflow: 'hidden', mt: '2px' }}>
            <StyledTypeBox title={`${rule.type}${modeTag ? ` · ${modeTag}` : ''}`}>
              {rule.type}{modeTag ? ` · ${modeTag}` : ''}
            </StyledTypeBox>
            <StyledSubtitle title={`${rule.policy}${rule.noResolve && supportsNoResolve(rule.type) ? ' · no-resolve' : ''}`} sx={{ color: 'text.primary', minWidth: 0, maxWidth: '45%', flex: '0 1 auto' }}>
              {rule.policy}{rule.noResolve && supportsNoResolve(rule.type) ? ' · no-resolve' : ''}
            </StyledSubtitle>
            {rule.comment && <StyledSubtitle data-zj-rule-comment title={rule.comment} sx={{ color: 'text.secondary', fontStyle: 'italic', flex: '1 1 0', minWidth: 0 }}># {rule.comment}</StyledSubtitle>}
          </Box>
        </Box>
        {warnings.length > 0 && <Tooltip title={warnings.join('；')}><WarningAmberRounded fontSize="small" sx={{ color: 'warning.main', flexShrink: 0 }} /></Tooltip>}
      </Box>
      <Tooltip title={inheritedHidden ? '被分组隐藏，请在组头取消隐藏；此处不会修改整个分组' : ruleHidden ? '已隐藏，点击显示（仅影响连接列表）' : '显示中，点击隐藏（不影响规则生效）'}>
        <Box component="button" type="button" data-zj-rule-segment="visibility" aria-label="显示规则" aria-pressed={!ruleHidden} aria-disabled={inheritedHidden || undefined}
          onClick={zjRuleAreaClick(onVisibility, inheritedHidden)} onPointerDown={zjStopRuleAreaEvent} onKeyDown={zjStopRuleAreaEvent} onKeyUp={zjStopRuleAreaEvent}
          sx={{ ...areaStyle, background: 'var(--zj-rule-visibility)', color: ruleHidden ? 'text.secondary' : 'primary.main' }}>
          {ruleHidden ? <VisibilityOffRounded aria-hidden sx={{ width: '90%', maxWidth: 20 }} /> : <VisibilityRounded aria-hidden sx={{ width: '90%', maxWidth: 20 }} />}
        </Box>
      </Tooltip>
      <Tooltip title={rule.enabled ? '已启用，点击停用' : '已停用，点击启用'}>
        <Box component="button" type="button" role="switch" data-zj-rule-segment="enabled" aria-label="启用规则" aria-checked={rule.enabled}
          onClick={zjRuleAreaClick(() => onToggle(!rule.enabled))} onPointerDown={zjStopRuleAreaEvent} onKeyDown={zjStopRuleAreaEvent} onKeyUp={zjStopRuleAreaEvent}
          sx={{ ...areaStyle, background: 'var(--zj-rule-enabled)', color: rule.enabled ? 'primary.main' : 'text.secondary' }}>
          {rule.enabled ? <ToggleOnRounded aria-hidden sx={{ width: '90%', maxWidth: 28, height: 28 }} /> : <ToggleOffRounded aria-hidden sx={{ width: '90%', maxWidth: 28, height: 28 }} />}
        </Box>
      </Tooltip>
      </Box>
      <Box data-zj-rule-delete-slot sx={{ width: ZJ_RULE_DELETE_WIDTH, height: '100%', display: 'flex', alignItems: 'center', justifyContent: 'center', background: 'transparent' }}>
        <Tooltip title="删除规则"><IconButton aria-label="删除规则" size="small" onClick={zjRuleAreaClick(onDelete)} onPointerDown={zjStopRuleAreaEvent} sx={{ width: 28, height: 28, p: 0.25 }}><DeleteForeverRounded fontSize="small" /></IconButton></Tooltip>
      </Box>
    </ListItem>
  )
}

const StyledPrimary = styled('div')`
  font-size: 15px;
  font-weight: 700;
  line-height: 1.5;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
`

const StyledSubtitle = styled('span')`
  font-size: 13px;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
`

const StyledTypeBox = styled('span')(({ theme }) => ({
  display: 'inline-block',
  minWidth: 0,
  maxWidth: '40%',
  flex: '0 1 auto',
  boxSizing: 'border-box',
  overflow: 'hidden',
  textOverflow: 'ellipsis',
  whiteSpace: 'nowrap',
  border: '1px solid',
  borderColor: alpha(theme.palette.primary.main, 0.5),
  color: alpha(theme.palette.primary.main, 0.9),
  borderRadius: 4,
  fontSize: 10,
  padding: '0 4px',
  lineHeight: 1.5,
}))
