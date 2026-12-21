# Desktop Integration

- Apply [crate ownership](../crates/AGENTS.md#choose-the-owner-first) before
  editing callers. Fix incorrect inputs or misuse of a correct result here.
  Application use cases decide when to persist, apply or notify.
- Commands validate transport input, delegate to use cases and map results
  and errors to IPC. Tauri wires dependencies, desktop lifecycle, windows,
  tray and event delivery. Preserve typed notifications, event names, status
  values and payload compatibility with frontend consumers.
- `config` owns source configuration, drafts and persistence coordination.
  Storage adapters handle persistence and recovery. Preserve existing files,
  missing-field defaults and migration behavior when changing formats.
- Classify every Verge patch field in the effects layer, including no-op and
  platform-specific fields. Reconcile in dependency order. Before publishing
  async results, verify the target and inputs still match. Publish rollbackable
  state only after persistence and commit. On failure preserve applied runtime
  effects, independent commits, their notifications and the error.
- Acquire configuration-write, configuration-update, Core lifecycle and DNS
  ownership in that order as needed. Preserve independent transactions and
  release synchronous guards before suspension.
- Reuse backend retry policy, preserving attempts, delays and terminal errors.
  Monitor lifetime, condition waits and candidate fallback have separate contracts.

## Comment governance

- IPC and schema comments must identify authoritative producers and types,
  state compatibility requirements, and stay synchronized with generated
  bindings and consumers.
- Lifecycle, rollback and platform comments must state scope, deadlines,
  partial effects and relevant `cfg` branches.
- Persistence and lock-order comments must name the owning component and
  acquisition order.
- Write new and modified comments in English.
