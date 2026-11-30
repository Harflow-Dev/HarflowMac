# HfRepository

Root AGENTS.md applies (`../../AGENTS.md`). Read this module's `README.md` before editing.

- Repositories expose business-level contracts over `MonitorCore` and delegate process/file I/O to
  it. Repository protocols are `@Mockable` and `Sendable`.
- Repositories are `nonisolated` classes/structs, never `@MainActor`. Asynchronous mutable state is
  protected with a lock or a private actor; synchronous snapshots are published with `@Subjected`
  (`HfUtilities`).
- Dependencies between repositories are constructor-injected concrete instances, wired once in
  `Module.initializeModule()` — not `@GlobalEnvironment` property-wrapper lookups inside each impl.
  This is deliberately simpler than per-property `@GlobalEnvironment` lookups: `Module` owns the whole
  vertical construction in one place, so passing the already-built earlier instance directly is
  simpler and equally satisfies "an initializer only resolves values registered earlier" (there is
  no property to resolve lazily — the earlier instance is just a parameter).
- `@GlobalEntry` defaults are hand-written trivial "Null*" structs, not the `@Dummyable` macro:
  several MonitorCore value types the protocols return (`TaskInfo`, `ToolError`, `CtlClient`,
  `TakeoverGrant`, …) have no zero-argument initializer and are not themselves
  `@Dummyable`, so macro-synthesized dummies were not a safe bet for every protocol here. A
  hand-written default that returns empty collections / `.notFound` failures / `Empty` publishers is
  simpler to reason about and does not depend on Dummyable's type coverage. `Dummyable` is therefore
  **not** a dependency of this package.
