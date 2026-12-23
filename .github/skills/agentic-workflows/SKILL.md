---
name: agentic-workflows
description: Route gh-aw design, creation, diagnosis, patching, active debugging, upgrades, and local SDLC issue requests to the right strategies.
---

# Agentic Workflows Router

Follow the matching guide for workflow work or a substantial local SDLC issue;
ask if the route is unclear.

## Execution and safety

Do not create/edit workflows unless requested. Do not dispatch for evidence.
Compilation is not execution authorization: follow `.github/aw/debug-agentic-workflow.md`
live gates; never bypass gates or retry authorization failures. Use `gh aw` to
author/compile; `copilot` is a separate runtime. When dispatch is permitted and
human-validated, prefer `gh aw run` over `gh workflow run`. Bash is enabled by
default; do not restrict it unnecessarily.
Use declared safe outputs, not direct GitHub mutations, for workflow writes; load
`.github/aw/safe-outputs.md`. Follow the selected prompt's verification/output contract:
`noop` for no action, `report_incomplete` when blocked, where declared. Use only
authorized tools/credentials; never expose secrets. For authoring, also load
`.github/aw/github-agentic-workflows.md`.

For debugging sessions needing CLI setup or run-URL scoping, first load
`https://raw.githubusercontent.com/github/gh-aw/main/.github/aw/debug-bootstrap.md`
to bootstrap the shared strategy.

Debugging, incident, health, and failure-related optimization requests use the
bootstrap's intent routing before generic update, upgrade, or optimization routes,
even when the CLI is installed. Preserve the supplied guidance repository/ref
for all debugging links and public raw fallbacks; URLs showing `main` below are
defaults only when no guidance revision is supplied. Reuse already-loaded guides.
Use `.github/aw/debug-scenarios.md`; load only the selected route.

If a selected route needs a missing `gh aw`, follow the token-free Bash install
in `.github/aw/install.md`, especially in Codespaces.

Repository overlay (optional): after the matched prompt/skill, load the target repository's
`.github/aw/instructions.md` if present; use `@.github/aw/instructions.md` only in a matching checkout.
Never substitute a guidance-repository overlay. The target overlay overrides conflicting upstream defaults.

## Load and route

