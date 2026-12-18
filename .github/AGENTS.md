# GitHub Guidelines

- Follow [issue guidelines](ISSUE_GUIDELINES.md) when drafting, creating,
  triaging, splitting or implementing community issues.
- Use the [PR template](PULL_REQUEST_TEMPLATE.md) for new and updated bodies,
  including linkage, test justification and review-relevant limitations.
- For agent-created or co-authored issues and PRs, end the body with
  `Assisted by: <model> <effort>`. Omit unavailable effort. Disclosure is
  neutral and not required of human contributors.
- The [AI-slop review](workflows/pr-ai-slop-review.md) runs default-branch
  policy. After editing agentic workflow Markdown or shared imports, run
  `gh aw compile` and commit affected `.lock.yml` files. Never edit them by hand.