- `HfRepository` depends only on `MonitorCore` and `HfUtilities` — never `HfCommon`/`HfUI` (Core
  never depends on Features/UI; see the root AGENTS.md's package graph). `Format.repo` is
  duplicated locally (`Support/RepoPathFormat.swift`) to preserve this dependency boundary.
- `.define("MOCKING", .when(configuration: .debug))` on the main target; `.define("MOCKING")`
  (unconditional) on the test target.
- Tests use Swift Testing (`givenX_whenY_thenZ`, `// given / when / then`), Mockable-generated
  `Mock*` types, and `waitUntil` from `HfTestUtilities` — never a fixed `sleep`. Timing-dependent
  behaviour (the 1 s/30 s public observation cadence and readiness/preparation retries) is driven through the injected
  `Scheduling` seam by capturing and manually invoking the scheduled closure, never by waiting on a
  real timer.

- Stop acknowledgement state belongs to `TaskActionRepository` for the app session, not to a
  task VM or disk. `TaskSnapshotRepository.readRevision` uses an independent clock: its getter
  must not acquire the snapshot-state lock or invoke callbacks, because acknowledgement samples
  it while holding the action-state lock. New read/eviction and stopping invalidations publish
  after their state locks release; raw snapshot/list getters stay outside the action lock.
  Preserve per-attempt freshness, authoritative revisioned eviction and qualified-set dedup.
  Do not infer acknowledgement from durable outcome text or signal/settlement from Stop requested.

- Continue attempts belong to the shared `TaskContinuationRepository`, scoped by captured runtime,
  conversation and full source ID, with source-alias deduplication. Preserve invocation outcome
  independently of recorded-successor evidence. Empty/failed/incomplete reads never clear unknown;
  acknowledged is not completed. Keep unsafe records across navigation/runtime changes, no automatic
  launch retry, no engine-private fallback, no lock held across dependency calls/await/publication.
  Busy is shared only during invocation; future UI must consume the separate owner state. Bounds
  refuse admission rather than forgetting unsafe evidence. The standalone task caller must combine owner state with fresh current-target status authority.

- Pending launch discovery/lookup are read-only evidence, distinct from retained Stop invocation
  evidence. Never fabricate task status or clear Continue state from them. Visible leases and
  selected-detail gates must revoke synchronously, including runtime ABA transitions. No automatic
  namespace polling or mutation retry. Recorded handoff requires fresh same-ID ordinary status and
  the narrow shared-gate history admission, never legacy `resolve`. No dependency callbacks or
  publications under admission/state locks. Confirmed Stop belongs to the shared owner beyond VM
  teardown; preserve phase-aware errors/uncertainty and refuse bounded admission rather than evicting
  unsafe records. Match retained attempts to snapshot current runtime/fullID before presentation.

- Pending snapshot and task-history publication channels use nonblocking drains: mutate synchronous
  raw state first, request the latest wave, send outside owner/state/admission locks. Reentrant and
  cross-thread requests must never wait for subscriber callbacks; task-history revisions reject old
  captured payloads. Preserve immediate raw listing visibility at successful refresh/run barriers.
  These two channels intentionally use CurrentValueSubject directly to avoid wrapper callback locks.
- Recorded pending handoff qualifies the whole actual conversation ancestry before one atomic
  insertion: continuation-of first, parent-task fallback, never spawned-by; maximum32 sequential
  public status operations/120 cooperative seconds/8MiB encoded rows. Missing/pruned/unqualified
  ancestry, cycle, bounds or inconsistent root ordering is an explicit conservative admission
  failure, never a fabricated root or partial history/title insertion. Legacy resolve stays separate.

- `ToolError.displayMessage` (`Support/ToolError+Refusal.swift`) is a refusal's own sentence without its "(code)" suffix; use it only where the code is shown on a separate detail line (the area A gates and store rows), never for takeover or messaging, which keep `ToolError.message`. `StoreAttention` (`StateRecovery/`) is the one title, message and detail rule for a store refusal (`from(refusal:)`) and for an inspection of an incompatible or interrupted store (`from(inspection:)`), shared by Settings and the main window's store gate.

- `MissingFeature.sentence(canDo:)` (`Support/MissingFeature.swift`) is the one plain sentence for a feature the selected runtime does not advertise ("This Harflow runtime can't <do X>. Update Harflow to use it."), shared by Settings, the menu bar and the main window. It names no command, socket or daemon and offers no install action. `InstallRepository` only reflects the managed runtime (`.running`, `.failed`, `.installed`); the legacy uv/GitHub installer, its stages and its confirmation dialogs no longer exist.
- `MainWindowGate` and `LoadingWorkError` (`Support/MainWindowGate.swift`) live here so that features other than the main window can classify the same gates; `givesSidebarToSetupLine` stays in MainWindowFeature as an extension. The main window and the menu bar (`MenuBarViewRepository.workAvailability`, which gates the "+" button) both classify through `MainWindowGate.classify`.
- `InteractionEventNotifier` never posts an answered row: it removes the pending banner (`removeDelivered` and `removePending`) by the shared identifier `interaction:<root>|<source>|<task>|<interaction_id>` (task rows and rows without `interaction_id` keep `interaction-<event id>`), ignoring the two switches, and it touches `NotificationCentering` (removals, `authorizationStatus`) only when `canNotify()` holds. `feedAvailability` is published outside the notifier lock; a successful page is `.available`, `.unsupportedCommand` is `.unavailable`, other failures leave it, and a runtime change resets it to `.unknown`. The ledger also remembers answered identifiers, so a pending row that arrives after its answer is recorded without a banner. `NeedsYouNotificationRoute` is the pure click rule (kind and root, never a name); the app validates the identifiers it opens.
- `PreferenceIsolation` (`Support/PreferenceIsolation.swift`) is the one decision of where preferences live: `dev.harflow.mac` uses `UserDefaults.standard`; every other identity (including none, and the XCTest runner) uses an absolute-path suite under `HOME`. `Module.initializeModule()` injects `PreferenceIsolation.current.defaults` into `SettingsRepositoryImpl`, `AgentUsageRepositoryImpl` and `InteractionEventNotifier`; their default arguments stay `.standard`, and no other code constructs a `UserDefaults` suite (the CI suite guard allows exactly this file and `ScratchDefaults`). An isolated identity with a missing or relative `HOME`, or an uncreatable directory or suite, is a fatal startup error, never a fallback to `.standard`. There is no environment switch.
