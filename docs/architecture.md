# Architecture

The Swift packages preserve the coordinator → navigation view → view → view model → use case → repository chain. Shared UI and utilities are in HfFoundation; domain transport remains MonitorCore; repository implementations are in HfCore; feature composition is in HfFeatures. The importable Harflow SwiftPM library (`macos/HfFeatures/Harflow`) assembles the application and retains its shell tests. A thin HarflowHost Xcode application target in `macos/Harflow.xcodeproj` (its entry wrapper, Info.plist and icons live in `macos/HarflowHost/`) owns the single process entry point and app product. It calls the library dispatcher, which handles the sole packaged-startup diagnostic before invoking SwiftUI application startup.

User-facing terminology and retained public compatibility names are documented in
[the terminology guide](terminology.md).

Production Module constructs one ManagedRuntimeCoordinator and injects it into ManagedToolEnvironmentRepository and ManagedInstallRepository. Startup consumers join the same attempt; retained failures require explicit retry. MonitorCore owns acquisition, private installation locking, hash verification, offline binary installation, qualification, immutable generations, and external launchers. App ctl/setup access binds the qualified generation; external launchers resolve the active pointer once. External runtime selection and legacy installer controls remain hidden. See [managed runtime](managed-runtime.md).

`macos/build-app.sh` delegates application building and resource packaging to that Xcode target, including the app icon, both menu template images and dependency resource bundles, then verifies the local ad-hoc signature. Developer ID, notarization, distribution, and Xcode Cloud are outside this phase.

Ctl/setup commands and asynchronous store readers validate the selected runtime and lexical state root before operations. See [MonitorCore compatibility](../macos/HfCore/MonitorCore/README.md). Managed readiness precedes those gates; no task history is scanned while preparation or qualification is unavailable. Startup uses a reuse-only installer check under the permanent lock. Explicit install/update alone permits acquisition. `RuntimeSetupState` publishes equality-deduplicated setup status shared by the sidebar, Settings, and coordinator action gates. The window displays a neutral setup detail until qualified readiness.

## Main window shell and composer

The M04 shell follows approved HarflowDesign commit `5b37a3d4d4d06b3d96c517cd384892e1ac6883cf`, `v2/docs/m04-proposal.md`, `v2/scripts/screens-m04-proposal.js` and `v2/styles/m04-proposal.css`. `MainWindowCoordinator` retains one composer VM per window. New task and Command-N select its inline destination; workflow launch retains its existing confirmation surface. The root owns the shared sidebar VM observation lifetime across expanded and collapsed navigation. Running and Recent have independent native outlines and transition relays; only Recent owns the history sentinel. The 264-point sidebar becomes a 56-point navigation rail when collapsed.

Composer request revision, full requested values and runtime identity fence preparation and submission. Unsupported values remain correctable. A submitted operation with an unknown outcome cannot be replayed through navigation, remount or Command-N. Only a definitive settings refusal reopens editing. Cached qualification is read on appearance; explicit harness checks remain separate user actions. Per-repository choices are window-local memory, with native read-only and blank turn-limit defaults. The + popover stays inspectable while submitted values are locked. Setup readiness and initial task-list readiness are separate axes; list failures never initiate acquisition. Model, effort and turn-limit controls come from `BackendCatalog.controls(for:)`, which maps the engine-reported `backends` facts to supported, unsupported or unknown per control and is unknown unless the catalog is available; no feature keys a control on a backend name.

## Selected conversation successor observation

`task-successors.v1` supplies recorded direct continuation edges outside the currently loaded sidebar history. `TaskSuccessorPage` validates the echoed predecessor, recorded-task scope, direct parent/continuation provenance and present readiness metadata. Each page uses a fresh capability handshake and the same qualified runtime identity. Native bounds include a 256 KiB document, 128 KiB aggregate item payload, 2048-byte UTF-8 cursor, four pages/400 rows per refresh and a 32-predecessor frontier. Omitted readiness stays unknown.

Each selected task-detail repository owns its bounded successor inventory separately from session-related records and global task history. It resolves observed successor detail without requiring the row to enter Recent. A complete healthy fresh traversal reconciles successor-owned observations; incomplete or failed reads retain earlier observations and label the health. Candidate inventory is limited to 400 rows and retained successor inventory to 800; overflow remains incomplete. Selection/runtime changes, cancellation and disposal fence stale results. Changed scoped inventories trigger presentation updates; unchanged polling does not republish them. Discovery follows public reads and acknowledged continuation without replaying the mutation or changing its captured target. Recorded-task absence never proves that a launch or reservation does not exist.

