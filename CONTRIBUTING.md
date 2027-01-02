# CONTRIBUTING

Thank you for your interest in contributing to **Clash Verge Rev**! This guide provides instructions to help you set up your development environment and start contributing effectively.

## DeClaude Policy

This is a formal contribution-admission policy. The project does not accept any
contribution that is generated, modified, or materially assisted, in whole or in
part, by an Anthropic model. This includes Claude, Opus, Sonnet, Haiku, Fable,
Mythos, and future derivatives developed, operated, distributed, or otherwise
controlled by Anthropic.

The policy covers code, tests, documentation, issues, pull requests, reviews,
discussions, comments, and commit messages. It applies regardless of whether
the model was used through a client, API, IDE, agent runtime, or multi-model
collaboration workflow. Passing Claude-generated work through another model for
rewriting, modification, review, or submission does not circumvent this policy.

Contributors are responsible for complying with this policy and must not conceal
the source or extent of model involvement. Maintainers may reject a contribution,
close an issue or pull request, and remove content that violates this policy.

This policy is separate from the software license and does not modify `LICENSE`,
SPDX metadata, or copyright notices.

## Internationalization (i18n)

We welcome translations and improvements to existing locales. For details on contributing translations, please see [CONTRIBUTING_i18n.md](docs/CONTRIBUTING_i18n.md).

## Community participation

Read and approve each issue, comment and pull request before an agent posts
on your behalf. This includes claiming work, promising a fix, asking to reopen
an issue and reporting progress. Do not speak for maintainers. Even with
approval, publish an investigation once and link to it elsewhere.

Share the outcome and what changed. Keep agent transcripts, tool traces,
plans and intermediate guesses out of discussions. Collapse detailed evidence.
On closed issues, explain what new evidence changes the conclusion. See the
[issue guidelines](.github/ISSUE_GUIDELINES.md) for examples.

End agent-posted or substantially agent-written contributions with
`Assisted by: <model> <effort>` (omit unavailable effort). Translation and
proofreading alone need no disclosure. Disclosure is neutral.

Repository owners, organization members, collaborators with write, maintain
or admin access, and explicitly authorized project bots are exempt from these
participation and disclosure requirements. The DeClaude Policy still applies
to everyone.

## Contribution Expectations

We welcome AI-assisted contributions when they comply with the DeClaude Policy above. AI assistance itself is not a problem. What we require is **ownership**: every pull request must show that the stated problem is understood and that the change deliberately solves it. Incoming pull requests from contributors without write access are screened by an automated review ([`pr-ai-slop-review`](.github/workflows/pr-ai-slop-review.md)) that evaluates this ownership evidence and may label high-risk submissions `ai-slop:med` or `ai-slop:high`. The policy is maintained in that file and compiled into `pr-ai-slop-review.lock.yml` (`gh aw compile`); never edit the lock file by hand. If you want to adjust the review policy, the easiest path is directing an AI coding agent to make the change — the workflow is documented in [AGENTS.md](AGENTS.md).

To make sure your contribution is assessed fairly:

