import {
  digest,
  excerpt,
  external,
  priorityThreshold,
  prose,
} from './screen.mjs'

export const limits = { DUPLICATE: 10, SPAM: 5, label: 5, close: 2 }

export function unchanged(item, current) {
  return (
    current &&
    current.id === item.id &&
    current.issue === item.issue &&
    current.comment === item.comment &&
    current.hidden === item.hidden &&
    current.time === item.time &&
    current.login === item.login &&
    current.closed === item.closed &&
    digest(current) === digest(item) &&
    external(current)
  )
}

export function protectedReason(current, allowedLabels = []) {
  const issue = current.guard
  if (
    !issue ||
    issue.locked !== false ||
    issue.isPinned !== false ||
    issue.labels?.totalCount !== issue.labels?.nodes?.length ||
    !issue.labels?.nodes
  )
    return 'Locked, pinned or incomplete metadata'
  const labels = issue.labels.nodes.map((label) => label.name.toLowerCase())
  if (labels.includes('moderation:approved')) return 'Maintainer approved'
  if (current.edited || current.created !== current.time) return 'Edited post'
  if (current.comment) {
    if (
      current.hidden ||
      current.pinned !== false ||
      current.updated !== current.created
    )
      return 'Previously modified or pinned comment'
    return
  }
  if (current.closed !== false) return 'Already closed or unknown state'
  if (
    issue.timelineItems?.totalCount !== 0 ||
    issue.comments?.totalCount !== 0 ||
    issue.assignees?.totalCount !== 0 ||
    issue.milestone !== null ||
    labels.length !== allowedLabels.length ||
    !allowedLabels.every((name) => labels.includes(name))
  )
    return 'Existing discussion, triage or maintainer override'
}

function manual(reason) {
  return { human: reason }
}

export function plan(item, current, answer, action, score, mode, remaining) {
  if (action === 'skip') return { protected: 'Changed, missing or exempt' }
  const reason = protectedReason(current)
  if (action === 'restore-manually')
    return { protected: reason, human: 'Check restoration' }
  if (reason) return { protected: reason }
  if (action === 'keep') return {}
  if (item.retry) return manual('Previous scan or retry; verify manually')
  if (score === null) return manual('Duplicate could not be verified')
  if (action === 'minimize') {
    if (!remaining.DUPLICATE) return manual('Duplicate limit reached')
    remaining.DUPLICATE--
    return { fold: 'DUPLICATE' }
  }
  if (mode === 'enforce') return manual('Duplicate-only enforcement')
  const signals = answer.signals
  const activity = item.scores ?? {}
  const automated = item.reasons.includes('automation')
  const checked = automated && item.historyComplete === true
  const broadcast =
    checked &&
    (activity['3+ repositories in 72h'] ||
      activity['5+ repositories in 72h']) &&
    (activity['similar body'] || item.templateMatch)
  const transcript =
    signals.transcript === 'clear' &&
    /<tool_use>|<background-result\b|tool[_ ]call\s*[:({]/i.test(
      prose(item.body),
    )
  const independent =
    signals.unsupported === 'clear' ||
    signals.off_topic === 'clear' ||
    signals.progress === 'clear' ||
    signals.solution === 'clear'
  const contentViolation =
    answer.verdict === 'review' &&
    answer.projectEvidence === 'absent' &&
    independent &&
    !excerpt(item.body).truncated
  const abusive = score >= 90 && contentViolation && (!automated || checked)
  if (item.comment) {
    if (!abusive || !(transcript || broadcast)) return manual('Check comment')
    if (!remaining.SPAM) return manual('Spam limit reached')
    remaining.SPAM--
    return { fold: 'SPAM' }
  }
  if (score < 50) return { record: true }
  if (!remaining.label) return manual('Label limit reached')
  const labels = []
  const strong = abusive && broadcast
  if (score >= priorityThreshold && (transcript || checked) && contentViolation)
    labels.push(score >= 90 ? 'ai-slop:high' : 'ai-slop:med')
  if (broadcast) labels.push('behavior:automation')
  remaining.label--
  if (mode === 'strict' && strong && remaining.close) {
    remaining.close--
    return { labels: [...labels, 'resolution:spam'], close: true }
  }
  return {
    labels: [...labels, 'needs-review'],
    human:
      strong && mode === 'strict' ? 'Closure limit reached' : 'Check issue',
  }
}
