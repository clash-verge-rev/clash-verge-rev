# Issue moderation

The [participation rules](../../CONTRIBUTING.md#community-participation) apply
to external authors. The workflow reads public issues and their comments on
the default branch at 00:43 and 16:43 Beijing time, or on manual dispatch.
PR conversations are excluded. The first successful run establishes a baseline.

Open **Actions → Issue moderation → run → Summary**. The candidate rate
includes deferred posts and uses new or changed eligible posts as its denominator.
For each batch the summary shows the model, elapsed time and CLI-reported AI
credits when available. Check Copilot billing for actual charges.

Observation is the default. Summary links are public in a public repository.
Set the repository Actions variable `ISSUE_MODERATION_MODE` to override it:

| Value | Summary | Folds comments |
| --- | --- | --- |
| Unset, empty or `observe` | Public links for manual review, restoration and proposed folds, with originals for comparison | No |
| `dry-run` or any unrecognized nonempty value | Anonymous totals | No |
| `enforce` | Public links including executed folds | Yes |

Values are case-sensitive. Consider observing for a week before deciding
whether to enable enforcement. There is no automatic switch.
The model must classify a comment as a duplicate **and**
an earlier visible comment by the same author on another issue must still
match after trimming, with at least 160 characters of prose, within 24 hours.
Edited posts are eligible for review but never automatically folded.
Everything else goes to human review or stays visible. Recheck the linked
thread before manually restoring an edited comment; GitHub does not identify
the last moderator. The workflow never unmasks comments, closes issues or
posts replies.

Three comments in 30 minutes or four hours, multiple threads, long reports,
agent transcripts and replies on closed threads are screening signals only.
One invocation of the pinned Copilot CLI uses `COPILOT_GITHUB_TOKEN` for up to
12 candidates, each with at most 2,000 characters and three 350-character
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

Never use enforcement for replay tests.
