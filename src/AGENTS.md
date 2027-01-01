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

## Shared UI and behavior

- Check base and shared components and nearby domain views before adding a
  variant. Use composition or focused props for differences in labels, fields
  and actions. Keep independent interaction flows in their owning views.
- Share parsing, filtering, validation and formatting as pure functions when
  they need no React state, context or lifecycle. Keep hooks focused on the
  parts that do.
- Before subscribing or adding a cache or timer, check whether an existing
  provider, hook or service already supplies the result for the same resource
  and lifetime. Calling the same hook twice can still create two subscriptions.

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

## Generated files and suppressions

- Keep generated files generator-owned. Change the source or generator rather
  than generated outputs, and do not add handwritten comments to generated
  files.
- Keep suppressions narrow and explain their rationale at the suppression
  boundary.