Read only the files needed for the task.
Use a local guidance checkout only when its repository/ref matches the requested guidance; otherwise use the resolved guidance repository/ref (default `github/gh-aw`).
If GitHub API, `gh api`, or GitHub MCP returns HTTP 403, including a token SAML-authorized for a different organization, do not retry with the same token. For public `github/gh-aw` content only, not private or enterprise repositories, fetch without authentication from `https://raw.githubusercontent.com/github/gh-aw/main/<path>`. Preserve repository-relative paths (including `.github/`); use `curl --fail --silent --show-error --location` with the raw URL. Apply this to referenced instructions and `SKILL.md` files; never send an Authorization header or token. If fetching fails, report that error rather than proceeding without required guidance.
Follow the matching prompt or skill directly. Short filenames below are in `.github/aw/`:
- Design workflows from scratch via interview: `.github/aw/designer.md`
- Repo Factory: `repo-factory.md`
- Create new workflows: `create-agentic-workflow.md`
- Configure scheduled dreaming or consolidate persistent memory: `.github/aw/create-agentic-workflow.md`, then `.github/aw/memory.md#scheduled-dreaming`; load `.github/aw/dreaming.md` only when the decision and input scope justify implementation
- Select engine and inference: `.github/aw/agentic-engine.md`
- Define a custom engine: `custom-declarative-agentic-engine.md`
- Consume, author, or document third-party connectors: `.github/aw/connectors.md`
- Azure, Foundry or Agent 365: `.github/aw/azure.md`
- Create a new connector: `.github/aw/connectors.md#author-or-extend-a-declaration`, then the repository's `.github/skills/create-connector/SKILL.md` when available
- Update existing workflows: `update-agentic-workflow.md`
- Diagnose, patch, audit, or actively debug workflows: `.github/aw/debug-agentic-workflow.md` (local-first strategy, evidence triage and live gates)
- Analyze existing runs, logs, or recurring failures: `.github/aw/analyzing-runs.md`. General repository-wide debugging or optimization requests start here with failure clustering before selecting a workflow.
- AWF model/endpoint 400s, silent cross-family sub-agent failures, `model: auto` failures, install-step 404s after a version pin, or questions about version fields: go directly to `.github/aw/debug-agentic-workflow.md#model-and-engine-misconfiguration` before suggesting model changes.
- Upgrade gh-aw, refresh sources, or fix deprecations: `upgrade-playbook.md`
- Create shared components or MCP wrappers: `create-shared-agentic-workflow.md`
- Reports: `report.md`
- Dependabot manifest PRs: `dependabot.md`; never merge manifest-only PRs, update source Markdown, and compile with `--dependabot`.
- Coverage: `test-coverage.md`
- Compact markdown charts: `asciicharts.md`
- CLI and MCP: `cli-commands.md`; logs: `gh aw logs [workflow-name] --repo HOST/OWNER/REPO`
- Workflow architecture and patterns: `patterns.md`
- Design, deploy, inspect or recover a Git-backed work queue: `.github/aw/work-queue.md`; health/debugging: `.github/aw/debug-work-queue.md`
- Optimize token usage and cost: `token-optimization.md`
- Advanced cost controls without native settings (custom AIC allowances/server size/shared org budgets): [cost management](https://github.github.com/gh-aw/reference/cost-management/#configure-advanced-cost-controls-with-admission). Explain external authority and cooperative limits; never invent frontmatter fields or promise hard caps, reservations, or mid-run cancellation.
- Design long-running multi-agent research workflows: `multi-agent-research.md`
- Add skills or agent plugins requested by the user (`skills:` / `plugins:` frontmatter, never on-the-fly installs): `skills.md`
- Local SDLC issue bootstrap: `.github/aw/squad.md`

For OTEL, OTLP, traces, observability or telemetry-driven analysis, also load
`skills/otel-queries/SKILL.md` after the matching prompt or skill.

For `tools.work-queue` in create/update/debug/upgrade, also load `.github/aw/work-queue.md` after the primary prompt. Load deployment docs, operator reference or specification only when needed.

For third-party integration setup, follow `.github/aw/connectors.md` and the
selected editable declaration's `import-schema`/`connector-documentation`.
Discover local declarations, local/pinned imports and matching `*-golden.md`
consumers; do not invent providers. `gh aw connector <id> setup --file PATH` gives
phase-specific credential names/scopes and acquisition/renewal. Bind exact approved
resources via `with`; secret NAMES only, never values. Select reads/native methods
and staged safe outputs independently. Importing must not enable capabilities,
write credentials, broad grants or live webhook ingress. Derive network hosts
from the contract. Token acquisition/refresh, consent and real provider permissions remain external.

For instruction/skill/generator edits, pack objective, constraints, routes,
verification and stop conditions within 7,500 UTF-8 bytes (8,000-byte query
limit). Defer examples/inventories; preserve safety and exact schema/command names.

<!-- instruction-prefix-end -->

## Optional reference inventory

<details>
<summary>Guidance file catalog</summary>

Use the task routes above first. This inventory is not required startup context.

- `.github/aw/action-container-substitutions.md`
- `.github/aw/agent-runtime-instructions.md`
- `.github/aw/agentic-chat.md`
- `.github/aw/agentic-engine.md`
- `.github/aw/agentic-workflows-mcp.md`
- `.github/aw/analyzing-runs.md`
- `.github/aw/asciicharts.md`
- `.github/aw/azure.md`
- `.github/aw/campaign.md`
- `.github/aw/charts-trending.md`
- `.github/aw/charts.md`
- `.github/aw/cli-commands.md`
- `.github/aw/compat.md`
- `.github/aw/connectors-authoring.md`
- `.github/aw/connectors.md`
- `.github/aw/context.md`
- `.github/aw/create-agentic-workflow-design.md`
- `.github/aw/create-agentic-workflow-evaluation.md`
- `.github/aw/create-agentic-workflow-trigger-details.md`
- `.github/aw/create-agentic-workflow-validation.md`
- `.github/aw/create-agentic-workflow.md`
- `.github/aw/create-shared-agentic-workflow.md`
- `.github/aw/custom-declarative-agentic-engine.md`
- `.github/aw/debug-agentic-workflow.md`
- `.github/aw/debug-bootstrap.md`
- `.github/aw/debug-compilation.md`
- `.github/aw/debug-evidence-triage.md`
- `.github/aw/debug-live-testing.md`
- `.github/aw/debug-model-engine-misconfiguration.md`
- `.github/aw/debug-playbook.md`
- `.github/aw/debug-scenarios.md`
- `.github/aw/debug-security-review.md`
- `.github/aw/debug-work-queue.md`
- `.github/aw/debug-workflow-evidence.md`
- `.github/aw/debug-workflow-health.md`
- `.github/aw/dependabot.md`
- `.github/aw/deployment-status.md`
- `.github/aw/designer-mappings.md`
- `.github/aw/designer.md`
- `.github/aw/doctor.md`
- `.github/aw/documentation-workflows.md`
- `.github/aw/dreaming.md`
- `.github/aw/drive-memory.md`
- `.github/aw/enclaves.md`
- `.github/aw/evals.md`
- `.github/aw/experiments.md`
- `.github/aw/formal-methods.md`
- `.github/aw/github-agentic-workflows.md`
- `.github/aw/github-mcp-server-pagination.md`
- `.github/aw/github-mcp-server-tools.md`
- `.github/aw/github-mcp-server.md`
- `.github/aw/harbor.md`
- `.github/aw/index-search.md`
- `.github/aw/install.md`
- `.github/aw/instructions.md`
- `.github/aw/intent.md`
- `.github/aw/jobs.md`
- `.github/aw/koka.md`
- `.github/aw/lean.md`
- `.github/aw/ledger.md`
- `.github/aw/linter-workflows.md`
- `.github/aw/llms.md`
- `.github/aw/loop.md`
- `.github/aw/lsp.md`
- `.github/aw/maintainer.md`
- `.github/aw/mcp-clis.md`
- `.github/aw/memory-stateful-patterns.md`
- `.github/aw/memory-wiki-comment.md`
- `.github/aw/memory.md`
- `.github/aw/messages.md`
- `.github/aw/multi-agent-research.md`
- `.github/aw/network.md`
- `.github/aw/optimize-agentic-workflow.md`
- `.github/aw/otel.md`
- `.github/aw/patterns.md`
- `.github/aw/playwright.md`
- `.github/aw/pr-finisher.md`
- `.github/aw/pr-reviewer.md`
- `.github/aw/release-workflow.md`
- `.github/aw/repo-factory.md`
- `.github/aw/report.md`
- `.github/aw/responsible-ai.md`
- `.github/aw/reuse.md`
- `.github/aw/safe-outputs-automation.md`
- `.github/aw/safe-outputs-content.md`
- `.github/aw/safe-outputs-management.md`
- `.github/aw/safe-outputs-runtime.md`
- `.github/aw/safe-outputs.md`
- `.github/aw/serena-tool.md`
- `.github/aw/shared-safe-jobs.md`
- `.github/aw/skills.md`
- `.github/aw/specification-writer.md`
- `.github/aw/squad.md`
- `.github/aw/subagents.md`
- `.github/aw/syntax-agentic.md`
- `.github/aw/syntax-checkout.md`
- `.github/aw/syntax-core.md`
- `.github/aw/syntax-engine.md`
- `.github/aw/syntax-tools-imports.md`
- `.github/aw/syntax.md`
- `.github/aw/test-coverage.md`
- `.github/aw/test-expression.md`
- `.github/aw/tla.md`
- `.github/aw/token-optimization-caching-budgets.md`
- `.github/aw/token-optimization-observability.md`
- `.github/aw/token-optimization.md`
- `.github/aw/triggers.md`
- `.github/aw/typespec.md`
- `.github/aw/update-agentic-workflow.md`
- `.github/aw/upgrade-agentic-workflows.md`
- `.github/aw/upgrade-playbook.md`
- `.github/aw/verification.md`
- `.github/aw/visual-regression.md`
- `.github/aw/work-queue.md`
- `.github/aw/workflow-constraints.md`
- `.github/aw/workflow-editing.md`
- `.github/aw/workflow-patterns.md`

</details>
