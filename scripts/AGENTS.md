# Repository scripts

Group scripts by domain. Reserve `lib/` for cross-domain helpers. Preserve
package commands on moves; update workflows, sparse checkouts, imports and
generated headers together.

## Adding a validation scope

- Plan checks deterministically in `checks/<domain>.mjs`, separate from
  execution. Share classification between hooks and CI.
- Wire the decision through `checks/run.mjs` and the relevant Make tasks.
  Keep Git ref and stdin handling in `checks/hooks.mjs`. Frontend-only jobs
  call pnpm directly. Keep IPC inputs in `contract/inputs.json` aligned with
  `.github/workflows/contract-parity.yml`.
- Compare local and CI selection for a matching change, an unrelated change
  and a cross-scope move. Verify subprocess failures block the operation. Never report a
  required check as passed when nothing ran.
