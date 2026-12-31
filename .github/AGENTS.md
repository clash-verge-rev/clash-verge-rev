# GitHub Guidelines

- Follow [issue guidelines](ISSUE_GUIDELINES.md) when drafting, creating,
  triaging, splitting or implementing community issues.
- Use the [PR template](PULL_REQUEST_TEMPLATE.md) for new and updated bodies,
  including linkage, test justification and review-relevant limitations.
- Follow the [participation rules](../CONTRIBUTING.md#community-participation)
  for per-post approval and exemptions. When disclosure applies, end the
  issue, comment or PR with `Assisted by: <model> <effort>`.
- The [AI-slop review](workflows/pr-ai-slop-review.md) runs default-branch
  policy. After editing agentic workflow Markdown or shared imports, run
  `gh aw compile` and commit affected `.lock.yml` files. Never edit them by hand.
