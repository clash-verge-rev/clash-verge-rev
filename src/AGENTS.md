# Frontend Architecture

## Data and effects

- The backend defines generated event and notice contracts. Match handwritten
  payloads and the typed notice table to producers. `services/bus` owns event
  subscriptions, emissions and cleanup. Components own window lifecycle.
- `store` reconciles shared events and snapshots through pure reducers. Order
  reads against live events and reject stale replies by request and resource.
  Query caches own ordinary config and profile reads. Keep UI state local;
  copy authoritative data only for independently editable drafts.
- `services` owns command invocation and transport wrappers. Route backend and
  plugin mutations through shared intents. Serialize by resource, preserving
  distinct requests. Apply each intended write, command or refresh once across
  handlers, wrappers and effects. Trigger success effects only on actual
  success; preserve custom error handling without losing or duplicating errors.

## Reachability and cost

- Every `useState` or `useRef` needs a reachable change and an observable read.
  Replace fixed values with constants and remove unread refs.
- Require an external caller in the same change for exposed props, parameters,
  context members and imperative methods. Remove ignored callbacks and error
  channels. Keep branches only for reachable runtime conditions; simplify
  constant expressions and cleanup for impossible resources.
- Subscribe only to consumed state. Memoize for required identity or measured
  cost. Mount command- or subscription-producing components only where their
  UI is reachable.
- Reuse or release cache keys, timers and subscriptions on refresh. Recreate
  per-attempt resources on retry.

## Comment governance

- Add comments only for non-obvious invariants, ownership, lifecycle ordering,
  external contracts, compatibility constraints, or measured or required
  performance. Explain the mechanism and boundary when they are relevant.
- Keep comments aligned with behavior: update or remove them when behavior
  changes, and do not narrate code that is already clear from its structure.
- Keep generated files generator-owned. Change the source or generator rather
  than generated outputs, and do not add handwritten comments to generated
  files.
- Keep suppressions narrow and explain their rationale at the suppression
  boundary.
- New or modified TODO/FIXME comments require a component or team owner or an
  approved issue, and a concrete removal condition.
- Check event and notice comments against backend producers, typed consumers,
  and generated contracts before changing them.
