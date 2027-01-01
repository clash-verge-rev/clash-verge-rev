# Issue moderation

The [participation rules](../../CONTRIBUTING.md#community-participation) apply
to external authors. The workflow reads public issues and their comments on
the default branch at 00:43 and 16:43 Beijing time, or on manual dispatch.
PR conversations are excluded. Both scan modes exclude GitHub `Bot` authors
and logins ending in `[bot]` from indexing, screening and model context.
Human replies on bot-created issues remain eligible. The first successful
incremental run establishes a baseline.

Under **Run workflow**, choose **Incremental** (the default for manual and
scheduled runs) or **Replay**. Replay screens eligible posts created or last
edited in the past seven days, including previously processed posts. It uses
the latest available text and current thread status. Each group of up to 12
candidates consumes a separate Copilot invocation. Replay always uses
Observe with public review links, even when the repository configures another
mode. It neither downloads nor publishes a checkpoint. Incremental scans skip
successful runs titled `Issue moderation (Replay)` when locating their state.

Open **Actions → Issue moderation → run → Summary**. The candidate rate
includes deferred posts and uses eligible posts screened in that run as its denominator.
For each batch the summary shows the model, elapsed time and CLI-reported AI
credits when available. Check Copilot billing for actual charges.

Observation is the default. Summary links are public in a public repository.
Set the repository Actions variable `ISSUE_MODERATION_MODE` to override it:

| Value | Summary | Writes |
| --- | --- | --- |
| Unset, empty or `observe` | Strict preview with public links, also used by Replay | No |
| `dry-run` or any unrecognized nonempty value | Anonymous totals | No |
| `enforce` | Actions and review queue | Verified duplicate comments only |
| `balanced` | Actions and review queue | Duplicate and spam folds, issue labels |
| `strict` | Actions and review queue | Balanced plus narrowly scoped spam closures |

Values are case-sensitive. Consider observing for a week before deciding
whether to enable enforcement. There is no automatic switch.
For a duplicate fold the model must classify a comment as a duplicate **and**
an earlier visible comment by the same author on another issue must still
match after trimming, with at least 160 characters of prose, within 24 hours.
Edited posts are eligible for review but never automatically folded.
For Balanced and Strict, provision `needs-review`, `moderation:approved`,
`behavior:automation`, `ai-slop:med`, `ai-slop:high` and `resolution:spam`.
The workflow never removes labels, restores comments, locks threads, deletes
content or posts replies. To pause writes set the mode to `observe`.

### Action rules

- Spam folds require at least 90 points, an untruncated post, explicit absence
  of useful project evidence and a clear independent content violation.
  They also require a clear transcript with a literal tool marker outside
  quotes and code fences, or a verified broadcast. A broadcast requires an
  automation marker, complete public search, at least three repositories
  and a similar body or matching template. A repeated footer alone is insufficient.
- Eligible issues at 30 to below 50 are recorded only. From 50, add
  `needs-review` unless closing. Mark verified broadcasts `behavior:automation`.
  At 70, add `ai-slop:med` (at 90, `ai-slop:high`) only with clear content
  evidence, a checked automation marker or transcript, and explicit absence
  of project evidence in an untruncated post. These indicate risk.
- Only Strict can close a verified broadcast meeting the spam criteria.
  Add `resolution:spam` with the risk and behavior labels, then recheck the
  issue before closing as `not planned`. A failed write stops the scan.
  Inspect the action log for partial results before retrying.
- Per run, reserve up to 10 duplicate folds, 5 spam folds, 5 issue label
  sets and 2 closures. Overflow goes to human review. A closure over budget
  can still get `needs-review`.
- Locked, pinned, approved and edited targets are protected. Closed issues,
  discussion, existing labels, assignments, milestones, reopenings and label
  removals block issue actions. Comments are checked separately. GitHub lacks
  full restoration history: only newly seen comments with matching creation
  and update times qualify. Retries after failed scans and reruns require
  manual review. To override, unminimize, remove labels or reopen; apply
  `moderation:approved` to protect the thread from future writes.

**Human review required** and the actions table open first. Automation rates
exclude protected items, including manual restoration reminders that remain
in the human queue. Overall automation counts decisions needing no
follow-up. Risk automation counts completed interventions among non-Keep
items; record-only and pending human reviews never count as interventions.
Empty denominators show N/A. Observe and Replay show simulated rates.

## Review priority

Observe (including Replay) and live modes show three groups even when
empty. Expand **Priority** (70 or more), **Review**
(30 to below 70) or **Keep** (below 30) to inspect ordinary decisions.
Each table lists direct links, scores, decisions, screening reasons and
evidence in descending score order, without post bodies.
Expand **Completed decisions** for counts by decision and screening reasons,
including skips. Dry runs show only this anonymous summary.
Duplicate checks and manual restoration retain their own decisions.
Scores rank posts and do not estimate the probability of AI authorship.

| Evidence | Clear | Uncertain |
| --- | ---: | ---: |
| Repeated progress updates or repeated solutions without new evidence (take the higher value once) | 40 | 20 |
| Unsupported certainty | 40 | 20 |
| Off-topic content | 35 | 17.5 |
| Raw agent transcript | 75 | 37.5 |

The model identifies evidence and its strength in the same classification
request. The script adds independent signals up to 100. Screening signals
contribute no points. A content keep contributes 0. A duplicate scores 95 only
after the live checks confirm it; otherwise it stays unscored for review.
No score authorizes folding, even at 100.

## Automation evidence

Personal feedback, thanks and follow-up questions normally stay visible.
Short posts still receive the same checks. The model evaluates content;
the script checks for a generator footer (25) or an explicit automatic
submission notice (45). It counts one of these. AI assistance disclosures
alone carry no points.

Only queued posts with such a marker trigger a public GitHub issue search,
once per author per run. The script examines up to 100 recent results across
the relevant windows. For each post it counts repositories with issues
created by that author in the preceding 72 hours, including the current
issue: 3–4 repositories add 15 points and 5 or more add 25. Only the
strongest match in another repository counts:

- 20 for the same sequence of at least three Markdown headings on generated posts.
- 25 for the same generator footer after removing its timestamp.
- 35 for similar prose excluding generator footers (at least 160 characters, Jaccard similarity of
  at least 0.85 over sets of eight-character substrings).

Template matches qualify independently even when a stronger match supplies
the points. Truncation is checked after redaction.
These points can raise a content keep to manual review at 30. The report
notes incomplete searches; unavailable results add no activity points.
Only aggregate evidence is retained for scoring. Other repositories' posts
and identifiers stay out of the prompt and report.

## Screening and recovery

Three comments in 30 minutes or four hours, multiple threads, long reports,
agent transcripts and replies on closed threads are screening signals only.
Length screening uses more than 1,000 characters of prose for both issues
(including the title) and comments. It adds no points.
One invocation of the pinned Copilot CLI uses `COPILOT_GITHUB_TOKEN` for up to
12 candidates, each with at most 2,000 characters (first 1,500 and last
500 for longer posts) and three 350-character
excerpts from the preceding week.
The CLI reads the complete prompt from stdin with streaming disabled.
Only a JSON array with one valid verdict per candidate is accepted.
Empty batches report the scan type, indexed count and skipped inference.
On classification failure the summary shows a sanitized failure category
and available usage metrics. Raw CLI output stays out of the report.
A failed scan, invalid response or quota
failure leaves the last successful checkpoint in place. Check the failing
step and rerun manually after resolving the cause.

The `moderation-state` artifact stores the scan boundary and content digests
by node ID, without post bodies. Each scan overlaps by five minutes and holds
the boundary back for deferred candidates. Preserve the last successful
artifact (30-day retention); a missing artifact blocks processing. Review
the gap before deliberately starting a new workflow history. Several edits
between scans are represented by the latest visible version.