`TaskContinuationRepository` separately owns app-session Continue invocations. It captures runtime,
conversation and full source identity, serializes admission, shares task busy only during the command,
and retains invocation uncertainty across navigation and runtime selection. Explicit bounded successor
checks supply independent recorded-edge evidence; empty/incomplete reads never prove that no pending
launch exists. Standalone task controls consume the owner through their view repository. See the [repository guide](../macos/HfCore/HfRepository/README.md#continue-attempt-ownership)
for admission, bridging and retention bounds.

## Task draft retention

The standalone task composer keeps its unsent message across navigation that unmounts the task view (Task, Pending
launches, Task). `MainWindowCoordinator` owns a `TaskDraftStore`, a plain main-actor class whose maps are not
observable, so reading it from the view builder or a listing callback invalidates nothing. A draft is a
`TaskDraftCell` holding only its text, stored only while nonempty (whitespace-only text counts as nonempty and is
kept byte for byte). The builder resolves a read-only `TaskDraftMount` for the conversation, held in the task view's
`@State`, and the composer receives only a text binding (`MessageBoxView.text`); without it the composer keeps its
text locally, as the Group, Parallel, workflow and New task mounts do. Typed task-detail sends clear only the captured original draft cell and edit revision after a recognized accepted receipt. Concurrent edits, navigation and draft re-keying preserve newer drafts; errors and unconfirmed submissions retain them. Other composer callers retain their existing local admission behavior. Drafts are app-session state: nothing is written to disk or sent to the engine.

A conversation's key and members come from one function, `conversationKeyAndMembers(for:)`, with the same rules as
the task view's identity: orchestrator and harness-session membership first, else the qualified continuation and
parent links of `Lineage`, never `spawned_by`. Each stored draft remembers the task ids it was written under (its
known members) and the current task of the mounted view model at the last edit (its owner). These are draft
ownership aliases only and nothing else reads them: not an action target, an engine identity, Continue proof or
routing. On every listing change the coordinator reconciles the store against a member to conversation map built
once per listing: known members are unioned with the current members of the conversation holding them (so a
continuation that appeared while the task was closed, or an earliest member pruned later, still finds the draft),
and mounted composers follow the conversation (a mount's membership is the current conversation's, replaced from the
listing each time; it rebinds to its own conversation's draft or a fresh one if its draft is homed elsewhere or hidden). When a draft's known members now sit in several conversations (a
branch split) it stays with the one holding its owner task, else the one holding the oldest surviving known member,
the rule the sidebar and an open task view use to follow a pruned conversation. When two or more stored drafts end
up in one conversation (a join) they are never merged: the one whose owner is in the conversation, then the most
recently edited, is shown; the others stay stored but hidden, are never shown again automatically and are never
deleted. There is no cap or eviction. A draft whose known members are all pruned in one update stays in memory,
attached to nothing, until the app quits.

## Pending-launch ownership

`PendingLaunchRepository` owns visible read leases, full-ID selection gates, bounded inventory and
exact lookup evidence, and app-session Stop invocations. Runtime changes synchronously revoke old
reads and prepared confirmations, including A→B→A transitions. Confirmed commands outlive view
teardown; invocation outcomes remain separate from discovery. No timer or mutation retry is added.

Recorded handoff uses `TaskListRepository.admitRecorded`, never legacy `resolve`. It reads fresh
same-runtime target and retained conversation ancestry before one gated insertion, following
`continuationOfTaskID ?? parentTaskID`, with 32-read/120-second/8-MiB bounds. Missing, pruned,
unqualified, cyclic or bounded ancestry fails without partial admission. No invented root is used.
Normal task history and admission share a revisioned nonblocking publication drain; raw listing
visibility updates synchronously, and subscriber callbacks run outside owner locks. See the
[repository guide](../macos/HfCore/HfRepository/README.md) for bounds and action semantics.
The native "Pending launches" screen is the first caller. `PendingLaunchesVM` acquires one read lease in
`didAppear` (the owner starts a fresh read), releases it in `didDisappear`, and projects each snapshot to
`(runtimeIdentity, inventory, the lookup stored for its own lease)`; other leases' lookups and Stop attempts
never rebuild. Presentations (the inventory and the selected launch's detail) are built off the main actor
with a generation token. The mapping also uses a read-observed flag (set once this appearance has seen a
read in flight): an idle inventory with no result after that shows the failed state instead of an endless
skeleton. A refused lease shows the failed state; "Check again" sits below the rows; there is no polling.

Selecting a row binds the owner selection synchronously, then runs `check` for that selection. The detail
shows only a stored lookup whose selection equals the current one, so nothing from an earlier selection
appears. The owner refuses a second check on a lease while an earlier call is outstanding, even across
rebinds, so the VM serializes checks and recorded-status calls in one chain per acquired lease (a newly
acquired lease starts a new chain): each awaits the previous call without cancelling it, and a call queued
for a selection that was replaced is skipped. "Check task status" calls `resolveRecorded` and opens the task
only for an admitted result whose ID is the selected ID, while the screen is on view, the selection, the
owner's synchronous runtime identity and a local epoch are unchanged; every other outcome leaves the detail
in place. A failed status read or admission shows "Task status unavailable" only while the stored lookup is
still recorded; a stored failed read shows "Launch status unavailable". The synchronous owner snapshot, not
the delivered publication, is projected after every call, because the owner's publication drain can deliver
an older value late. Back unbinds synchronously. A runtime change, disappearance or reappearance returns to
the inventory. `releaseReadLease` drops the lookups stored for that lease, so appearances do not accumulate
lookups against the owner's bound; Stop attempts are kept.

Stop is offered on Waiting, Preparing and Launch granted. The projection carries token-free evidence of the
selected ID's attempts for the current runtime; the VM prepares a confirmation through the same serialized chain,
the coordinator owns the confirmation sheet with a single exit for every non-confirm path, and Request Stop hands
the command to the owner, which keeps it across navigation. A resolved attempt is never offered or sent again for
its launch generation, and nothing is retried. Composer draft retention and the engine pin are unchanged.

## Store recovery

`Module` constructs one `StateRecoveryRepositoryImpl` from the qualified tool environment and injects it into task-list and workflow repositories. Their structured store refusals update a shared, equality-deduplicated readiness snapshot without changing managed-runtime acquisition state. MonitorCore owns only typed public-command models and transport; the repository owns single-flight operations, exact inspection/confirmation binding and generation checks. No consumer writes state files. Settings General consumes the same repository through its use-case adapter and VM, and the sidebar exposes a settings attention entry. Inspection and status are shown in Settings. The backup, reset and resume actions are hidden by `StoreRecoveryPresentation.recoveryActionsAvailable` (owner decision 2026-11-23, pending the Rust store design); the repository, use-case and engine recovery path stay in place, and exact inspection values still bind confirmation and cancellation there. Recovery completion rechecks listing and observation through `runtimeBecameReady()` without invalidating the durable completion receipt; later failures retain the last receipt separately from current recovery state. Finder reveal accepts only that engine-returned completed receipt.

## Application appearance

The window’s principal toolbar shows the current Harflow section with a 7-point connection indicator, following the approved M04 shell reference above. Its read-only view model subscribes to task-list, listing-error, and first-listing publishers while mounted and cancels those subscriptions on disappearance; it does not poll or acquire a lease. The indicator keeps the existing connected rule and exposes the harness-rich connection line or listing error as help text. The sidebar footer contains only the appearance and Settings icons; the appearance control keeps its accessible “Appearance” group name and the individual buttons' labels and selection values. `SettingsRepository` stores the choice as `light`, `dark`, or `system` under `harflow.appAppearance`; a missing or invalid value resolves to System without changing other settings. Writes update `UserDefaults` immediately and publish the new snapshot to the sidebar and app shell.

`HarflowApp` creates and retains one `AppAppearanceController` after module initialization and before constructing the coordinator or any scenes. It applies the saved value synchronously, then follows live repository updates. Light maps to `NSAppearance.aqua`, Dark to `NSAppearance.darkAqua`, and System clears `NSApp.appearance` so macOS remains in control. The app-level appearance covers its windows, sheets, Settings scene, menu bar content, and windows created later; feature views do not force a color scheme.

The New session glass material refreshes its identity when the effective color scheme changes, so switching back to Dark does not retain Light material. The menu bar shows no install success notice: `InstallBanner` is gone, and a completed install or update is visible only as the runtime becoming ready.

Harnesses follows runtime readiness (`RuntimeSetupState`) and draws no install banner. Its readiness is seeded from the current setup state, so the replayed snapshot does not load a second time. While the runtime is not ready it calls neither `harflow-setup` nor `harflow-ctl backends` and shows the setup note with Open setup, which routes to the main window; losing readiness clears the page and cancels in-flight work, and a not-ready to ready edge loads the registrations and qualification once. A failed status load shows the engine's sentence (`ToolError.displayMessage`) with the refusal code on a `DetailLine` and Retry, and clears the rows; a failed action is kept per row with its code and a Retry that repeats the action after the same confirmation. `DetailLine` (HfUI) is the one "label above monospaced value" primitive, shared with the main-window gates; `ToolError.detailCode` is the code it prints. The MCP approvals panel (`MCPApprovalsPanel`, built by the coordinator's closure) is an inline row after its harness row, created once when it opens (`InlineAllowlistPanel`) so list updates never replace its view model. `MCPAllowlistVM` keeps the answer (`hasAnswer`, entries, path, detail) apart from the failure (message, `detailCode`, missing-feature sentence): a failed read clears the answer and disables the field, a refused change keeps both the answer and the typed entry, and an `mcp-allowlist` unsupported-command answer shows `MissingFeature.sentence(canDo: "edit global MCP approvals")`.

## Harness qualification

`MonitorCore` consumes capability-gated cached qualification plans and explicit feature checks through public ctl commands. Missing `backend-qualification.v1` is unsupported. `QualificationRepository` binds every operation to the selected executable, environment and compatibility context. Per-consumer actor sessions publish equality-checked snapshots, identify the backend/version currently being checked, and reconcile fresh cached evidence after explicit checks. Cancellation and changed request/runtime generations prevent stale adoption; feature and executable identities must match before readiness. Failed command results remain evidence, not launch authorization.

The shared `HarnessQualificationCard` follows approved HarflowDesign `5d48a18`, `features/qualification.html`, across its nine states (approval recorded in `b07b973`). New session, workflow launch and Settings consume independent lifecycle sessions. Opening forms reads cached plans without provider probes; explicit actions check the required feature groups. Workflow qualification precedes ordinary permission preview. Launch rediscovery and runtime-bound repository commands prevent stale evidence from authorizing another executable or selection, while preserving permission payloads and workflow preview hashes. Cancelling stops result adoption; it does not claim to undo engine checks.

Settings routes each action to its backend and keeps qualification separate from MCP registration. It shows qualification cards for Claude Code, Codex and Vibe only, native three first and each in catalog order; every other harness is neither discovered nor checked and shows one line, "No native qualification for this harness" (or "<Name> was not found on PATH. Install it, then refresh." when the catalog says it is not installed). Each Settings card draws a state glyph before it (done, failed, cancelled, attention; none for Not checked, Qualifying and Harness unavailable), from the pure `QualificationGlyph`. The shared card's wording says "runtime", not "engine" (title "Unsupported runtime"), and its cancelling note shows only while a check is running. Known unavailable task harnesses cannot launch even when no feature checks are required. Workflow requirements and candidates remain engine-owned.

The app selects engine `0.0.14`, which supplies `backend-qualification.v1`; isolated installer qualification of 0.0.14 passed ([M03 runtime 0.0.14](migration-receipts/M03-runtime-0014.md)). New session and workflow launches require matching successful qualification evidence. Engines without this capability display unsupported qualification and cannot start new launches.

## Harness picker ranking

`AgentUsageRepository` shares lifetime usage across New Session, workflow orchestrator and workflow node menus. One private actor atomically persists counts and processed acknowledgement IDs in one `UserDefaults` value. Acknowledged standalone submissions use task IDs; workflow starts and builder submissions use workflow run IDs. Failed commands, configured nodes, follow-ups, retries and engine-selected fallbacks do not add counts. Exact backend and full model values identify usage; nil and empty model values share the harness-default identity.

Available catalog copies sort by descending count, with binary identity ties and stable identity deduplication. Default stays first in ordinary model menus. Node menus first offer the definition's orchestrator harness when available and its exact model when the current harness supports it, including a supported model shared across harnesses. Menu ordering never rewrites selected candidates, drafts or fallback execution arrays. Counts retain identities that are temporarily unavailable. Model sorting runs outside the main actor; small harness and preferred-option menu permutations use precomputed counts without scanning history.

## Workflow run presentation

Continuation instructions and extra attempts bind to the selected run and its checkpoint or question decision ID when the draft first becomes nonempty. Polling, stale refreshes, further edits and run navigation preserve that context. A changed or unavailable identity refuses submission locally and preserves the draft. Clearing instructions and resetting extra attempts releases the context so the next edit can bind to the currently displayed request. An empty draft with no grants uses the current context when the control is clicked.

Sidebar workflow recency is the later of `created_at` and the engine's `resumed_at` (finite Unix seconds, stamped only when the caller continues the run; absent otherwise). It drives sorting and Today/Earlier bucketing. Internal `updated_at` writes never change recency. Active runs remain in Running and return to the recency-based bucket when settled. The age label still shows the original run's age. Run pages stay ordered by `created_at`, so an old run beyond the loaded page that is no longer active (for example resumed and finished between polls, or after a relaunch) is not seen until paging reaches it. A resumed run that is still active is seen at once, because the poll also reads the first page of active runs.

Graph keeps a full-height canvas and a resizable inspector (288 pt by default, 420 pt for selected-node activity, within 220–500 pt and with a 400 pt canvas floor). Node selection shows the running or latest attempt and permits selecting earlier attempts. Native executions use their activity reader; on-demand nodes show their call history or Not called. Structural selection retains the run summary. The standalone activity direction is documented in `HarflowDesign` commit `cd7f497` (`scripts/workflow-run.js`, `styles/workflow-run.css`, orchestrator-decisions, orchestrator-idle and consultant-activity states). Orchestrator selection projects its decision activations separately from the worker Parallel inventory. It defaults to a confirmed running decision, otherwise the latest decision, and retains an explicitly selected earlier decision across polling. Standalone running outlines require a task attempt with reported running status; reservations, activation status and the Deciding subtitle do not establish liveness. The detached sidebar projection prepares standalone status before rendering. On-demand calls associate activity by exact execution ID, retain call history and details, and show unavailable activity when that association is missing. Deselecting restores the default inspector's disclosure and scroll state.

The bottom summary reserves one collapsed line; its bounded scrolling expansion overlays upward without moving the canvas. Parallel retains all current workflow task columns. Selected activity follows the owner-requested width refinement in `HarflowDesign` commit `1fa3da2` (`scripts/workflow-run.js`, `styles/workflow-run.css`, `selected-node` and `selected-conversations`). It fits the inspector width and uses a native conversation selector when several conversations exist. Its cached activity VM retains the selected conversation and visited reading state, leases only that conversation while visible, and releases leases while hidden. Membership changes preserve a valid selection; removal falls back to the first remaining conversation. The inspector has no horizontal activity scroller. Immutable, equality-checked sidebar derivation runs outside the main actor and discards superseded results.

The run view's right-hand slot is chosen by one pure function, `WorkflowRunSidebarSlot.resolve` (view mode, recovery eligibility, node selection): the selected-node pane, the recovery pane, the default sidebar, or, in Parallel only, the floating recovery overlay. The same value decides the pane sizing (the recovery pane's ideal width is 360 points; the split position treats it like the activity pane and never captures its scroll view as the default sidebar's), the run summary's duplicate-question suppression and whether Escape belongs to the overlay. The recovery pane is the default sidebar re-headed (one instance, so the approvals poller and scroll view keep their identity): a fixed head, then a bounded scrolling body of the recovery form, the goal block and the remaining sections. Overlay presentation bookkeeping reconciles only while Parallel is shown. The badge's editor focus request is an incrementing token the visible editor consumes, so repeated activations focus again. While a node is selected, the default sidebar stays mounted (opacity 0) so its scroll position survives; it is removed from the accessibility tree on both the SwiftUI and the native side. A native probe (`WorkflowRunSidebarScrollProbe`) in the default sidebar's scroll document identifies its scroll view for position capture and the recovery scroll-to-top. While a node is selected, the probe also hides that scroll view from accessibility, then restores its original values.

## Workflow activity admission

Selected native execution activity uses an explicit `settledOnly` or `allowUnsettled` read intent. `settledOnly` requires a complete activation from lossless public snapshot or execution-detail reassembly, a known terminal activation status, and a complete attempt inventory in which every attempt has a known terminal status. Missing, malformed, truncated or unknown attempt evidence cannot establish settlement. The native proof records the exact `QualificationRuntimeToken` captured for that public load; a changed executable, environment or state-root context clears cached proof and polling data. The activity request must match that same runtime before using the proof. A terminal status or a successful inspection alone is not settlement proof: an older engine can return native subagent activity without a `settled` field while execution remains unsettled.

Without that proof, the consumer requests `allowUnsettled`, requiring a fresh `workflow-live-activity.v1` capability before any activity command launches. A missing capability leaves activity truthfully unavailable. A proven settled execution retains the older engine read path without requiring that capability or new settlement reply metadata; an explicit `settled: false` reply is refused for `settledOnly`. Both `--view=activity` and `--view activity` require the supported event contract and share the bounded document budget. Available, not-started and unavailable activity and declared settlement remain distinct read facts. Run, execution, activation, request and runtime checks discard stale replies; failed refreshes retain loaded content, one read remains in flight, and unchanged activity does not republish rendering state.

These consumer admission checks use the already selected `0.0.14` runtime (installer-qualified in isolation; see M03 runtime 0.0.14). They neither perform provider qualification nor establish additional runtime qualification or aggregate migration acceptance. Public polling remains the source of workflow snapshots.

## Approval presentation

Approval presentation follows HarflowDesign `7cf777b`, `scripts/task-approvals.js` and `styles/task-approvals.css`: task states `#approvals/*` and workflow sidebar states `#workflow-run/run-approval-*`. The user-approved correction in `7ddc0cc` uses a single warning outline without a separate left stripe. Readable action values use inset padding, matching the command-block correction in `32e2c4c`. Task cards use stable identities at the Activity feed tail, including source attribution. Summary and Prompt hints navigate to Activity with an explicit reveal and keyboard-focus intent. Workflow cards remain in the default run sidebar.

The task view model owns approval polling and current-task selection. Generation checks discard stale target reads; disappearance cancels polling. Pending cards automatically acquire complete details and use warning treatment, including blocked pending requests. A decision collapses the request into a neutral row, regardless of whether Harflow, the caller or the engine decided it. Structured action rendering retains exact authorization values and unknown keys; incomplete coverage disables approval. The existing backend reason is untrusted text labelled "Agent's stated reason".

In the Graph selected-node pane a visually pending request (not yet settled; includes reserved, sending and unknown-state requests) outranks the activity feed and the goal block: the card takes its natural height, the feed yields down to its step-count line, then the goal block yields, and an oversized card scrolls above pinned "Approve once" and "Reject" bars (several requests get one labelled bar each; the bar stack scrolls if the bars outgrow the room but leaves the cards 80 points). Only the cards awaiting a decision count towards the demand; settled rows scroll below. The panel reports its measured demand to the column and the pane through a preference key, independent of its allocation. With nothing visually pending the 45% cap and the feed's 80 point floor apply as before. See the MainWindowFeature `AGENTS.md`.

`CallerApprovalRepository` uses only public ctl commands. Caller-owned responses require `caller-approvals.monitor-respond.v1` on the fresh invocation handshake; Monitor-owned responses remain ungated on older compatible engines. Unknown owners, states and refusal reasons are not actionable. `awaiting_decision_count` discovers undecided requests; legacy `pending_count` retains its engine meaning. Acquisition remains bounded and does not assume pending rows sort first. Submission uncertainty triggers read-only refresh without automatic resubmission. "Answered from Harflow" identifies the claimed response channel, not authenticated human identity; decision, delivery and execution remain separate facts.

## Group activity presentation

A group-scoped presenter observes membership independently of task completion and derives conversation classification outside the main actor. A single conversation keeps its detail model through resumes and pruning. Adding another independent conversation promotes the mounted group to Parallel until that group is closed or another destination is selected; shrinking membership retains that renderer.

Promotion captures the last applied activity input and presentation before detail teardown. Parallel receives the original rows, Markdown snapshots, shared reading/disclosure/follow state, loaded-member frontier, event boundaries and conversation-history inventory. Visible columns reacquire their own leases and refresh retained activity; the hidden detail owns no polling or leases.

Standalone groups and the workflow Parallel view retain coordinator-owned horizontal pixel positions across native remounts and navigation. New and resumed conversations and membership reordering preserve that numeric offset. Removal and resizing clamp only to the available document range. Restoration waits for measured layout, and user input or explicit workflow task navigation takes priority. The Graph inspector uses explicit conversation selection instead. Vertical live-follow and panel arrival animation remain independent.

## Streaming Markdown

Task, Parallel, and native workflow activity prepare immutable Markdown blocks outside the main actor. Each conversation row retains its own parser snapshot, keyed by its task and event sequence. Appended text reparses the unresolved suffix; completed blocks retain source-offset identities and prepared inline attributes. Superseded presentation builds cannot publish their parser state. Removed rows and full teardown discard it; hidden visited Parallel columns retain it with their activity snapshot. List nesting is carried across the sealed boundary with the retained blocks, so appended text never changes an emitted item's depth.

The native feed measures the prepared blocks it displays. Completing an unchanged reply retains those blocks and removes the caret from reserved space without changing row height. Static reading surfaces prepare their Markdown asynchronously. Tables use equal-width columns so appended rows do not resize earlier columns.

Task and Parallel activity retain a 16-point bottom spacer inside the native document, so scroll limits and reading anchors include the composer clearance. Native workflow subagent activity retains follow intent across content and viewport changes. Its non-observable scroll bookkeeping separates layout clamping from upward navigation, defers near-bottom resumption through user gestures, and resets when the selected execution changes.

Ordinary and queued user bubbles share a deterministic trailing layout. The complete tinted bubble sizes to its content within 75% of the available row width and a 420-point cap. Height measurement and placement use the same final width without feeding geometry back into view state.

## Lost-capture activity

`RecoveryEventStreamRepository` wraps captured event streams without changing their tailer, folding or renderer. Activity leases poll the engine's bounded `recovery-activity` command only when supervision reports `lost_with_owner`; summary leases do no recovery I/O. Selected-runtime compatibility, cancellation and generation checks gate each operation and application. Unsupported commands retain captured history.

Recovery pages have independent source IDs and cursors. The adapter maps source identities into a reserved upper integer namespace per lease session, never reuses allocated integers, and retains mappings only for its bounded display snapshot (at most 200 activity records plus provenance and current notices). Returning records retain their identities while displayed; records evicted from the snapshot receive fresh integers if they return later. Source page order remains independent from integer allocation. It forwards ordinary history paging exclusively to the captured repository. Recovery rows carry visible provenance and remain excluded from captured summaries, current activity, usage and task outcomes. A missing transcript produces a recovery notice without making captured history unavailable.

Each recovery session serializes refresh, result application and cancellation on a utility queue. Snapshot publisher callbacks enqueue work without waiting for that queue. Last-lease release invalidates the session synchronously using a short lifetime lock, then queues cleanup; it does not wait for snapshot reads or subscriber cancellation. The sessions dictionary lock covers only membership and reference counts. Generation and runtime checks reject obsolete command work and results.

Inspector notices use the latest engine snapshot for independent capture/input evidence, approximate raw-log cutoff and background idle-bound diagnostics. Engine-reported agent success remains distinct from unfinished background work.

## Resource slots

Resource slots follows approved HarflowDesign `416db920cba0205995c32890becc4d362c566a07`, `features/resource-slots.html` and `docs/resource-slots-proposal.md`, across populated, loading, empty, unsupported, unavailable, cleanup, service and retained-refresh states. It uses the production sidebar and native disclosures. The Overview entry follows Statistics and has no badge or resource search.

MonitorCore reads the public resource inventory and phase status through the selected managed runtime with fresh capability/version checks. Nested command tokens remain distinct argv entries. Inventory determines holders, borrowed accounting and FIFO order; phase details join only by qualified reservation identity and never create occupancy from history. The two reads are independent. Unknown or mismatched evidence remains unavailable, cleanup retains capacity, and supervisor evidence is separate from freshness. The additive `phase_slots_not_enabled` refusal identifies a disabled layout; an older generic refusal remains an unavailable diagnostic.

A visibility-leased repository serializes refreshes, cancels work when its final observer leaves, rejects obsolete runtime generations and publishes only changed complete snapshots. Same-runtime failures retain successful data, including empty results. Runtime-bound metadata batches qualify owner titles and navigation; unresolved owners keep IDs without actions. Presentation is prepared off the main actor. The coordinator retains disclosure, scroll and focus state while an owner is open; bounded frame-driven restoration yields to user scrolling. Task context consumes the current conversation member's public phase projection through existing task observation, without another resource poll. Missing or empty projections hide the context; explicit unavailable evidence remains visible.

Loading uses the once-only opacity handoff and feature-scoped shimmer with static Reduce Motion placeholders. Enabling, release, configuration, repair and cleanup resolution remain outside this screen. Capacity coordinates participating work in the selected state root; it does not add permissions or alter the app's paired runtime.

## Loading handoff motion

Loading handoffs follow the owner-approved [HarflowDesign rule at `d975810`](https://github.com/Harflow-Dev/HarflowDesign/blob/d975810/docs/loading-handoff.md), states `foundations/skeleton-crossfade/light` and `dark`. Shared HfUI presentation uses `HfMotion.arrival` (180 ms ease-out) for simultaneous skeleton-out/content-in opacity, with an immediate swap when `hfReduceMotionOverride ?? accessibilityReduceMotion` is true. The selection identity owns the reveal; streaming, pagination and retained viewport reentry do not replay it.

Deferred content preserves its first presented placeholder frame before constructing expensive content. Prepared content keeps its identity through the reveal, and decorative skeletons never accept interaction or accessibility focus. Inline content retains natural sizing, including omission of an available-empty Files edited section. The outgoing task skeleton stops publishing native toolbar items once prepared content owns that chrome, avoiding duplicate AppKit identifiers. The native sidebar keeps its existing reconciler: replacing its diagnostic skeleton with unrelated rows does not retain removed cells or add a competing overlay.

Parallel lane sizing follows the approved v2 lane frames ([HarflowDesign `2934681`](https://github.com/Harflow-Dev/HarflowDesign/blob/2934681/v2/styles/bundle.css), `flex: 1 0 360px`), which supersede the earlier 630-point amendment at `ac15a82`: standalone group and workflow Parallel lanes share a 360-point floor, divide wider available space evenly, and scroll horizontally when the floor does not fit. A lane is a `--bg` surface with a 1-point `--border` separator after it and no status strip. Activity leases still follow lane intersection with the viewport, so a narrower lane means more lanes (and member leases) at the same window width; a minimum-size window leases the two whole lanes and the peek lane. When keyboard focus (Tab or Shift-Tab, not a pointer click) enters a lane, the row scrolls to show the whole lane plus its separator and 1 point of the neighbouring lane in the scroll direction (`ParallelScrollObservationView`), so that neighbour becomes resident and keyboard focus can continue. The Graph activity sidebar keeps its separate width and its own column chrome (`ParallelColumnChrome.inspector`: the page background like a lane, no status strip, the system divider).

## Start screen

The ready runtime's unselected detail pane follows HarflowDesign `62b9675`,
`scripts/start-screen.js` and `styles/start-screen.css`, states `tasks/start` and
`tasks/start-no-workflows`. Runtime setup retains its existing welcome view, and a runtime that does not match the app replaces the pane with a contract or capability gate, and a task store that refuses work replaces it with the store gate (`MainWindowGate`, see `docs/managed-runtime.md`). A listing failure that no gate owns, after the first listing, keeps the working window: the sidebar leads its lists with the "Couldn't refresh your work" note and Retry (`SidebarRefreshNote`), and the title bar dot carries the message.
The coordinator retains one `StartScreenVM` across selection changes so its
monotonic refresh throttle survives rebuilt views. The VM owns visibility,
subscriptions and one bounded history scan; an
actor folds immutable public pages and computes equatable presentation off the
main actor. Disappearance cancels structured work and invalidates its generation.
Semantic task and history-readiness changes hide invalidated metrics immediately.
Readiness deduplication excludes pagination cursor and loading churn. Definitions
publish alphabetically as soon as their independent read completes, even when
history remains pending or its metric generation was invalidated. A separate
mount token rejects all definition callbacks after disappearance. Identical ready
definition polls retain complete metrics without an intermediate loading state;
identity, revision and content changes remain observable. Definition failures
clear cached choices so retry cannot resurrect stale rows. A minimum 30-second
monotonic interval between scan starts coalesces changes and catches external definition
and workflow updates. Production snapshot replays are suppressed after semantic
fingerprint deduplication on a utility queue; only later content changes
invalidate the scan. A separate clock pulse recomputes local greeting and date
windows without reading history; late generations cannot restore invalid metrics. Complete presentation is derived
off the main actor before loading and presentation are applied together without
suspension.

Task and workflow primary pages are independent of sidebar pagination. Each
source permits at most 100 pages, 10,000 received primary records and a cooperative
30-second deadline, checked before and after each await. Commands retain their
own bounded timeout. Readiness, authority, count completeness, advancing cursors
and consistent duplicate identities are required; incomplete history never yields totals.
Pages are eventually consistent, not a frozen history transaction.

Only exact `running` standalone tasks and non-settling root saved-workflow runs
contribute to running totals. Workflow-owned tasks, builder runs and nested runs
are excluded. Task ownership requires explicit `workflow_run_id: null` for a
proven standalone task; absent or malformed ownership stays unknown. Terminal
tasks require an ISO completion timestamp. Terminal workflows require numeric
`finished_at` and must not be settling. A legacy terminal workflow can age out of
the seven-day summary only when finite `created_at <= updated_at <= now`
evidence places `updated_at` strictly before that cutoff; it is never used as a completion date. Missing terminal task timestamps
have no equivalent safe upper bound and keep the summary unavailable.

Ranking counts retained root saved-workflow starts by pinned `workflow_id`,
independent of outcome, against current saved-definition identities. Unknown
classification or identity makes all rankings alphabetical without counts.
Modern identities distinguish deletion and recreation; historical engine identity
fallbacks may retain same-name ambiguity. The app's engine pairing is unchanged;
older paired engines intentionally omit metrics they cannot establish.

The coordinator owns a transient workflow runner name, cleared on dismissal or
another modal. A row opens the existing runner, waits for a fresh saved-definition
list, loads that persisted definition, and enters permission preview. A missing
initial definition leaves the chooser available. No start-screen action executes
a workflow automatically or reads an editor draft.

## Needs you

Needs you follows HarflowDesign `3925e65`, `features/needs-you.html` and `docs/needs-you-proposal.md`. `NeedsYouRepository` (HfRepository) is the single source for the sidebar badge, the screen and the menu-bar section. It is started once at launch, after task listing, and waits for the managed runtime through the shared tool environment. Passes run only while the managed runtime is qualified. Each pass is single-flight and bounded to 48 process launches (every `harflow-ctl` command is preceded by a `version-info` handshake, so about 24 commands): it pages active workflow headers (up to 6 pages) and active tasks (up to 4) within a 20-launch inventory share, then splits the rest between workflow roots (at most 12 `workflow-status --monitor-view` reads, least recently visited first) and tasks (one `status-batch` per 100, then approval list and detail reads only for tasks whose `approval_summary` awaits a decision). The two queues alternate which goes first, so neither starves the other. Approval cursors and fetched details persist across passes, and a task counts as visited only when its acquisition completed. Work that does not fit rotates into later passes and is reported as deferred, which makes the count a lower bound without raising an error notice. The snapshot phase becomes ready after one full inventory cycle in which every known source was attempted, even if some stay unreadable. Requests whose source is unreadable are carried as withdrawn: hidden from the list but never resolved, and shown with a retry note when open. Cadence is 3 s while the window or popover is visible and 15 s otherwise, with an immediate pass on becoming visible, after an answer and on Retry.

A source is read as ready, unreadable or unqualified (bootstrap, blocked catalog or missing `interaction_state`). Only ready reads produce items. An unreadable source withdraws its items without resolving them, so a failed read never resolves a request or drops it from the snapshot. A request is listed only when the engine reports `monitor_available` with a recognized owner. Explicit `interaction_state.responders` containing `monitor` permits shared answering even while the caller is alive; absent responders retain the legacy Monitor-owned or caller-proven-dead rule. Unknown owners never grant authority. For a root, the selected checkpoint also needs `monitor_controls.resume.allowed`; sibling checkpoints rely on the engine's recheck at submit. Usage-limit buttons come only from the source run's own `usage_limit_recovery`; otherwise the request is ordinary free text. Approvals use the same shared eligibility predicate as the task view (`CallerApprovalRequest.isEligibleForMonitorResponse`). Answers go through `workflow-resume <root> --monitor` (with `--decision-id` for questions) and `approval-respond`; approvals are re-read and compared with the displayed request before sending. The screen sends exactly the item it rendered and shows the refreshed item with a review note when the live item moved on. Notifications do not come from this repository: `InteractionEventNotifier` posts them from the engine's durable interaction feed (see [interaction surfaces](interaction-surfaces.md)). `NeedsYouRepository.eventsPublisher()` has no production subscriber and is kept for its contract tests.

Needs you adds `MonitorDestination.needsYou(itemID:)`; every Needs you selection highlights the one sidebar row. See the [HfRepository README](../macos/HfCore/HfRepository/README.md) for the `needs_you_item` user-info key.

## Statistics

Statistics follows the approved original HarflowDesign `1b1d5d8` / `1c32c2e`, `scripts/statistics.js` and `styles/statistics.css`, overview/system and existing node breakdown compositions. The owner-requested responsive-width refinement (`HarflowDesign` commit `8b4605d`, `styles/statistics.css`, overview and node states) removes the horizontal content minimum: the plot fits the detail viewport, controls adapt to narrower widths, and long rankings remain vertically scrollable. The sidebar's native reconciler owns a stable Overview → Statistics destination; the main-window coordinator retains its VM and selections across navigation.

MonitorCore gates every `statistics-page` call on a fresh `statistics-page.v1` capability handshake. `StatisticsRepository` uses constructor-injected tooling and state recovery, never private persistence or activity replay. The managed engine pin stays unchanged. Unknown wire states and incomplete history do not authorize aggregates.

The Tasks run and Success rate cards come from `StatisticsProjection+Tasks.swift`, run in the same background derivation as the chart. Standalone execution facts (no workflow root) are linked into chains through `continuation_of_task_id`, else `parent_task_id`, never through `chain_root_task_id`, which resumes do not set. A fact is an invalid record when its `task_id` is missing or empty, its status is not one of the four terminal statuses, its `started_at` or `finished_at` is missing, or its `execution_kind` disagrees with the engine's rule (continuation, else resume, else initial); so is every record of a `task_id` repeated among otherwise valid records, and every record of a chain with a link cycle or more than 1,000 hops. Each task is resolved once (an iterative, memoized walk), so resolution is linear in the number of facts. Executions whose first run is absent from, or unreadable in, the available history are counted separately as unidentified first runs. A chain counts when its root's start falls in the selected local calendar days of the snapshot's anchor and calendar, its outcome is its latest finished execution, and the repository, harness and model filters apply to the root (an excluded execution's coverage line uses its own repository, harness and model). The cards and their coverage lines are hidden on the node page and in the loading, empty, error and unsupported states.

A dedicated actor walks at most 200 pages / 20,000 facts, rejects duplicate facts and repeated cursors, and retries an expired snapshot twice. Preparing responses are bounded and cancel when the screen disappears. Generation checks reject stale mounts, ranges and filter projections. Grouping, sorting, calendar bucketing and immutable presentation derivation run outside the main actor; the VM applies only changed presentation values. Visible screens refresh every 30 seconds; disappearance stops polling and reappearance starts a fresh read.

Workflow cohorts use the engine's finished-root start day; all descendants retain that root cohort. Standalone initial/retry/resume executions retain their own cohort. Calendar day arithmetic supplies UTC query bounds and handles daylight-saving changes. Repository filters use collision-safe exact identities, including Unknown. Workflow cohorts filter by the recorded root repository and retain descendant context even when executions use another repository. Standalone executions filter by their own repository. Saved workflow rankings group stable workflow identity across repositories and revisions; each run preview retains its actual repository and revision. Missing requested models display Unknown without substitution. Unfiltered time combines workflow wall time and standalone execution time; harness/model filters use only matching execution time. Independent duration and usage contribution gates prevent native owner copies from double counting while preserving elapsed duration when tokens are unavailable. Qualified independent token contributions form a known subtotal; unavailable usage is excluded and selected-record coverage remains explicit. Execution-scoped category evidence is grouped by harness with coverage for each category, excluding unknown cumulative scopes. Native logical records remain visible in counts and drilldown with owner attribution. Missing accounting, history completeness and retained-history coverage are separate disclosures. No screen computes metrics or performs I/O.

## Retained workflow errors

Design reference: `HarflowDesign` commit `e8d7559`, `scripts/workflow-errors.js` and `styles/workflow-errors.css`, zero, one, three and open-details states.

The root presentation modifier remains the single owner of `IncidentPresentation` and injects that same observable instance through the optional `incidentPresentation` environment value. Outside a presentation context the value is nil. The sidebar does not create another store or install another context.

The shared sidebar footer presents retained source failures above appearance and Settings in both runtime-ready and setup layouts. Its entry is hidden for zero failures. The bounded details popover reads live failure messages and retry actions, retains details after the top notification is dismissed, and closes when the last source recovers. Retry dispatch resolves the current failure by identity so a replaced operation-bound action is not captured indefinitely. The top snackbar, alerts, dialogs and source-scoped recovery behavior are unchanged. No retained-errors control floats over the detail pane or Summary bar.

## Task supervision and continuity

The approved reference is HarflowDesign commit `fcc51ab`, `features/task-continuity.html` and `docs/task-continuity.md`, states normal, surviving, details, uncertain, capture, input, both, completed, absent, unsupported and invalid-time in both appearances. A neutral secondary row below the header is shared by Activity, Summary and Prompt; it does not contribute to warning counts. Only explicit qualified adoption with a running task, live owner, live capture and known compatible input permits the running claim. A draining exited process with a live owner does not imply dispatcher loss. Actual owner uncertainty, capture loss and input loss remain warnings.

Status reads request `--observer-parent` so a long-lived app process, identified by PID and start identity, observes surviving execution rather than inventing a generation for each ctl poll. Usage-error responses fall back to the older status command. Missing and malformed optional adoption fields produce no row. The managed runtime pins engine 0.0.7, which supplies qualified parent-observer continuity evidence. No runtime version is inferred from status reads.

The coordinator owns session memory shared by task-detail VMs, retaining recent task-scoped restart observations (up to 256 tasks, 32 observations per task), deduplicating previous identity, observer kind and observing identity independently of nullable timestamps. Terminal or unhealthy evidence hides the running claim while preserving diagnostic history. Details opens Technical info → Supervision, scrolls to it and requests keyboard and accessibility focus only on explicit user activation. No live announcements accompany polling. Details includes owner/process/capture/input evidence and raw-log cutoff diagnostics; healthy cutoff metadata is not a warning. Parent observations use “Current observing process” and “Observing process started at”, true MCP observations use server labels. Valid timestamps use local time; absent or malformed dates have no invented fallback.


## Shared workflow answers

The presentation follows owner-approved HarflowDesign commit `690ec495b148293172ac93272b81e3d68c2f8e7d`
(2026-11-02), `docs/shared-answering.md`, Shared answer, Caller answered first and Harflow
answered first states. MonitorCore decodes additive responders and strict durable interaction receipts.
Unknown responder attribution or malformed receipts produce no invented winner. The engine
continues to own eligibility and exact checkpoint compare-and-set validation; response channels
do not transfer ownership. Polling equality includes interaction state and history, so unchanged
activity digests cannot hide a changed response channel or accepted answer.

Needs you classifies structured losing-response receipts before generic stale errors. Its settled
card retains the winning answer and unsent draft while disabling stale resubmission. Workflow
recovery binds drafts to their original decision/checkpoint; a persisted winner closes that
checkpoint and remains available alongside engine-backed history. Goal revision and task
approval refusals retain the same provenance. Older engines retain their previous eligibility,
checkpoint capability requirements and missing-attribution behavior.

Existing Needs you workflow questions and recoveries also carry a local runtime token and
observation epoch, distinct from approval decision authority. Submission rejects an absent or
superseded observation, including A→B→A, and the bound workflow command chains the epoch fence
through the compatibility handshake before launching the mutation. Late results settle only the
captured acquisition scope. Retained UI identity includes the runtime epoch and attention
checkpoint, so reused row IDs cannot transfer a settled card or an old completion's draft-clearing
effect to a replacement request. This observation is not authenticated caller identity and does
not establish a general workflow unknown-outcome recovery interface. See the bounded follow-up
and validation limits in [the M07 receipt](migration-receipts/M07.md).

## Public task-list observation

TaskList's observation source emits invalidations only; public task-history/status operations remain the source of displayed facts. Module currently injects polling (one-second urgent/visible checks, thirty-second hidden-idle refreshes), with idle-only admission that drops periodic demand during a busy refresh. Action refresh barriers are independent. Runtime generations fence stale callbacks and initial passes, and subscriptions cancel without retaining the repository. The source can later be replaced by a qualified public ctl watcher without rebuilding the task-list data pipeline. Captured activity uses the separate public observation pipeline below. Neither polling nor event fixture adoption qualifies or selects another managed runtime.

## Public captured activity and stored requests

Presentation reference: owner-approved HarflowDesign `227da87ade53fd30af7a3e28776258c1bd72c72c`,
`v2/docs/d2b-observation-proposal.md`, `v2/scripts/screens-d2b-proposal.js`,
`v2/scripts/d2b-proposal.js` and `v2/styles/d2b-proposal.css`, the eight
`d2b-proposal` states in Light/Dark. This bounded task-detail arrangement uses a
transcript with Original request disclosure and inline history health, plus the
Events pane. Earlier task-tab/Inspector descriptions are historical presentation
context, not the target for this arrangement. Existing independently sourced
snapshot facts, reported results, artifacts and execution actions remain accessible.

`EventStreamRepositoryImpl` replaces both private activity and cumulative-summary
readers with a shared public page session. Its atomic frame includes normalized
records, strict known-payload projection, qualified optional summary and orthogonal
history facts. Session/source/window plus occurrence admission identifies rows;
actual public sequences remain record data and never establish global order or
reading-position comparison. Detail and Parallel restore retained logical membership
and preserve their explicit follow/reading state. Recovery is a separate labelled
transcript, excluded from captured records and aggregate authority.

Activity admits whole bounded pages without eviction. Capacity blocks materialization
and retains its delivery cursor; explicit window rebase preserves independent sound
summary. Invalid cursors retain cached rows until explicit source adoption. Known
loss survives retries and consumer-window replacement. Runtime state transitions
synchronously fence cached facts and queued results, then reconnect retained role
interest under fresh sessions. The public reader performs fresh capability probes;
there is no persistence or MCP fallback.

Task detail and Parallel automatically request the existing `.rebaseWindow` action
when the selected current member is freshly confirmed running and capacity blocks
its current source. A small task/session/source latch permits one attempt until a
newer replacement window is healthy, caught up and forward drained. Deferred
admission rechecks selection, mount, lease, timeline epoch and source scope. Loading
is presentation state; it does not rewrite the repository frame. A failed or refused
attempt leaves manual recovery available. Terminal members, source adoption and
ordinary read retries remain explicit. Parallel accepts only the recovered current
member, preserving other members' manual adoption and reading-history gates.
Pending source changes are classified over the whole conversation membership,
including members whose history is not displayed; scope comparison and capacity
notices use displayed members only, so a hidden member raises the notice only for a
pending source change. A manual replacement completes only once no hidden member
still has a pending source change.

The one-shot `task-prompt` reader retains availability, integrity, completeness,
truncation and byte facts independently. Assignment text never comes from event
prompts or recovered messages. Full-copy presentation requires complete untruncated
verified or integrity-not-applicable text; previews/unverified prefixes have qualified
copy labels, and integrity failure withholds text. Read more replaces the displayed
prefix at a131072-byte ceiling rather than appending arbitrary chunks.

Canonical event/prompt input remains the immutable0.0.8 fixture bundle. The managed
runtime remains pinned to0.0.7, with explicit unsupported reads where capabilities
are absent. Runtime selection, acquisition, watcher adoption and performance
acceptance remain separate decisions.

Stored-request text uses a local read-only selectable native text view inside a
wrapping scroll region capped at 180 points, retaining the shared reading font and
literal text. Only an explicit Read more result creates a focus intent. The actual
text view consumes it after confirmed first-responder ownership in its active key
window; redraws and remounts cannot replay consumed or cancelled intents. Collapse,
removal and unavailable/integrity-failed states cancel pending target focus. Ordinary
publications preserve selection and do not manufacture focus requests.

The standalone task toolbar places the existing terminal handoff in More actions, alongside task and repository actions. Its equality boundary includes the rendered repository path and matched parent title; action closures keep using the current view model. Group and embedded mounts retain their existing controls. A Parallel lane has no inline terminal handoff: its head holds a Lane actions menu with Open task only, and the Graph inspector's column keeps Take over. The standalone task omits the legacy header. Outcomes retain their existing durable text in a compact row. Subtasks show the approved short provenance line beneath Original request; Events → Task retains the full first-member routing sentence and the takeover note, including the prior missing-note fallback. The legacy header remains on Group and embedded mounts.

View prompt in a Parallel group reads each resident lane's stored first request through `ParallelUseCase.readRequest` (the same engine read the task screen uses): one read per lease generation for a request not yet read, no read while View prompt is off or for a lane that is not resident or leased, and the stored state is dropped with its lease. A settled lane's feed ends with one end row built from the lane status; lanes draw no result card.

A Parallel group uses the same transport: `TaskTopBarHolder` is keyed by a `TopBarSubject` (`task` or `group`), a standalone group's `ParallelVM` publishes quantised `GroupTopBarContent` (title, the status-count badge, one enforcement sentence) through `ParallelRouting` only from `buildParallelView`, publishes loading content before it activates, and writes only on change. A group's principal draws inside its own width budget (the detail column's width, measured by the shell, minus both toolbar buttons and the bar's margins): the badge stays whole, the title truncates at the tail past a 160 point floor, and the meta is whole or dropped.

Standalone task state treatments are display-only projections of a status-matching snapshot.
Taken-over suppresses them. Running with a dead owner shows the owner-loss warning; an
undecidable owner shows uncertainty without claiming capture stopped. Completed without an
observed exit shows the reconstructed-outcome notice; failed without an exit and with an
incomplete log shows the inferred-outcome banner. Plain listing rows and mismatched snapshots
support none of these claims. The optional treatment travels by value into the native feed:
notices precede activity and banners follow activity and the live tail. It participates in model
equality and native anchoring; callbacks retain the latest mounted actions. Other mounts pass
no treatment. Refresh reads the member captured at invocation; Stop keeps its existing
confirmation and stale-target guard. No new task status or Continue operation is introduced.

Stopping is app-session state in `TaskActionRepository`, not VM or disk state. A successful
cancel response must echo the full target ID with a known status and no explicit root refusal;
this records a request, not signal delivery or settlement. The repository samples an independent
global read/eviction clock atomically with request insertion. Only a later-started admitted status
read reporting Running with an alive owner qualifies it. Failed reads, non-running results,
takeover, eviction or a successor clear it; an unknown/dead/undecidable owner unqualifies it while
preserving the request. Listing membership follows conversation continuation links.

`TaskSnapshotRepository` publishes admitted read outcomes separately from the retained display
cache, including equivalent successes and failures. Its independent clock never invokes
callbacks or takes the snapshot-state lock. New read/eviction events and stopping invalidations
are sent after their state locks release; consumers reread current values. Generation fences
reject old single/batch completions and invalidate evicted reads. Authoritative eviction events
carry their revision and keeping set, so delayed eviction cannot erase a newer acknowledgement.
Idle updates skip the outcome scan when there is no request, and stopping publications occur
only when the qualified-ID set changes. The standalone VM queries on mount and invalidation,
keeps the badge Running, places the info notice before activity and disables only the composer
Stopping… action; send behavior and drafts are preserved. Other mounts receive no new treatment.

Settling is a separate notice qualification, not the retained Changes pane flag. The standalone
VM requires a live activity lease, a status-matching terminal snapshot, current event lifecycle
without read failure, and a latest-generation pending/capture_settling Changes result for the
current member under the same local observation scope. It does not require drained/caught-up
history, which would exclude settling output. Session/source/window changes start a new Changes
epoch; read start, cancellation, invalid event evidence, teardown and the cadence cap discard the
notice qualification. Ordinary Changes content and its cadence remain unchanged. The notice
precedes activity and leaves the reported badge/status intact. Completed without an observed
exit retains the reconstruction warning if predicates overlap. Local scope binding is consumer
freshness evidence, not an engine producer-generation certificate or atomic cross-command proof.

Standalone status availability comes from the latest admitted `TaskSnapshotReadOutcome`, not
from the retained display cache. Missing/evicted metadata is unread; an admitted nil or wrong-ID
result is unavailable; a matching result is available. Only the latter grants status-dependent
action authority. Invalidation rereads the current member and recomputes only when this three-state
value changes. Actual Stop, takeover, resume-copy, send/send-now and queued-message cancellation
also reread metadata synchronously, retaining list-owned workflow restrictions, including confirmations, so delayed main-queue rendering
cannot reopen stale actions. Retry captures the current member and restores authority only on
admitted success, including an equivalent success that does not republish the cached snapshot.

Unavailable overrides snapshot-derived warnings with a static badge and leading Retry read notice.
The composer retains its draft while locked; More keeps read-only identity/repository actions.
Unread metadata locks status-dependent actions without inventing a read error. Group/embedded
mounts retain their behavior. Independent history, Changes, sidebar and caller-approval reads are
not declared failed by a status failure; caller approvals keep their own current-request authority.
No task status, engine contract or persistent state is added.

Standalone task Stop uses the main window coordinator's mutually exclusive modal destination,
shared with the workflow launcher. The request captures the current run ID and the existing
client-derived earlier-turn exclusion list. Confirmation consumes the active request before
calling the VM's captured-target check and existing public cancel operation; navigation to a
different conversation, modal replacement, runtime loss or dismissal invalidates it. The native
sheet leaves the underlying task view and composer draft mounted. The composer shows Stop only
for an eligible standalone running task that has not been taken over, and disables it while busy.
Group, embedded and Parallel controls keep their existing confirmation behavior.


Standalone Continue presentation binds a captured runtime/conversation/full source and uses fresh
paired support evidence separately from retained owner state. Actual handlers revalidate current
status, runtime and owner state even before rendering invalidations arrive. Submitted operations
outlive view teardown; view-owned support and successor reads remain generation-fenced. Native
feed callbacks carry the rendered target/attempt, so a retained row cannot retarget a new member.
An accepted task may be pending; unknown or incomplete reads cannot reopen messaging or replay a
launch. Adopted descendants need positive owner path proof and actual predecessor ancestry through
the acknowledged member. Generic engine refusal text is displayed without interpreting diagnostic
data whose capability provenance is absent. Independent caller approvals keep their own checks.

## Messaging receipt and ledger boundaries

MonitorCore's typed messaging client preserves status separately from refusal notes,
and distinguishes pre-dispatch refusal from an unconfirmed mutation. A malformed
receipt or unusable task/run identity cannot establish acceptance. Each mutation
retains the fresh `messaging.v1` handshake; it never falls back to conversation
commands. Public task IDs retain the engine's bounded ASCII grammar and exact case.

`QueuedMessageState` takes an explicit standalone, workflow-node or workflow-run
source. Standalone reads prefer `messages`, with the contract's available follow-up
ledger as a legacy fallback; workflow sources never use that fallback. Delivery
targets use standalone successor IDs or workflow delivery task IDs. Only `queued`
permits cancellation. Delivered/cancelled rows retain metadata rather than text;
unknown states remain read-only. Parallel cancellation preserves the engine reply.

The typed TaskAction submission owner retains per-attempt evidence bound to the
captured runtime and exact task. Runtime epochs fence stale refresh adoption without
erasing unresolved attempts across runtime changes. Read-only status refreshes never
associate a ledger row with an unconfirmed submission by matching its text or sequence.
Another send, including switching Queue/Now, requires explicit acknowledgement of
the prior unconfirmed attempt. Capacity refuses before dispatch rather than evicting
unsafe evidence: 256 attempts, 16 MiB retained budget, a 1 MiB response reservation
and a 64 KiB runtime-binding bound.

Existing composer callers still use the raw adapters until their typed-outcome
integration. The submission owner does not yet establish composer resend/draft UI
behavior. A superseded error without structured successor data preserves the engine
message; prose is not parsed into routing authority.

Task transcript messaging uses the typed `TaskActionRepository` cancellation owner. Click-time runtime and epoch are captured before scheduling and checked atomically at owner admission, so runtime changes cannot retarget the command. A cancellation receipt, its attempt, task identity and current runtime epoch must agree before the transcript confirms cancellation or requests focus. Refused and unconfirmed commands preserve the ledger and never retry automatically. Historical ledger phase lines are presentation only and do not request focus. Explicit cancellation focus is consumed once by the actual outcome row, and is applied only while the app and its window remain active.

Task-detail Send and Send now share a synchronous in-flight guard and the owner's click-time
runtime/epoch authority. A current `messaging.v1` capability read enables submission; a failed
read remains unknown, while confirmed missing support locks the input without placeholder or
hint and hides Send now. Submission uncertainty survives navigation in the owner. A deliberate
resend requires a warning acknowledgement naming the retained attempt internally; neither text,
sequence nor later ledger rows reconcile it. Accepted queued refusals preserve queued status and
Cancel. Delivery uncertainty preserves the engine note and never prompts an automatic resend.

Task Detail shows Send now when the current runtime confirms `messaging.v1` and the task is running. At click time, standalone uses the latest admitted status and the other mounts reread the current task detail. Queued Send remains available on settled tasks. Only an unambiguous standalone queued `target_settled` advisory is omitted; workflow, refusal, reason and uncertain notes remain visible. Continue shares the synchronous message-submission exclusion and never resends queued messages. Source-ledger status supplies delivered outcomes and successor identity after continuation.

## Shared approval response authority

The task, Needs you and menu bar share one `ApprovalResponseOwner` constructed by
HfRepository's Module. `CallerApprovalController` remains a MainWindow UI controller.
Displayed evidence carries the selected executable, effective environment and
compatibility binding plus a synchronous runtime epoch. Inline runtime changes
invalidate old closures, including A→B→A. A response captures one ctl client and
re-reads the exact task/request, digest, generation, owner revision and full action,
then checks the deadline, permitted owner and caller-response capability before
invoking `approval-respond --monitor`.

Admission is atomic across surfaces. UI disappearance does not cancel an admitted
engine invocation or imply delivery cancellation. Known pre-invocation failures
release admission; invoked outcomes remain app-session evidence. An unresolved
invocation stays read-only through remount, pending-only refresh and a return to
the same runtime; there is no automatic or manual duplicate response path for that
identity. A stale card's Refresh performs reads only. Explicit Refresh may clear a local
never-invoked refusal only after the shared owner freshly requalifies the same
runtime/action, deadline and capability and proves no retained invocation record
exists before and after those reads. Shared busy, definitive invocation and unknown
records prevent that recovery; nothing is submitted by Refresh. Persisted winning responses
show channel, approve/reject and engine time, without attributing a person or device.
Decision, effective/delivered decision, delivery and observed execution stay separate.
Needs you compares and publishes the derived shared-owner projection as well as the
engine facts, so an unchanged pending inventory still reports busy, recovered
availability and uncertainty transitions without changing its engine-backed counts.

The approved UI reference is HarflowDesign `30b7e9d`,
`v2/scripts/screens-approval-states.js`: task approval states, Needs you approval and
stale checkpoint states, and menu-bar busy/stale/answered-elsewhere cards. Menu
approval cards offer Approve once and Reject only; a caller-response capability
missing from the selected runtime leaves the card read-only. A plain question
card answers inline (below); Answer still opens the app for questions with offered answers and for recoveries. The 380 × 560 popover retains fixed header/footer and a scrolling body.

The popover follows the runtime (HarflowDesign `8ec4d38`, `menu-bar/runtime-setup`, `-preparing`, `-failed`,
`engine-call-failed`). `MenuBarUseCase` publishes the `RuntimeSetupState` and a separate work-availability flag; the
repository derives the flag in a `nonisolated static` function from the setup state, the listing error and the shared
store state with `MainWindowGate.classify` (HfRepository), so the "+" button is disabled for exactly the gates that block
creation in the main window. While the state is not ready, `MenuBarRuntimeCard.card(for:)` replaces the sections with one
block (setup required, preparing, failed with the failure message; Open Harflow shows the main window), the connection dot
and subline row are hidden, and no spinner is drawn. On a ready runtime, a listing error that is not a managed-runtime
error becomes `MenuBarRefreshNote` (the sentence from `LoadingWorkError`, no refusal code) above the sections, with Retry
refreshing the listing; the rows stay.

A plain question (no offered answers) draws `MenuBarQuestionCard` (HarflowDesign `8ec4d38`, `menu-bar/question-*`). The VM keeps
the draft per item id (kept across popover close, dropped once the item leaves the snapshot) and the card phase
(`MenuBarQuestionState.Phase`) in `MenuBarVM+Questions.swift`; `MenuBarVM.phase(for:item:draft:)` is the pure outcome mapping.
`NeedsYouAnswerOutcome.failed` carries the message, the refusal code (a Code line on the card) and `legacyText`, the text the main
window has always shown; `.unknown` is the resume's timeout or no-answer outcome, classified in `NeedsYouAnswerOutcome.classify`.
An accepted, already-answered, stale, changed, caller-returned or approval outcome settles the card; a stale outcome shows the
runtime's own reason text (as the main window does) and a changed outcome shows the fixed "This request changed. Review it again."
line; settled and unknown cards are held per item id until `didPopoverClose()` even once the snapshot no longer lists the item. A
failed answer keeps the field and offers Answer and Open in Harflow. An unknown delivery disables the field, offers Open Needs you
and is never resent automatically (the card resets on popover close, and the person can send again): the use case sends one resume
per tap and the VM ignores a submit in every phase but editing and failed.


## Native workflow library

`WorkflowLibrary/` is the lightweight Workflows destination, independent of the retained editor,
Parallel view model and permission-preview runner. One appearance owns one cancellable public
`workflow list --monitor-view` lifecycle, gated by injected main-window visibility and scheduling.
The M08-A0 catalog parser and row mapping run in cancellation-bridged background tasks; unchanged
presentations do not write observable state. The composition-shared observation context supplies
the selected runtime and epoch without requiring approval capabilities. The runtime-bound command
checks that epoch during the CLI handshake. Rows additionally carry the mount identity, so old
callbacks and late reads cannot cross runtime A→B→A or a disappearance/reappearance.

Only successful empty reads show the empty state. Preparing stays loading; blocked or failed reads
use a source-scoped incident and retained refresh details. Same-scope refresh failures keep the last
successful rows. Edit and Run route exact saved names; Run never starts from the list. New workflow
routes to the retained editor, preserves its draft collision protections, and binds generation intent
and view identity to the new navigation UUID. The approved library states are HarflowDesign commit
`3101abe348a0757db8989074c8e554dd19463f08`, `v2/scripts/screens-workflows.js` (list/empty) and
`v2/scripts/screens-loading-more.js` (loading); the menu is commit
`b710856a31702e46e3b8f3a54be19f3cb7c422dc`, `v2/scripts/states-workflow-gaps.js`, workflows/new-menu.

### Workflow editor validation readiness

The editor follows approved HarflowDesign `b710856a31702e46e3b8f3a54be19f3cb7c422dc`,
`v2/scripts/states-workflow-gaps.js`: `checking`, `invalid`, `validate-unavailable`,
and `name-required`. `WorkflowValidationState` keeps presentation typed; strings never
establish Save authority. Save requires a nonblank name, an exact current
`validatedDefinition == effectiveDefinition`, a successful current validation state,
and the existing loading, baseline, conflict, busy, run and dirty guards. Each scheduled
edit clears the prior validation synchronously; cancelled or superseded responses fail
the existing generation and snapshot checks. The running and failed status glyphs use
the shared native status component at the approved 14-point size. Validation failures
retain engine detail without command-line installation instructions.

Readiness does not replace the save transaction: immutable snapshots, save validation,
baseline identity/revision checks, compare-and-set submission, draft retention and late
save reconciliation remain in force. This uses the existing Python engine 0.0.14
public validate/save operations and changes no engine pin or wire contract.

The same editor poll observes external saves through public catalog reads. Its
runtime observation includes the selected root and an epoch, also retained with
the loaded editor baseline, so switching away and back cannot revive an old
response. Only a complete, validated newer revision of the same workflow may
replace a clean editor. Local edits, replacement, deletion or inconsistent saved
content retain the draft and use the approved `workflow-editor/conflict` and
`conflict-unreadable` states. Adoption rechecks editor/load identity and edits
after suspended work; unchanged catalog observations leave editor state quiet.

The first-save name field follows owner-approved HarflowDesign
`533c5798873139a17d5519288e2df57b2de38ab7`, `v2/scripts/states-workflow-naming.js`,
`workflow-editor/name-entry-empty`, `name-entry-focused`, `name-entry-named`,
`name-entry-long` and their `-minimum` states. `WorkflowTitle` exposes a native
single-line “Workflow name” field in the existing title slot only while editing a
never-saved workflow with no selected run. Its direct name binding reuses validation
invalidation and draft persistence; leaving the field retains the draft. It adds no
submit, cancel, rename or engine operation. Saved workflows and runs keep static
titles. Field fitting uses the approved 96–260 point range; canvas node dimensions
are unchanged.

### Private workflow files

Workflow validation/save input uses the selected `CtlClient` effective environment's
explicit `TMPDIR` when supplied. An explicit root must be nonblank, absolute, free of
NUL, writable and an existing directory; invalid roots refuse before CLI dispatch and
never fall back to ambient temporary storage. With no explicit root, the existing
Foundation temporary-directory default remains. Each input owns an exclusively created
0700 UUID directory and an exclusively opened 0600 definition file. The complete bytes
are written and the handle closed before the CLI receives the path; cleanup is limited
to the directory whose exclusive creation succeeded.

Editor draft replacement writes a private 0600 exclusively created, no-follow UUID file
inside the draft directory, closes it once, and renames it to the draft name in that same
parent. Failure preserves the previous draft and removes only the owned temporary file.
This avoids Foundation atomic-write staging in another temporary directory while retaining
atomic name replacement; it makes no new fsync or crash-durability guarantee. Wire bytes,
CLI options and engine-owned persistence remain unchanged.

## Saved workflow discard

`WorkflowVM+Discard` prepares the shared HfUI confirmation with a fresh public `get` result, showing its saved revision. Cancel is the default action. Confirmation consumes one request token, rechecks the captured editor and draft context, then reads the saved record again and requires the prepared name, workflow identity, revision and definition to match. Malformed or failed reads and newer draft-save completions refuse the discard and preserve the draft. The existing local discard transaction checks the captured authority before persistence and deletion, so persistence cannot silently adopt a newer completion and remove its draft. Never-saved drafts retain the existing direct reset.

`WorkflowVM+Delete` captures the editor/draft identity, loading and appearance generations, saved baseline, exact draft-save completion and selected runtime. A fresh confirmation supersedes an abandoned one; Cancel is the default and a confirm token is consumed once. Confirmation rechecks eligibility before issuing the runtime-bound public name-only delete. Only an exact `deleted` name acknowledgement permits navigation; missing, malformed or different acknowledgements show an unconfirmed-deletion reason, retain the draft and never retry automatically. Late success or failure cannot navigate, refresh or publish errors into a changed editor. A typed contextual failure uses the existing HfUI Banner, independently of generic error text. This local fencing cannot protect a remote replacement atomically: the public command has no compare-and-swap. Successful deletion retains the existing local draft policy. The approved More menu omits Duplicate; the internal duplicate operation remains for Save a copy and reload.


Design: HarflowDesign `b710856a31702e46e3b8f3a54be19f3cb7c422dc`, `v2/scripts/states-workflow-gaps.js`, `discard-confirm`.

### Workflow builder activity workspace

`WorkflowBuilderWorkspace` measures the main detail viewport below the standalone node row.
`WorkflowBuilderLayout.widths(viewport:)` allocates one divider, up to 460 points of activity,
and the remaining canvas width. The activity has priority within the bounded viewport.
Every width is nonnegative. The canvas retains its existing geometry and scrolling; no stacked
layout or node scaling is selected for narrow space. Selecting a node during a builder session
does not add a second inspector.

The whole workspace (standalone row and split) is wrapped in `WorkflowPaneViewport`, a local
`NSHostingView` with no sizing options. Under the floating sidebar the detail pane spans the window,
and without this boundary the canvas's AppKit scroll view applies the sidebar's leading safe area a
second time and collapses. The canvas and activity regions are accessibility containers with their
own identifiers, so the identifiers do not override those of their descendants.

The explicit `TaskDetailChrome.builder` mount uses the existing workflow-builder VM and
transcript/composer, including approval and Always allow Harflow tools. It publishes no task
window toolbar and mounts no legacy Events side pane. A compact Workflow builder heading
shows backend and task status; notices, continuity, outcomes, takeover/spawned facts and
expandable public task facts, reported results and event material live within the activity
column. The heading's title and backend rows stay pinned; the approval banner, the heading's
feedback and the resource card form one region above the transcript that scrolls with a 48 point
floor when it does not fit. `TaskBuilderColumnLayout` gives the transcript column at least its
minimum (the feed keeps 80 points), places it directly under that region's actual height and caps
the region at half the column; its sizing is the pure `TaskBuilderColumnSizing`. The loading mount
follows the same chrome, and its placeholder blocks shrink to the column
instead of using the fixed widths of the other mounts. Group, embedded and standalone task
mounts keep their existing behavior. Generation, runtime/session/attempt authority, saving and
Return to canvas eligibility remain owned by the existing workflow paths.

Design references: HarflowDesign `34c3b0576e221d17b1096136db6c5d0fbb4c5000`,
`v2/scripts/screens-workflow-editor.js`, `edit-with-agent`; subsequent agent/generate
states in `b710856a31702e46e3b8f3a54be19f3cb7c422dc`,
`v2/scripts/states-workflow-gaps.js`. Source layout does not establish desktop geometry
or accessibility acceptance.

## Orchestrator attention

The approved HarflowDesign decision `e4e91f0`, drawing `dbb933a`,
`v2/scripts/states-orchestrator-attention.js` and `v2/styles/orchestrator-attention.css`
(`workflow-run/orchestrator-attention`, `-minimum`, `-waiting`) adds presentation only.
`WorkflowOrchestratorAttention` uses positive `approval_summary.pending_count` for “Run needs you”;
worker approvals retain their exact ownership and the orchestrator keeps its execution metadata.
An explicit held `awaiting_caller` summary shows “Needs you” instead of the orchestrator's running
metadata and suppresses the stale choosing-next-node activity line. A matching current steering
observation can override the summary, including withdrawing the cue; only positive waiting evidence
survives its own revalidation. A hold alone, opt-in alone, unknown fields and terminal or builder
runs do not establish this cue. No approval, steering or execution authority changes.
The additional worker cue row reserves 24 points in both the card and the run pane's chrome sizing.