- **Link a pre-existing issue.** Product bug fixes and features require one; self-scoped maintenance does not. Follow the [PR template](.github/PULL_REQUEST_TEMPLATE.md) for scope, linkage, and revert references. If a required issue is missing, ask maintainers to open or approve one before implementing. Use maintainer-approved private tracking for security-sensitive fixes that cannot be reported publicly.
- **Keep the diff mapped to the scope.** Every changed area should be explainable from the linked issue or stated maintenance scope. Unrelated refactors, formatting churn, or dependency bumps belong in separate pull requests with their own motivation.
- **Describe the problem in your own words.** A short statement of what breaks or what is needed, and why this approach fixes it, is worth more than a long generated report.
- **Validate against the reported behavior.** Show how the reported problem was reproduced and confirmed fixed. Generic checklists and raw tool output are not verification.
- **Do not pad with tests or defensive code.** New tests are not expected by default. Add a minimal test when the issue or task requires it, it reproduces the reported regression, or it guards behavior whose breakage would otherwise go unnoticed. Explain why it is needed; speculative error handling and coverage of hypothetical failure modes inflate the diff without adding value.
- **Disclose AI automation** under the [community participation rules](#community-participation), including when an agent produced or co-produced the proposed change.

If your pull request receives an `ai-slop` label, the fastest way to clear it is substantive: link (or ask us to create) the underlying issue, narrow the scope, or push implementation changes that respond to review feedback. Editing the pull request description alone does not change the assessment.

## Development Setup

Before contributing, you need to set up your development environment. Follow the steps below carefully.

### Prerequisites

1. **Install Rust and Node.js**  
   Follow the [Tauri prerequisites](https://tauri.app/start/prerequisites/) for your operating system. Use the Node.js version in [`.tool-versions`](.tool-versions); [`rust-toolchain.toml`](rust-toolchain.toml) selects the Rust version and required components when you run Cargo from this repository.

2. **Install cargo-make** with `cargo install cargo-make --locked`. Git hooks install it automatically if missing.

### Windows Users

> [!NOTE]  
> **Windows ARM users must also install [LLVM](https://github.com/llvm/llvm-project/releases) (including clang) and set the corresponding environment variables.**  
> The `ring` crate depends on `clang` when building on Windows ARM.

Additional steps for Windows:

- Ensure Rust and Node.js are added to your system `PATH`.

- Install the GNU `patch` tool.

- Use the MSVC toolchain for Rust:

```bash
rustup target add x86_64-pc-windows-msvc
rustup set default-host x86_64-pc-windows-msvc
```

### Install Node.js Package Manager

[Corepack is no longer bundled with Node.js starting with Node.js 25](https://nodejs.org/api/corepack.html). Install it globally if it is not already available, then enable it:

```bash
npm install --global corepack
corepack enable
```

Run pnpm from this repository so Corepack selects the version pinned by `packageManager` in [`package.json`](package.json).

### Install Project Dependencies

Node.js dependencies:

```bash
pnpm install --frozen-lockfile
```

Installation registers `.githooks` without replacing custom hook paths or existing default hooks. Update all active worktrees before switching: Git shares the hook path, so older checkouts without `.githooks` silently skip checks.

Ubuntu-only system packages:

```bash
sudo apt-get install -y libxslt1.1 libwebkit2gtk-4.1-dev libayatana-appindicator3-dev librsvg2-dev patchelf
```

### Download the Mihomo Core Binary (Automatic)

```bash
pnpm run prebuild
pnpm run prebuild --force  # Re-download and overwrite Mihomo core and service binaries
```

### Service Development

The app consumes the published `clash_verge_service_ipc` crate from its git tag (see [`src-tauri/Cargo.toml`](src-tauri/Cargo.toml)). To work on the Service itself, clone [`clash-verge-service-ipc`](https://github.com/clash-verge-rev/clash-verge-service-ipc) alongside `clash-verge-rev`, check out the matching tag, and temporarily point the dependency at the local path before building.

### Run the Development Server

Run these commands from the root of `clash-verge-rev`:

```bash
pnpm dev           # Start the desktop app in debug mode
pnpm dev:tauri     # Run Tauri directly with the tauri-dev feature
```

For frontend-only development, use `pnpm web:dev`. It does not start the Rust backend.

### Build the Project

Standard build:

```bash
pnpm build
```

Fast build for testing:

```bash
pnpm build:fast
```

### Clean Build

```bash
pnpm clean
```

### Portable Version (Windows Only)

```bash
pnpm portable
```

## Contributing Your Changes

### Development Workflow

Scale the work to the change. A wording fix needs a focused diff check; a change
to configuration persistence, asynchronous state, or system networking needs
evidence for the affected behavior.

1. **Define the outcome.** Identify the triggering action, relevant platform and
   configuration, and actual versus expected behavior. For a bug fix, separate
   the reported symptom from the suspected cause. State what remains unknown.
2. **Trace the affected path.** Read the relevant callers, state owners, and
   failure paths before editing. Look for an existing implementation and
   [reuse its owner](AGENTS.md#reuse-and-duplication) when the contracts match.
   Explain any non-obvious reason for keeping similar behavior separate in the
   PR approach. Follow the module rules in
   [src/AGENTS.md](src/AGENTS.md) or [src-tauri/AGENTS.md](src-tauri/AGENTS.md)
   where applicable. Choose a reproduction or observable check that can
   distinguish the old behavior from the intended result.
3. **Make the smallest complete change.** Address the confirmed cause and its
   affected instances within scope. Keep unrelated cleanup separate. Add a test
   only when justified by the contribution expectations above.
4. **Verify the result.** Use the checks below that cover the changed behavior.
   If reproduction is unavailable, explain the alternative evidence and its
   limits rather than claiming the reported problem is confirmed fixed.
5. **Review and resolve findings.** Follow [REVIEW.md](REVIEW.md). For changes
   altering concurrency, persistence, system networking, or shared-contract behavior,
   seek an independent review with fresh context. Check each finding against
   the code before changing it; return fixes to the implementer when working
   with a separate reviewer.

### Choosing Validation

Use existing checks appropriate to the affected paths; this is not a requirement
to run every command for every change. Run commands from the repository root.

| Changed behavior | Relevant checks and evidence |
| --- | --- |
| Frontend logic or state | `pnpm lint`, `pnpm typecheck`, and existing focused tests via `pnpm test <path>`; exercise the affected user interaction. |
| Rust logic | `cargo make rust-validate` and the affected failure or recovery path. Platform-specific branches require checks on those platforms. |
| IPC or event contracts | `cargo make contract-check`, frontend type checking, and inspection of both producers and consumers. |
| UI or native integration | Exercise the changed flow; use a screenshot for visual changes and the native app for window, Service/Core, DNS, or system-proxy behavior. |
| Documentation | Check wording, relative links, referenced commands, and consistency with the authoritative rule or implementation. |

Tie results to the code reviewed: identify the base/head commits for branch
comparisons and include task-relevant staged, unstaged, and untracked files in a
local review. Keep command-level results in the working conversation. For PR
descriptions, follow the [PR template](.github/PULL_REQUEST_TEMPLATE.md): include
behavioral evidence and material gaps relevant to review, omitting routine check
pass lists. No separate verification report is required. Static checks,
mocks, browser previews, native runs, and remote CI establish different things.
When code changes after verification, repeat affected checks. Attribute a failure
to the baseline only after comparing the same check on the base revision.

### Before Committing

Use `pnpm dup:check` for a full duplication report or `pnpm dup:check --base REV`
to review copies added in the tracked working tree since a Git revision. Stage
new files to include them in the diff. Add `--scope frontend` for JS, TS and
SCSS or `--scope backend` for Rust, shell and NSIS. External PRs get separate
reports after the corresponding frontend or Rust checks succeed. As in the
issue linkage check, bots, owners, members and collaborators are exempt.
The scanner uses mild mode with a 10-line, 80-token threshold and also
reports structurally similar functions (AST score ≥ 0.8, at least 60 nodes).
Similarity alone does not block a change. Check both locations against the
existing behavior, especially when moving or reformatting code.

Run the applicable checks from the validation guidance above. After formatting
or generation, inspect the final diff and stage only the intended changes.

**Code quality checks:**

```bash
# Rust backend
cargo make rust-validate
# Frontend
pnpm lint
```

**Code formatting:**

```bash
# Rust backend
cargo make rust-format
# Frontend
pnpm format
```

### Signing your commit

For external pull requests, group changes by purpose so reviewers can follow
and revert each logical change. A single commit can cover a complete fix,
including tests and necessary changes across modules. Avoid unrelated changes
in one commit, mechanical per-file splits and subjects that misdescribe the
patch. Reviewers inspect the history directly; no commit table is required.
The [participation exemptions](#community-participation) apply to this new
review. The trigger fails for confirmed unsigned commits it checks. Ambiguous
scope calls for human review, not a minimum commit count.

Signed commits are required to verify authorship and ensure your contributions can be merged. Reference signing-commits [here](https://docs.github.com/en/authentication/managing-commit-signature-verification/signing-commits).

### Submitting Your Changes

1. Fork the repository.

2. Create a new branch for your feature or bug fix.

3. Commit your changes with clear messages and make sure it's signed.

4. Push your branch and submit a pull request.

We appreciate your contributions and look forward to your participation!
