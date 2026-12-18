# Repository scripts

Group scripts by responsibility, not by who invokes them. Keep build, release,
CI, i18n, macOS and performance tools in their own directories. Put a helper in
`lib/` only when multiple domains use it. Keep package commands stable when
moving files; update workflow paths, sparse checkouts, imports and generated
headers together.

## Adding a validation scope

- Put path classification in `checks/<domain>.mjs`. Keep it independent of
  task execution. Reuse the same decision in Git hooks and CI.
- Wire the decision through `checks/run.mjs` and the relevant Make tasks.
  Keep Git ref and stdin handling in `checks/hooks.mjs`. Frontend-only jobs
  call pnpm directly. Keep IPC inputs in `contract/inputs.json` aligned with
  `.github/workflows/contract-parity.yml`.
- Check a matching change, an unrelated change and a move across scopes.
  Verify that each selects the same checks locally and in CI, and that a
  failing check blocks the operation.
