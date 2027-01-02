# Workspace Crate Architecture

## Choose the owner first

- For each changed domain rule, find the crate that owns its invariant.
  Implement the change there, extending its API as needed. Callers must not
  duplicate the rule or override its result. For example, `dns-policy` decides
  whether confirmation still applies; the app supplies settings and persists
  the decision.
- If no crate owns it, assess extraction before adding application-local logic.
  Identify inputs, callers and what a small public API can verify. Extract for
  a real ownership, dependency, portability or testing boundary. Keep a module
  for mere relocation or forwarding. Leave unrelated legacy code in place.
- Keep domain types, parsing, validation and transitions independent of Tauri,
  OS APIs and implicit app state. Framework-independent application modules
  compose capabilities, translate results and coordinate cancellation and
  timeouts. Resolve paths and settings there. Inject only required values and
  operations. Filesystem, network, process, IPC and OS adapters implement
  consumer-defined contracts; platform adapters may own runtime startup when
  resource lifetime requires it.

## Dependencies and API

- Check the owning crate's public operations and private helpers before
  adding another parser, normalizer, default or validation path. Share the
  rule inside that crate and expose only what callers need.
- If similar code spans crates, check whether the application can pass an
  existing typed result between them. Respect the dependency boundary below.
  Similar syntax alone does not justify a new crate, trait, macro or public API.
- Under `crates/`, the only permitted dependency on another workspace member
  is `clash-verge-logging`;
  logging itself depends on no member. This covers normal, build, dev,
  optional, renamed and target-specific dependencies. Never import sources,
  generated bindings or fixtures from siblings or `src-tauri`.
- Prefix product libraries with `clash-verge-`, inherit workspace lints,
  reuse workspace dependency versions and enable only required features.
- Design for current callers. Prefer concrete inputs and typed outcomes over
  speculative DTOs or generic helpers. Use closures for single operations,
  traits for cooperating methods, `impl Future` for caller scheduling and
  dynamic dispatch for heterogeneous implementations.
- Distinguish success, state change and required follow-up in names and
  return values. Reduce parameters only when input sources remain clear.
- Call through directly unless a wrapper names a policy, protects an invariant,
  adapts a boundary or makes the caller clearer. Test the operation that
  owns the behavior rather than adding a forwarding layer for tests.
- Read changed APIs at real call sites. Name operations for their effects,
  including mutation and resource acquisition. Make argument roles, precedence
  and outcomes clear. Use named fields or variants when positional flags,
  placeholders or tuples hide a meaningful distinction. Keep simple predicates
  simple and avoid forwarding layers that add no contract.
- Expose snapshots, operations or guards. Avoid redundant cloning and
  serialization without weakening snapshot or transaction isolation. Measure
  before adding inline hints, pools, caches or parallelism for speed.
- Define `thiserror` errors in `error` and preserve public re-exports. Reserve
  `unwrap()` and `expect()` for internal invariants. Propagate invalid required
  external input; default only where the contract defines a meaning.

## Comments and contracts

- Document only essential public API guarantees that callers cannot infer
  from the signature, such as cancellation or rollback semantics.
- `SAFETY` comments must state the exact unsafe preconditions and the checks
  that establish them.

## Background work and failures

- One owner orders start, replacement, shutdown and cleanup. In the app use
  [`clash-verge-task`](clash-verge-task/src/lib.rs) for coalescing jobs and
  replaceable sessions. Call sites supply policy, callbacks and runtime.
  Match delivery guarantees to callers; coalesce only skippable requests.
- Use typed requests and distinguish requested from completed effects. Return
  actual outcomes to waiters without taking locks they hold. Cancel at safe
  boundaries: cancellation cannot undo issued effects. Finish or reconcile
  them. Define publication, retry and rollback on failure, timeout or cancellation.

## Verification

- Set `[package.metadata.cvr] platform` to `portable`, `native` (cross-platform
  native) or `linux`. Reassess after changes to `cfg`, build scripts or platform
  dependencies. Validate on affected platforms; `cargo make rust-scope --all --deep`
  plans by OS, not architecture.
- Run `cargo make crate-boundaries` after dependency changes and
  `cargo make crate-validate <crate>` separately per affected crate to expose
  missing features. Test public contracts with local inputs, without the app,
  Core or user config. Prefer paused Tokio time or an injected clock. Separately
  verify production inputs, persistence and publication.
- For new crates, fuzz the public boundary before tuning, covering malformed
  input, fallbacks and data-loss risks. Save corpus, revision and dependency
  resolution. Try at least one targeted optimization under identical workloads
  and build settings. Record gains, flat results, regressions and retention
  rationale. Fuzz again and replay the corpus against the final candidate,
  comparing preserved outputs, diagnostics and errors with baseline.
