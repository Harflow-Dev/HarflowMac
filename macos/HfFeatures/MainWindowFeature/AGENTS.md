# MainWindowFeature

Root AGENTS.md applies (`../../AGENTS.md`).

The main window's whole split view, including its own navigation view: Sidebar (task list,
search/backend filter, parallel runs), New Session (start a headless task), Parallel (one column per
group member), and TaskDetail (the Activity feed, the Events and Summary content, the Inspector, the
MessageBox). `MainWindowCoordinator.start()` returns `MainWindowNavigationView` — the
`NavigationSplitView` is generic over the `MainWindowNavigationCoordinator` protocol, never the concrete coordinator. There is
no embedded terminal anywhere in this package:
"Take over" opens the regular macOS Terminal.app instead, through `HfRepository.TakeoverService`.

- Swift 6 language mode (tools 6.2 default).
- Depends on `HfUtilities`, `HfCommon`, `HfUI`, `MonitorCore`, and `HfRepository`.
- `MainWindowCoordinator.selection: MonitorDestination?` and `presentedSheet: MainWindowSheet?`
  own selection and mutually exclusive modal state app-wide. `isNewSessionPresented` and
  `isWorkflowRunnerPresented` are compatibility projections; dismissing either clears only its
  matching active destination. Lightweight preview/test coordinators may derive `presentedSheet`
  through the protocol fallback rather than storing it. `AppCoordinator` (the app target's real root
  coordinator) delegates
  `.task`/`.group`/`.newSession` straight onto `MainWindowCoordinator.handle(path:)` for the
  URL/notification/Cmd-N paths it owns; there is no app-target `Selection` enum, no `AppModel`, and no
  mirroring layer.
- `MonitorDestination.pendingLaunches` selects `PendingLaunches/`: the pending launches list and the
  selected launch's detail over the shared `PendingLaunchRepository`. `PendingLaunchesVM` holds one read
  lease between `didAppear` and `didDisappear`, subscribes to the snapshot reduced to `(runtimeIdentity,
  runtimeKnown, inventory, lookups, a Stop attempt fingerprint)` with `removeDuplicates()` (the fingerprint only
  triggers a reproject), projects the synchronous owner snapshot to the inventory, the lookup stored for its own lease
  and the selected ID's Stop evidence, and builds `PendingLaunchesPresentation` and `PendingLaunchDetailPresentation` together in
  a detached task applied only for the current generation. `PendingLaunchesViewRepository` only forwards. A
  refused lease overrides the snapshot with the failed state; "Check again" refreshes the held lease or
  reacquires one, and the VM never cancels the owner's refresh task. `.capacity` and every other failure
  show the failed copy; `.incomplete`, `.requestBudget` and `.deadline` show the incomplete copy. An idle
  inventory with no result after a read was observed in this appearance (a superseded read) shows the failed
  state. "Check again" sits below the rows and is disabled, not hidden, during a re-read; the empty state
  never shows the action.
- Selected launch (`PendingLaunchesVM+Detail`): rows are buttons. Selecting one acquires a lease if none is
  held, calls `bindSelection` synchronously, records the owner's synchronous runtime identity and bumps a
  local epoch, then queues `check`. The detail shows only a lookup whose `selection` equals the current one;
  before one is stored it draws a copy-free placeholder, and a first check that stored nothing shows "Launch
  status unavailable". Checks and `resolveRecorded` run through one chain per acquired lease (a newly
  acquired lease starts a fresh chain) that awaits (never cancels) the previous call, because the owner
  answers `.busy` while an earlier call is outstanding; Check again and Check task status are disabled while
  any call is queued or in flight. A recorded result is routed through
  `PendingLaunchesRouting.openRecordedTask` (held weakly; the coordinator calls `selectTask`) only when it
  is `.admitted` for the selected ID and the screen, selection, runtime identity and epoch are unchanged;
  busy, capacity, superseded and changed results are inert, any other failure sets the handoff failure for
  the current selection. Back, disappearance, a runtime change and reappearance clear the selection and show
  the inventory; in-flight owner calls are never cancelled and their results fail the epoch check.
- Stop for a pending launch (`PendingLaunchesVM+Stop`, `PendingLaunchStopEvidence`, `PendingLaunchDetailPresentation+Stop`).
  The subscription source also carries token-free `PendingLaunchStopEvidence` for attempts of the engine's current
  runtime (matched by runtime token equality, so returning to an earlier runtime restores its attempts; none while the
  runtime is unknown); the projection keeps the selected ID's `latest` attempt, its unsafe generations and its
  unconfirmed (requested or uncertain) generations. Classification is total and conservative: sending, not sent
  (any local refusal or nothing dispatched), preflight changed, did not start (only `targetIsProvenNotStarted`),
  requested (any other acceptance, including settlement after running), uncertain, refused (the engine message with
  whitespace collapsed, capped at 1024 characters, then escaped with `TaskChangesDisplayText.diffSafe`). Stop shows
  only for Waiting, Preparing and Launch granted with `cancelSupport == .supported`, no unsupported observation and
  a known runtime (`stopEligibility`, shared by the mapping and the VM), is disabled while any check, resolve or
  preparation is queued or in flight and while an attempt for the generation is sending, and is hidden once an
  attempt for that generation is unsafe (no re-offer after any resolved attempt, including a transient refusal).
  Outcome cards win over the checking placeholder until the latest attempt is acknowledged by a Check again that
  stored a lookup; selecting the row again never acknowledges it. The unconfirmed note shows on every status card of
  the ID while a requested or uncertain attempt exists, except an eligible card of a newer generation. `didTapStop`
  prepares through the same serialized chain as checks (inert unless the freshly computed detail offers an enabled
  Stop), and presents a confirmation only if the reprojected lookup is still pending for the same generation and
  eligible. The coordinator owns the `.stopPendingLaunch` sheet: every non-confirm exit (Cancel, Escape, binding set
  to nil, replacement by another sheet, leaving the destination, runtime loss, Back/disappearance through
  `dismissPendingLaunchStop`, a rejected presentation) reaches the single `endPendingStop` once, which cancels the
  request (`.userCancel` returns focus to Stop after the sheet is gone, `.discard` does not); Request Stop releases the
  request first and calls `confirm` once, and the title takes accessibility focus after the sheet is gone. Focus is requested from the sheet's native
  `onDismiss` (`pendingLaunchStopSheetDidDismiss`), scoped to the dismissed confirmation's ID, never synchronously when
  `presentedSheet` is cleared; a refused submit also requests Stop focus, which lands only if Stop is enabled when the dismissal arrives (best effort after `.refused(.changed)`, whose refresh check is usually still running). `submitStop`
  runs only from `confirmStop` and `prepareStop` only from `didTapStop`: nothing is ever retried. A Check again also
  clears both "Stop was not sent" sources, and a preflight-changed attempt queues exactly one read.
- **Task draft retention** (`TaskDetail/TaskDraftStore.swift`, `Coordinator/MainWindowCoordinator+Drafts.swift`). The standalone
  task composer's unsent text lives in a coordinator-owned, non-observable `TaskDraftStore`, not in the task view
  (which the coordinator rebuilds on every mount). Scope: the standalone mount only; Group, embedded, Parallel,
  workflow-activity and New task composers keep local state. `buildTaskDetailView` writes nothing observable to the store
  (`draftMount(key:members:currentTaskID:)`); `TaskDetailView` keeps the resulting `TaskDraftMount` in `@State` and gives
  `MessageBoxView` only `mount.text`, a store-mediated binding. Writes happen on edits; ownership and conflicts are
  decided only in `reconcileDrafts()` (run from every listing change before anything else, skipped while the store
  is idle). Membership comes from `conversationKeyAndMembers(for:)`, the single source shared with
  `normalisedConversationID`, and the listing-wide `TaskDraftPartition`; qualified continuation/parent links and
  session buckets only, never `spawnedBy`. **Authority rule:** a draft's known members and owner task are draft
  ownership only; no code outside the store's resolution and reconciliation reads them, and they are never an
  action target, engine identity, Continue proof or routing. A join never merges or deletes (the loser is
  shadowed), nothing is capped or evicted, nothing is persisted. Do not add a second reader of the maps.
- **Motion and clocks.** `MainWindowCoordinator.motionPaused` (a `MainWindowNavigationCoordinator` requirement; preview and test conformers return false through the protocol default) follows `MonitorVisibility.mainWindowVisiblePublisher()` between `startShellObservation()` and `stopShellObservation()`, after `receive(on: DispatchQueue.main)`, and is written only when the value changes. `MainWindowNavigationView` injects it as `hfMotionPaused`; the root-graph clocks (`TaskStatusLabel`, `TaskLiveClock`, `SummaryPaneView`, `WorkflowOnDemandCallRowView`, `NeedsYouAgeText`, HfUI's `StatusPill`) build their `TimelineView` from `HfClockSchedule`. The flag is not copied into sidebar or feed row hosts or their fingerprints (a flip would remeasure the sidebar and reconcile the feed), so `TaskRow`'s and `ActivityFeedSupplementaryRow`'s 1 Hz clocks keep ticking while hidden: an accepted residual. A flip of `motionPaused` still re-evaluates the navigation view's body and re-runs `updateNSView` (a no-op diff) of the representables in the root graph; that is accepted because visibility flips are rare. Running motion is Core Animation: the workflow node's `WorkflowRunningOutline` is `LayerOutlineView` (conic gradient, 3 s turn, ring mask; Reduce Motion resolves as `HfMotion.reduceMotion(override: hfReduceMotionOverride, system:)`, like `RunningSpinner`, and holds it still), and the loading canvas's connectors pass their outline to `shimmering(maskedBy:)`. `FeedRunningSpinner` and `LayerSpinnerView` stay here for the feed and `TranscriptWorkingGlyph`; HfUI's `RunningSpinner` is the same look in HfUI, under a different animation key.
- `HfUI.withPresentationContext()` is applied exactly **once**, at `MainWindowNavigationView`'s own
  root. Every screen under the navigation view, including the New Session sheet, shares that
  one `@Environment(\.viewEvent)` through the presenting view's environment.
- `SidebarRouting` doubles as the read side of that same selection state (`selection`/
  `selectionPublisher()`) so the Sidebar's `List(selection:)` binding reflects a selection made
  elsewhere (e.g. "Open parent" or a breadcrumb tap in `TaskDetail`), not just its own taps.
- Model, effort and turn-limit controls come from `BackendCatalog.controls(for:)` (three-state per control, all unknown unless the catalog is `.available`) and are never keyed on backend names. New Session keeps the controls visible; `unsupported` keeps the per-control message, `unknown` adds no suggestions and, only while the catalog is not available, one message ("Harness options can't be checked until the harness list is available.") when a model, effort or turn limit is set. An available catalog whose model gate is unknown (failed identify) shows no warning and lets the engine decide. Facts never mutate requested values; the VM reloads model suggestions when the model control becomes supported.
- **Model listing note.** New Session reads the model listing, not just rows (`NewSessionUseCase.modelListing(for:)` and `refreshModelListing(for:)` over `ModelCatalogRepository.listing(for:)` and `refreshListing(for:)`), and `NewSessionVM` publishes `modelListingPhase` (`idle`, `loading`, `loaded(ModelListing)`) and `modelNote`, the one note under the Model field, made by the pure `ModelListingNote.make` (design `v2/docs/decisions/README.md` "Model picker states"): the per-control message, then no note for a harness that is not found (the harness popover already says so), loading, not installed, unavailable plus a reason sentence and "Try again", empty, truncated plus dropped rows, unsupported, and a generic sentence for an unknown or unreadable listing. Reason sentences name the harness by `BackendStyle.displayName`; `source_missing` follows the listing's `source`. The note never blocks Start and is never a validation message; the field is free text in every state. Loads and Retry share one task slot and a generation fence (bumped by every load, retry, `didDisappear` and a model control turning unsupported; an answer applies only if the generation, the backend and `showsModel` still match, after both the read and the detached ranking). The VM keeps each harness's last listing and ranked options for its lifetime: a usage change only re-ranks the loaded listing, switching back shows the retained listing at once, `loading` appears only with nothing retained or on Retry, and `modelOptions` (which effort gating reads) is kept while a same-harness reload runs. "Try again" is hidden while options are locked and inert unless the loaded listing is `unavailable`. There is no "Use default model" button: "Default" first in the suggestions, or an empty field, keeps the harness default. A suggestion the harness marks as default carries a trailing secondary "default" in the native menu item (New Session only; the workflow editor's `ModelChoiceModel(_:)` does not map it). `NewSessionView` takes `harnessPresented:` and `repositoryPresented:` for hosted captures.
- The workflow candidate editor takes `backendControls: [String: BackendControls]` (mirrored by `WorkflowVM` from the catalog at init, in `didAppear` and from its publisher, released in `didDisappear`, written only on change). A row is hidden only when its control is `unsupported`, unless a value is saved (a saved value is never hidden while it is still sent); an `unknown` control shows its row editable with "Can't be checked right now", Effort then offers Default plus the saved value (never invented levels), and Turn limit shows only an explicitly saved `max_turns`, never the implied 100. Model suggestions load only for a `supported` model control. `replacingBackend` clears `max_turns` unless the new harness's turn cap is `supported`.
- **New Session recents.** The repository popover's Recent chips are filtered off the main actor to existing absolute directories (`NewSessionUseCase.existingDirectories(among:)`, checked in batches of 20 until five exist, behind one cancellable task and a generation fence bumped by every refresh and `didDisappear`); they refresh on `didAppear` and `didOpenRepositoryPicker`, and are empty until the first check completes. The chips lay out in `PillFlowLayout`, one line each, at most 312 points of text plus 16 points of padding, with native middle truncation and the full name and path available to accessibility. An empty list omits the Recent row. The picker commits a typed path on Return, focus departure or dismissal, using the same existing-directory predicate as Start off the main actor. A changed field clears its repository error and invalidates a pending check. Start cancels any pending commit check and probes the directory again. Repository errors stay separate from qualification and launch outcomes. `ModelPickerStatesHostedTests+Repository.swift` hosts the open popover and checks this.
- The New Session directory chooser is presented by `MainWindowCoordinator.chooseDirectory()`
  (`NSOpenPanel`, AppKit) — never the VM, which only calls `routing.chooseDirectory()` and awaits
  the result. New Session is headless-only: a non-blank message is required to start.
- `HfUI.TaskRowModel`/`TaskRow` gained Sidebar-only fields (indent, meta line, running clock) in an
  earlier dispatch, with defaults that keep `MenuBarFeature`'s existing rows byte-identical — see that
  file's header for why one component covers both screens' rows.
- **Collapsible task tree.** `TaskRowModel` gained three more Sidebar-only fields —
  `hasChildren`, `isExpanded`, `guides: [MonitorCore.TreeGuide]` — again defaulted to keep MenuBar's
  rows byte-identical. `TaskNode.flattenedWithGuides()` (`MonitorCore/Lineage.swift`) is the pure
  guide computation; `SidebarVM` owns the collapsed-task-id set (expanded by default, lives for the
  app's lifetime), `didToggleExpansion(taskID:)`, and the ←/→ keyboard handler
  (`didPressMoveCommand(_:)`, attached to the sidebar `List` via `.onMoveCommand`, never the window).
  A collapsed parent's meta line becomes the subtree summary ("N sub-tasks, M running"); an active
  search/backend filter force-expands the ancestors of an actual match **for display only** — it
  never mutates the collapsed set, so clearing the filter restores exactly what was collapsed.
  **The pending reveal is coordinator-owned, not VM-owned**, precisely because
  `MainWindowCoordinator.selection`'s own `didSet` drops a repeated assignment (see its doc comment):
  `handle(path:)`'s `.task` case and the shared `ParallelRouting`/`TaskDetailRouting.selectTask(_:)`
  both call a private `requestReveal(taskID:)` that stamps a fresh `PendingReveal(taskID:requestID:)`
  every time, repeats included, and fires it through `SidebarRouting.revealPublisher()`; the sidebar's
  own click (`SidebarRouting.select(_:)`) deliberately does not. `SidebarVM` expands the revealed
  task's ancestors and consumes it via `consumeReveal(requestID:)` — once; a reveal for a task not
  yet in the listing stays pending and retries on every subsequent listing; `didAppear()` also checks
  `routing.pendingReveal` directly, so a reveal requested while the sidebar was unsubscribed (window
  closed) is not lost.
- `Component/TimelineRow.swift` and `Component/ToolRow.swift` (root-level, not under `Parallel/`) are
  shared Model+View pairs Parallel and TaskDetail's own `TimelinePaneView` both use.
- **Transcript style.** `ActivityFeedStyle` (`TaskDetail/Activity/ActivityFeedStyle.swift`) is `.standard`
  (default everywhere, unchanged) or `.transcript` (`TaskScreenStyle` metrics: 760 column, 32 point
  side padding, 16 point row gap, user bubble, prose, tool head/body, working row, turn separator,
  the `--bg` pane background). It travels `TaskDetailView(transcriptStyle:)` → `TimelinePaneView(style:)`
  → `ActivityFeedView(style:)` → `ActivityFeedNativeModel.style` and reaches row views through the
  `activityFeedStyle` environment value set by the row root, so measurement and display agree. A style
  change is part of the feed's root-inputs key and remeasures through the structural route. On for the
  standalone task (`MainWindowCoordinator.buildTaskDetailView`) and Group
  (`GroupPresentationView`) mounts; off for the builder mount (`isEmbedded`) and the workflow surfaces.
  `.lane` is the same transcript metrics (`isTranscript` is true for both, so every row view follows) at the
  lane's insets: 16 point side padding, 16 point top padding, 12 point row gap, no 760 column (the feed fills
  its lane; `ParallelColumnView` passes `style.horizontalPadding` and the lane body adds none around the feed),
  the single-dot working row, and no "N activity items" line. `.laneAfterBlock` is `.lane` with content above the feed (history boundary, prompt, result; a lane's outcome line is in the feed tail, not above it): the first entry then sits one 12 point row gap under it instead of the 16 point body inset, so nothing overlaps. Lane head (`ParallelLaneHead`): glyph, task title (two lines at most), caption ("Claude · Opus 5.5", plus "· taken over"; the model is the engine's `backend-models` label whose `value` equals the lane's
  trimmed model exactly, else the raw model id, and left out when the model is blank: `ParallelLaneStatus.caption(current:modelLabel:)`.
  `ParallelVM` asks `ParallelUseCase.modelOptions(backend:)` once per member backend per appearance (never for the Graph inspector,
  which does not draw the caption), keeps the labels for that view model's life only (a new group selection builds a fresh one; what persists across opens is the
  repository's per-backend cache), asks for the backend of the snapshot-merged current member (the one the caption reads), ignores an
  empty answer until the next appearance or a new backend, and on a changed non-empty answer patches the cached descriptors,
  presentations and inputs' captions on the main actor and publishes the columns once, without rescheduling: the caption is not part of
  `ParallelColumnInput` equality, so an in-flight build is neither cancelled nor made dirty, and a build that commits later stores the
  descriptor's current caption; `didDisappear` cancels in-flight requests), status caption ("Running 03:24", from `ParallelLaneStatus` over `TaskBadgeModel`) and the Lane actions menu; the history notice is a bordered boundary block drawn only while a notice exists, and when "Load current activity" completes the head takes focus and announces "Current activity loaded". Parallel lanes (`ParallelColumnChrome.lane`, group
  and workflow run) use it; the Graph inspector's column stays `.standard` with the three-dot live step. Tool bodies are unbounded in height (no 220 point cap): a recorded deviation pending owner review.
  `MessageBoxStyle` follows the same mounts through `TaskDetailView`: `.transcript` is the solid
  `.hd-composer` surface, `.standard` keeps glass for the Graph inspector and workflow composers (the selected node pane's plain composer, `WorkflowActivityMessageComposer(isSelectedPane:)` without `composerEdge` or `selectedTaskInspector`, takes HarflowDesign `b710856`'s insets through `MessageBoxView`'s `wrapperInset`, `showsTopDivider` and `boxInsets`: a full-width top divider, 12 point wrapper padding and 8/8/8/12 box padding, so the controls sit about 20 points above the pane bottom; the glass surface and its stroke remain the recorded deviation, and the `composerEdge`, inspector, steering footer and panel mounts keep their own metrics), and `.lane` is the Parallel lane's
  composer: the transcript surface in one row (padding 8/8/8/12, field at least 24 pt or 40 pt locked, 28 pt send), queue only (no Send now,
  hint or Stop; ⌘↩ binds only while the field is focused). A lane's outcome line (`ActivityFeedTailPresentation.Standard.outcome`) sits in the
  feed tail after the pinned bubbles, and in the lane foot above the composer while the feed shows its skeleton; the inspector keeps it at the top. Field and actions stay
  in one row with the printed hint (`.transcript` and `.standard`; `.lane` prints no hint); the stacked form and an editor swap wait on a design for Send now and locked states.
- **Summary entry.** The standalone transcript (`TaskDetailChrome.standalone` only, copied into
  `TaskDetailTimelineInput.showsSummaryEntry` from the VM's explicit `chrome:` init parameter) can end with
  `ActivityRow.summary(SummaryEntry)`: the "Summary" divider (the shared `TurnSeparatorDivider`, an accessibility
  heading) and the reported summary as agent prose a transcript row gap below it, as the last row, before
  approvals, the tail and the bottom sentinel. `TaskDetailSummaryEntryRule.decide` runs in
  `TaskDetailTimelineBuilder.build`, off the main actor. Every build requires a completed task and snapshot of the
  conversation's last member, a non-blank `TaskReportedSummary` projection (the one projection `recomputeSummary`
  shares), no managed-workflow result error and `logState == .final`. A decision already made for the same member,
  raw summary and observation source (`EventObservationFrame.scope`, which a source adoption or window reset
  changes) is kept as is, whatever the currentness or drain state, and is never deduplicated again. Establishing a
  new decision also needs `forwardDrained`, `caughtUp` and `currentness == .current`, none of the evidence-loss
  reasons, text evidence (no text item with `hasOlder` waits for paging), and the entry is suppressed only when the
  raw summary equals, byte for byte, the member's last `.text` item of any kind; a streaming last text never
  suppresses. `summaryEntryShown` is part of the timeline presentation, written to the VM only on change, and makes
  the Events usage group drop the hero and Result.
- **Standalone right pane.** `TaskDetailView(chrome:)` takes `.standalone` (the window's task selection, built by
  `MainWindowCoordinator.buildTaskDetailView`), `.group` (the default; Group's task pane) or `.embedded` (the
  workflow builder row). Only `.standalone` gets the adaptive 420 point pane; `.group` and `.embedded` keep the
  always-mounted legacy pane (320 and 280 points) with `eventsExpanded`, and never build the pane controller or
  store (`TaskPaneHolder` creates them on first use). The pane is mounted only while open and has tabs `Changes`,
  `Artifacts` and `Events`. Logic lives in `TaskPaneController`: a
  flexible clear layer measures the container that holds the column and the pane, and both are drawn over it, so
  the measured width never depends on the pane mode. The width itself is unobserved; only the derived `mode` is
  observed and written when it changes, so a live resize does not re-evaluate the view per frame. At 900 points
  and above the pane is split (the column reserves 420 points of trailing padding); below, it overlays the column
  with the popover shadow and a 1 point outer ring and the transcript width is unchanged. The pane is one view in
  both modes (only padding, shadow and ring ink change), so crossing the threshold never remounts it.
  Choices persist in `MainWindowCoordinator.paneState` (`TaskPaneStateStore`, keyed by conversation id, because
  `.id(conversationID)` destroys view state): open or closed, the person's selected tab (`nil` until they choose),
  expanded facts groups, the applied default (open and tab), whether Technical info is expanded, and (in a separate bounded, unobserved dictionary that never creates
  or evicts an entry) the Events scroll offset, so a close, tab switch or split/overlay crossing restores the
  reading position against the same document height. The default tab is resolved with the open default, once: `Changes` for a terminal status, `Events` for running,
  pending or any other status, and `Events` is shown before the default is ready; a pane already shown on that fallback
  keeps it as its default so it never jumps, and a person's selection wins from then on (`revealFacts` still forces
  Events). The default is resolved once, on first show, and stored: a
  conversation first shown running (or taken over, or failed) stays closed when revisited after it finishes, until
  the person chooses. Only a done task whose own snapshot observed an exit is open by default, and only while the
  container is at split width (below 900 it closes again); a person's own open or closed choice wins through any
  width change. `TaskSnapshotEvidence` (fed from the VM's shown task, its matching snapshot and the observation
  frame's `logState`) is the pure source of the default and the exit row: a real exit code is always shown;
  "Not observed" only for done with no exit, and failed with no exit when `log.state` is `incomplete`; every other
  terminal status without an exit shows a dash. The Events tab shows facts groups (Task, What was enforced,
  Notices, Continuity when shown, and the usage group holding `SummaryPaneView`: "Reported result and usage", or
  "Reported usage" without the hero and Result while the transcript's Summary entry shows), collapsed unless revealed, then `PublicEventsView`: the "Captured activity facts" heading and tool-count line, then the "Captured activity" heading, which is the only focus target of the pane's history actions (focusable only after one). Under it come the warning note "Captured history unavailable" with "Retry history read" while `.retryRead` is offered, else "Load earlier" while `.loadEarlier` is offered, then the caption and the records. When `.retryRead` is offered, only the earlier-page read failed (`history.olderReadFailed`), the window has records and no `.rebaseWindow` is offered, the note instead reads "Earlier records couldn't be read" / "Records below stay. Retrying reads the same earlier page again." with the same "Retry history read" button (`task-events.retry-history-read`) and is drawn after the records caption, in the place of "Load earlier"; the two notes are mutually exclusive and share one view and the same announcement and focus handling. A current, fully read, empty window draws "No rows in the available captured history" and its caption instead (`PublicEventsPresentation`). Actions dispatch through `didRequestObservation` for the shown frame's task, and activating one announces it and moves keyboard and VoiceOver focus to the heading; the transcript boundary keeps its own copies. `revealFacts(group:origin:)` opens
  the pane, selects Events, expands the group and moves keyboard focus and the VoiceOver cursor into it. Escape
  (handled by `PaneEscapeMonitor`, a window-scoped local key monitor that works with no focused
  descendant, acts only when focus is nowhere, inside the task detail region, or in the current visible
  reveal-origin toolbar chip, and passes Escape through to a field
  editor, a sheet, another window, another region such as the sidebar, or a Command/Option/Control/Shift key;
  a declined result must be side-effect free. Escape typed in the composer passes through and does not close the
  overlay, a deliberate deviation; any in-window dialog added later must be excluded from this monitor) leaves a
  focused group, then closes an overlay, then closes a pane a reveal opened; every close of a revealed pane
  (Escape, the close button, the toolbar toggle) returns focus and the VoiceOver cursor to the originating control that
  revealed it. Closing, opening and tab selection clear any pending focus request, and person-driven changes run
  through `pane.animated`. The overlay pane carries the modal accessibility trait. The window toolbar's inspector
  item keeps its identifier and reads "Show right pane"/"Hide right pane" on the standalone mount only (Group keeps
  "Show/Hide event details"); its snapshot carries the open state and that label choice, so the equality boundary
  is unchanged.
- **Task top bar (standalone mount, M05 stage D1).** The shell's single `.principal` toolbar item draws
  `TaskTopBarPrincipal`: the title, status badge (`TaskBadgeModel`/`TaskStatusBadge`), a fixed busy slot, meta and the
  connection status, laid out inside a width cap by the pure solver `TopBarPrincipalLayout.solve` (the toolbar never
  truncates a principal item; it overflows the other items). Every other selection keeps the shell's `contextTitle`; a
  task that is loading draws its loading shape (below) instead. Content travels through `TaskTopBarHolder` (owned by
  the coordinator, exposed as
  `topBar`): a standalone `TaskDetailVM` publishes a quantised `TaskTopBarContent` through `TaskDetailRouting`
  (`publishTopBar`/`clearTopBar`/`activateTopBar`/`deactivateTopBar`/`retryTopBarActivation`; a publish retries activation only when no other writer holds the bar), writing only on change, on every `didAppear`
  and clearing on `didDisappear` (a task that goes missing publishes `notFound` instead). The holder shows only the
  entry of its `activeTag`, and only
  while that tag's conversation equals `shownConversation`, which the coordinator sets from `selection` (never from a
  view body) with the same normalisation as `buildTaskDetailView`; a change drops the active tag, so one task's content
  never flashes over another's. A listing change refreshes `shownConversation` only while no tag is active. The shell
  measures the window into a `TopBarWidthBand` (under 1100, 1100, 1280, 1600) and writes it into `TopBarLayoutState`
  only when it changes, never reading it, so it does not re-evaluate on a crossing; the band gives the cap (read by the
  principal) and an observed `isNarrow` (read through the `topBarLayout` environment value by the task view's chips,
  which re-evaluate only when it flips). Group and embedded keep the `task-detail.status` item,
  the full header and `contextTitle`. The standalone toolbar's chips (`task-detail.chip.continuity`, `.notices`,
  `.access`) are separate trailing items that appear only while their condition holds; they reveal the matching facts
  group and return focus to the chip where AppKit accepts it. The ordinary badge is derived from `TaskSnapshotEvidence`
  (`ownerState`, `settledDuration` and the exit come from the matching snapshot); HfUI `StatusBadge` is unchanged. On
  the standalone mount the legacy header is absent: the toolbar, its chips and More actions own its former
  metadata and shortcuts. Only a present outcome keeps a compact feedback row. The short subtask provenance
  line follows Original request, while Events Task facts preserve the full first-member routing sentence and
  takeover note (including the prior banner fallback). Group/embedded retain the legacy header and controls.
  No explicit toolbar id may be reused or duplicated.
  **Task slot states and loading (HarflowDesign `9709483`).** The standalone task's slot is the enum `TaskTopBarSlot`:
  `loading(title:)`, `loaded(TaskTopBarContent)` and `notFound`. The holder exposes the shown writer's state as
  `shownSlot` (`shown` is its loaded content) and a second, coordinator-written `preMountSlot`; the principal reads
  `shownSlot ?? preMountSlot`, and the shell never reads either. A mounted standalone `TaskDetailVM` publishes the
  state in `recompute`: `loaded` as before, and for a task it cannot resolve `loading(title:)` (title from
  `topBarLoadingTitle`: the requested task for an execution child, else the first member; normally `nil`) until the
  listing is read and `notFound` after (`publishTopBarMissing`, through `TaskDetailRouting.publishTopBarSlot`;
  `seedHasListed` reads the listing's readiness synchronously on appearance, writing only on change so a read listing
  never flashes loading). `notFound` and no state at all draw the caption.
  `MainWindowCoordinator.taskTopBarPreMountSlot()` (`MainWindowCoordinator+TopBar.swift`) derives `preMountSlot` for
  the frame before the view mounts: runtime ready and a `.task` selection, `loading` with the listing's title for the
  conversation's first member (the task itself for a workflow execution child,
  `TaskDetailVM.isWorkflowExecutionChild`), `loading(nil)` while the listing is unread, `nil` (caption) for a task the
  read listing lacks; it is refreshed from the selection, listing, titles, readiness and runtime sinks and written
  only on change. The loading body is the loaded layout with the known title drawn exactly as the loaded title (or a
  190 by 14 block), a 114 by 22 badge pill (8 + 10 spinner + 5 + about 83 for "Running 04:12" + 8, the
  `task/running-stop` template badge), the 16 point busy slot and a 170 by 10 meta block that is absent when the window is narrow.
  The title moves horizontally when the loaded bar replaces it (the principal is centred and intrinsically sized;
  accepted by the owner), never in font, size or vertical position. Embedded and group chromes keep
  `TaskLoadingSkeleton`'s in-content header. A pruned id whose surviving conversation the VM resolves shows the
  caption for the pre-mount frame, then the loaded bar.
  **Group subject.** `TaskTopBarHolder` writers are keyed by `TopBarSubject` (`.task(conversation)` or `.group(name)`); the coordinator sets the shown subject from the selection (`shownTopBarSubject()`), and `activate`/`retry` compare subjects. A standalone group's `ParallelVM` (`publishesTopBar`, true only from `buildParallelView`) publishes `GroupTopBarContent` (title, `TaskBadgeModel.group` over `ParallelStatusCounts`, the enforcement sentence or the fallback, nil when empty) through `ParallelRouting`, loading content first, then activates its tag; the holder shows it in `shownGroup`. `TopBarPrincipalLayout.solve(metaMayTruncate: false, titleFloor: 160)` makes a group's meta whole or dropped; its cap is `GroupTopBarBudget.cap(detailWidth:)` (the detail column's width from `TopBarLayoutState.detailWidth`, minus both buttons' fixed widths, reserved even while Cancel all is hidden, minus the bar's margins). View prompt and Cancel all use `TopBarButtonStyle` (ghost, danger); Cancel all confirms with `Cancel` and `Cancel all`. The group content header, enforcement pills and claim strip are gone.
  **Page subject.** `TopBarSubject.pendingLaunches` carries `PageTopBarContent` (a title and one `TaskBadgeModel`) through
  `PendingLaunchesTopBarRouting` (a separate `@Mockable` dependency of `PendingLaunchesVM`, held weakly) into
  `TaskTopBarHolder.shownPage`. The principal draws it as the title (14/20 semibold, one line) plus the base-tone "Pending launch" badge
  (`TaskBadgeModel.pendingLaunch`, HarflowDesign `83d820f`). The title is "Pending launches" for every inventory state and "Pending launch"
  for any detail state, except a qualified detail (and a Stop outcome card built from qualified metadata), which shows the launch's own
  trimmed, non-blank `title` (`PendingLaunchDetailPresentation.topBarTitle`; inventory row metadata is never promoted). The VM publishes
  from one place (`publishTopBar()`, called wherever the detail or selection changes) only when the content changes, activates in
  `didAppear` and clears in `didDisappear`. Before it publishes, the shell hands the principal the page shape (`fallbackPage`, only while
  the page is mounted), so the bar draws the same layout at once; `contextTitle` is only the principal's fallback text for other
  selections.
- **Standalone state treatments.** Snapshot-derived `TaskStateTreatment` cases require status-matching snapshot evidence
  and suppress those treatments for taken-over tasks. Only running + owner `dead` claims capture
  loss; `undecidable` keeps uncertainty. Completed without an exit is reconstructed; failed
  without an exit also requires an incomplete log. The native feed receives an optional value
  (included in model equality): notices before activity, banners after activity and the live
  tail, with stable per-task identity and latest action callbacks. Other mounts pass `nil`.
  Stop uses the existing confirmation; Refresh reads the member captured at invocation; Open
  Events uses ordinary pane selection. The disabled Continue is presentation only. Stopping is
  queried from the shared action repository on mount/invalidation, gated again on matching current
  Running/alive-owner evidence. It keeps the Running badge, adds the leading info notice and
  disables the transcript Stopping… action without touching the draft or send behavior. VM
  disappearance does not clear the repository request. Settling uses a separate observable
  current-member/read-generation/local-scope qualification; never reuse the retained Changes
  settling flag. Clear it at read start, invalid frame/scope/epoch, teardown and cadence cap.
  Require mounted activity lease and current no-failure log state, not caught-up/drained history.
  Preserve reconstructed-outcome priority. Status-unavailable overrides all snapshot treatments:
  derive unread/available/unavailable from the latest admitted current-member read outcome, not the
  retained snapshot. Missing/evicted is unread without an error notice but grants no action authority.
  Compare all three states on invalidation; actual status-dependent handlers and confirmations must
  synchronously revalidate the current full ID and payload. Equivalent successful reads restore
  authority. Lock the unavailable composer while retaining its draft, and keep independent pane,
  sidebar and caller-approval authority separate. Standalone Continue uses shared attempt ownership. Offer it only after the same fresh handshake
  qualifies Continue and successors and current matching status has an observed exit. Submitted
  launches outlive VM teardown. Keep owner lookup separate from support-read success; a failed
  probe must not hide uncertainty. Preserve drafts while locked, reread raw runtime/owner/status in
  every action and retained confirmation, and bind row callbacks to the rendered full target ID.
  Check never launches; empty/incomplete reads never prove no pending task exists. Accepted is
  acknowledgement only. Verify real predecessor ancestry, not sorted conversation-member position,
  before treating a later task as the acknowledged member's descendant. Caller approvals retain
  independent authority. Generic refusal text does not interpret unqualified chain-stop diagnostics.
- **Legacy pinned approval fallback** (`CallerApprovalPanel(pinsDecisionControls: true)`, `CallerApprovalPinnedLayout`,
  `WorkflowSelectedPaneSizing`). While any request is visually pending (`CallerApprovalCardModel.awaitingDecision`, from
  `CallerApprovalRequest.isVisuallyPending`: every disposition outside decided, expired, system_rejected, invalidated,
  cancelled and unsupported with no recorded decision, so reserved, sending and unknown-state requests count, and so does a
  blocked or not-current card), the inspector column's approval card takes its natural height first: the feed yields, down
  to the step-count line, then the goal/caption region yields (`topRegionHeight(approvalDemand:)` never exceeds today's
  allocation and is cut only by what the card and the column chrome leave), and a card taller than the column minus chrome
  scrolls inside its region. Only the cards awaiting a decision and the bars count towards that demand
  (`CallerApprovalDemand.natural`); settled, expired and delivery-unknown rows and "Load more" scroll below inside the region
  and never push the feed or the goal region out. The 45% share cap and the feed's 80 pt floor apply only while nothing is
  visually pending; when the request settles the demand returns to 0 and both come back. "Approve once" and "Reject" of every
  pending request leave the card for pinned bars under the scroll view. One bar stays fixed. When several cards are visually
  pending or several bars are present, each bar names its request with one line (tool and command, truncated in the middle,
  full text as help and accessibility label). When stacked bars exceed the room, the stack scrolls, capped so the card
  viewport keeps 80 pt (or the awaiting cards' own height if smaller) but never below the tallest single bar.
  The panel reports `CallerApprovalDemand` through
  `CallerApprovalDemandKey`, measured from its content and never from its allocation, so region, column and pane do not feed
  back into each other. The default panel (task detail, run sidebar) is unchanged, including when it starts polling; only the
  pinned panel carries a zero-size leaf so its polling task starts while it shows nothing.
- **Selected task approvals** use the native activity document. The header and exact adjacent composer
  stay fixed. Each card expands its details and decision controls together in that document's scroll
  area. Pending messages follow the rest of the task content and use its existing Cancel authority.
  The composer edge is clear at the end and near focused or actionable controls.
  `EnvironmentValues.callerApprovalUseCaseOverride` is the fixture seam for approval use cases.
  Hosted proof lives in `WorkflowRunSidebarHostedTests+Approval.swift`.
  Regular root steering has one body scroll for status, steering history, bubbles, inline request
  disclosures and Dismiss. Header and composer stay fixed. `WorkflowRootApprovalScope` qualifies
  direct worker requests using the selected run's issued membership before detail and response
  admission. An ordinary orchestrator-task approval remains exact-task scoped. The default Run
  pane suspends its run approval reader while the visible root surface owns it. The retained
  native feed renders task activity and task cards before steering history, run cards and controls,
  then pending replies. Exact task and run controllers belong to the selected sidebar, including
  when its fallback panel renders the same authority. Native responses, reveals and focus
  acknowledgements use exact scope and request identity. Root hosted geometry and action checks
  live in `WorkflowSteeringFallbackHostedTests.swift` and `WorkflowSteeringFallbackRetainedHostedTests.swift`.
- **Conversations.** A follow-up sent to a finished task continues the same
  conversation, never a new sidebar row: `Lineage.conversations(_:)`/`conversationSections(_:matches:)`
  (`MonitorCore/Conversation.swift`) group tasks by `parent_task_id` (a resume chain — distinct from
  `spawned_by`, "who called `start_task`") into a `Conversation`/`ConversationNode` tree, built and
  guarded the same way `TaskNode`/`Lineage.sections(_:matches:)` are (shared guide computation via
  `TreeGuides`) — Parallel groups stay on the task-level `Lineage.sections(_:).parallel`, unaffected.
  `SidebarVM`'s rows, collapse set and reveal all key off the conversation id (its first, earliest
  member); any member id a selection carries (a URL, notification, breadcrumb, or Parallel "open
  task") is normalised to that id via `Lineage.conversationID(of:in:)` before it reaches the row
  binding or the reveal/ancestor walk. `TaskDetailVM` resolves the whole conversation from whatever
  member id it was built with (`TaskDetailUseCase.conversationMembers(of:)`), holds one
  `EventStreamRepository` lease per member (Parallel's own pattern), and every derived property
  reflects the **current** (newest) member except title/breadcrumbs/lineage, which come from the
  **first**. The Timeline concatenates each member's own paired events
  (`MonitorCore.ConversationTimeline.rows(members:)` — pairing stays scoped per member, since call
  ids and `seq` both restart per task) with a turn separator ahead of every follow-up; a row's `live`
  flag is per-turn, so an unresolved tool call in an older, already-terminal turn never shows a
  spinner even while the newest turn runs. The summary's "Files edited" merges each
  member's `observationFrames[_].summary` projection, and the VM derives availability from those
  frames, rather than reading one task's stream. Every action (send/cancel/take over/copy resume command/continue)
  targets the conversation's current member (`TaskDetailVM.currentTaskID`), never the VM's own fixed
  `taskID`. Continue (`submitMessage`'s resume branch) no longer navigates on success — the
  conversation stays selected, and the new turn appears once `tasksPublisher` picks up the new member
  — so `TaskActionRepository.resume`'s `onResumed` closure is a no-op from this call site now.
  **Cancel scope honesty:** the cancel confirmation
  (`TaskDetailVM+Actions.swift`'s `didTapCancel()`) describes the REAL scope of cancelling the
  current task — `TaskDetailUseCase.cancelScope(of:)` (`MonitorCore.Lineage.cancelScope(of:in:)`,
  which matches `tasks.py`'s cascade exactly: `spawned_by` descendants plus any task whose
  `root_task_id` names it) — and names any still-running child an EARLIER turn started that this
  scope does not reach ("Still running from earlier turns (not cancelled by this): …"), computed by
  `allConversationChildren()` (children of every member) filtered against that scope.
  **Retention while open:** `TaskDetailVM`
  remembers `lastKnownMemberIDsOldestFirst` from every successful direct resolution; when its own
  `taskID` stops resolving (its record was pruned), it retries through the oldest still-present
  remembered member instead of reporting the conversation gone. `SidebarVM` keeps the analogous
  `lastKnownSiblingsByMember` map (`SidebarVM+Retention.swift`) — a plain `[memberID: Set<memberID>]`
  snapshot of each conversation's membership, not a persistent union-find — so `normalized(_:)` can
  resolve a since-pruned id through a surviving sibling, `recompute()` re-normalises the CURRENT
  selection every pass (so the highlighted row follows a conversation whose id just shifted with no
  new selection event), and `migrateCollapsedIDsForRetention()` carries a collapsed entry from an
  old id to its conversation's new one.
- Parallel keeps complete group membership for summaries and actions, but acquires activity leases
  only for members of viewport-intersecting conversations; do not prefetch neighboring columns.
  Lanes are 360 points wide at minimum (`ParallelLayout.minimumColumnWidth`, HarflowDesign `2934681`) with a
  1 point separator between lanes and none after the last (HarflowDesign `2153ab1`, `gap: 1px`;
  `ParallelLayout.columnWidth(memberCount:availableWidth:chrome:)` subtracts `count - 1` separators for `.lane` and `count` for
  `.inspector`, whose single Graph column keeps its divider; the lane row's document is `count * stride - 1`, which
  `ParallelScrollObserver.documentTrim` tells the observer), so a minimum-size window shows two whole lanes plus a 14 point peek:
  the detail column is 736 points (it starts at the sidebar's 264 point column edge), and the peek lane is intersecting, hence
  resident and leased (every member of each visible conversation holds a lease). AppKit's safe area for the floating sidebar ends at
  the panel's visible edge, 272 points, 8 points past the column edge, which left a 728 point viewport and a 6 point peek. While the
  sidebar is expanded the lane row takes that margin back (`parallelLeadingRecovery()`, used by `ParallelView`'s row and
  `ParallelLoadingSkeleton`): a zero-width leading `safeAreaInset` with a spacing of minus `ParallelLayout.floatingSidebarMargin` (8),
  measured in the production shell to turn the system inset 272 into 264 (`safeAreaPadding` clamps a negative value and
  `ignoresSafeArea` drops the inset). The scroll view's `contentInsets.left` and the width the columns divide are then both
  264-relative, and `ParallelScrollObservationView` keeps reading the applied inset. The state is the shell's own `NavigationSplitView`
  column visibility, written to the `isFloatingSidebarExpanded` environment value on the detail column (never inferred from a measured
  inset): collapsed, the rail is a separate 57 point column, the spacing is zero and nothing changes. During the sidebar's show/hide
  transition the 8 point step is accepted. The recovery covers the non-empty lane row only (an empty group's text keeps the system safe area). The workflow run/editor activity row
  (`WorkflowActivityColumns`, `.lane` chrome through the non-inspector `ParallelVM`) gets the chrome-aware widths, no trailing separator and
  the labels, but no leading recovery: it keeps the 272 point start, a 728 point viewport and a 6 point peek at 1000 x 620. `ParallelColumnModel.chrome` (`.lane`, set from the VM role) selects the v2 lane surface (`--bg`, no status
  strip, `--border` separators, head/body/foot frames); the Graph inspector's VM sets `.inspector`, and
  `WorkflowSelectedActivityView` forces it, so the inspector draws the page-background surface (`--bg`, as `.hd-pane`) with no status strip and keeps the system `Divider`; the enclosing `WorkflowSelectedSidebar` uses the same surface.
  When KEYBOARD focus (Tab, Shift-Tab; the first-responder change happens inside a key-down event) ENTERS a
  different lane, `ParallelScrollObservationView` cancels pending horizontal restoration and scrolls to show the whole
  lane plus its separator and 1 point of the neighbouring lane in the scroll direction, so that neighbour intersects the
  viewport, becomes resident and the next Tab or Shift-Tab can continue. Pointer focus never scrolls the row, a lane
  already shown that way does not move it, and a reveal that finds the row's layout not ready is kept and applied when
  the document's frame next changes. Residency stays geometry-driven.
  A group whose enforcement sentence does not fit at the principal's width draws `TopBarMetaDot` in its place (the layout's
  `.dot` role: a 16 x 16 focusable target around a 6 point dot, given width only while the meta is dropped; the title yields its
  slot): the dot's accessibility label is the sentence (the dropped meta's own element is hidden, so it is exposed once), a popover
  with the sentence appears on hover or focus without taking key focus, and Escape dismisses it until hover and focus have both left.
  There is no `.help`, and no dot while loading or for an empty group.
  The standalone group and workflow Parallel view share the measured horizontal viewport surface. A horizontal lane row measures
  its offset and viewport inside its scroll view's content insets (the detail column's safe area under a floating sidebar, less its
  recovered 8 point margin), so offset 0 is lane 1 at the sidebar's column edge and a changed inset keeps the logical position
  (`ParallelViewport+Horizontal.swift`).
  A settled lane draws one end row in the feed tail (`ActivityFeedTailPresentation.Standard.settled`, built by
  `ParallelLaneStatus.settledLine` from the lane status), after the pinned bubbles and the outcome, and no result card
  (the inspector keeps `resultCallout`). View prompt: `ParallelVM+Request.swift` reads a resident lane's first member's stored
  request through `ParallelUseCase.readRequest` only while View prompt is on and that member is leased, once per lease generation
  and only from `.notRequested`; the state is held per prompt task, applied in `publishColumns` and dropped with its lease; the
  lane draws it with `StoredRequestView(initiallyExpanded: true)` above the history boundary, pinned and capped at 40 percent
  of the lane body. The announced-outcome memory (`ParallelOutcomeMemory`) belongs to the VM and survives `didDisappear`.
  The Graph selected-node inspector instead renders one width-fitting conversation at a time; its
  explicit selector determines residency while its measured width is positive. Zero width or hiding
  releases its leases. Keep selection and visited reading state across switches and suspension; new
  arrivals and reordering preserve a valid manual selection. Lazy view appearance is not visibility evidence. Never-visited conversations keep lightweight descriptors.
  Leaving the viewport releases only this VM's leases and subscriptions and stops activity updates,
  while retaining the visited conversation's loaded presentation, history boundaries, scroll anchor,
  disclosure and live-follow state until removal or full teardown. Reentry displays the snapshot
  immediately and refreshes it in the background. Memory grows with visited conversations and
  requested history; only active lease/update work is bounded by the visible viewport. Teardown
  clears retained snapshots and all remaining work. Build immutable presentation values off the main
  actor and publish only complete values that changed.
- Task-detail and both Parallel activity surfaces share automatic older-history pagination.
  Initialize at latest activity; load near the oldest visible edge only after positioning settles.
  Reveal retained rows in batches of 100 before reading another bounded event page. Only visible
  Parallel columns initiate pagination and hold activity leases. Preserve logical reading anchors
  through prepends and regrouping, and keep live-follow paused while reading or restoring.
  Bound automatic short-feed filling so collapsed groups cannot drain history on mount; renewed
  upward scrolling or disclosure interaction permits more. Monitor scroll intent only for visible feeds.
  Page loading ends after the corresponding item snapshot commits, never before background folding.
  **Structural fallback.** When a structural reload removes the captured reading row, `ActivityFeedNativeReading.structuralFallback`
  picks, in order, the first visible surviving row (held at its old on-screen offset), the first visible surviving tail or
  approval, then the nearest preceding surviving row (else the nearest following one) with its offset recomputed; the
  preceding row applies only when nothing visible survives, such as a removed entry taller than the viewport. The scope is
  the removed-anchor fallback: when `transferRegroupedState` hands the persisted anchor to a replacement that shares
  members with the old row, the persisted-anchor branch of `structuralReading` pins that replacement (the logical anchor)
  before the fallback runs, and that is unchanged. The tail insert keeps its own `survivingReading`.
- `.id(name)` for `buildParallelView(name:)`'s per-group VM reset is applied at that call site,
  wrapping the whole `ParallelView(vm)` value — never inside `ParallelView.body`. `ParallelView` owns
  `@State var viewModel: VM`, and that state is tied to the view's own identity as seen by its
  *caller*; an `.id()` inside `body` only re-identifies that body's descendants, never the enclosing
  `@State`.
  Any future coordinator-built VM keyed by an identifier must follow the same placement.
- `.id(id)` for `buildTaskDetailView(id:)`'s per-task VM reset follows the exact same rule as
  `buildParallelView(name:)` above: applied at the coordinator call site, wrapping the whole
  `TaskDetailView(vm)` value — never inside `TaskDetailView.body`.
- TaskDetail's summary model replaced the git-backed
  Changes tab outright — no git guard and no git poll. The standalone Changes tab instead presents the engine's stored
  `task-changes.v1` listing (`TaskDetail/Changes/`, `TaskDetailVM+Changes.swift`), and `TaskDetailVM` takes an explicit
  `scheduler: Scheduling` at every construction site, used only for the bounded settling cadence below.
  **Changes reads.** Only the standalone chrome reads, and only between `didAppear` and `didDisappear`. Demand is the
  pane being open (reported by the view through `setPaneOpen`), or a settling condition (a terminal status whose
  `logState` is `.settling`, or the last applied result being `pending/capture_settling`), which works with the pane
  closed. A read starts only with demand, once per epoch (the member, a shown-status transition, a changed member set, Retry); transitions
  without demand only mark the result stale, and reopening the pane does not re-read. Every read gets a new generation;
  the repository's `@Sendable` fence reads it from a lock (`TaskChangesFence`), and the main actor checks it again before
  applying. The presentation is built off the main actor by the pure `TaskChangesPresentationBuilder` and applied only
  when it differs; the tab count (`changesTabCount`) is a separately observed field drawn only from an applied result.
  The cadence (5 s after the first settling result, then 15 s, scheduled from the applied result so reads never overlap,
  capped at 5 minutes of continuous settling, then "Check again") only repeats a presentation read. A runtime change that
  supersedes a read is read once more, and the "does not support Changes" state offers Retry instead of clearing on its
  own. Diff and file text never reach logs, descriptions or persistence. `TaskChangesDisplayText.escaped` spells out
  invalid bytes, controls, bidi controls, `Cf` characters and backslashes in every path, name and provenance value.
  **Changes text and turns.** Rows with a selector are buttons (`didSelectChangesRow`); a row no selector can address is dimmed
  and disabled. A selected row's patch (`TaskDetailVM+ChangesText.swift`) is bound to (member task id, listing revision,
  patch generation, selector) and applies only while all four match; a turn change, a replaced listing (changed row facts),
  `didDisappear` and `resetForMissingTask` invalidate it. Rows whose content is not `available` or `truncated` select without
  reading and show their label. The selection (member task id plus the row's `TaskChangesSelector`, never text) is
  remembered in `TaskPaneStateStore` and handed back through `restoreChangesSelection`; it is matched against the loaded
  listing of its member and dropped silently when the row is absent, and a note or loading listing neither confirms nor drops
  it. `UnifiedDiffLines.classify` is hunk-aware: outside a hunk lines are meta, inside the first character decides, and a line
  that fits neither starts the next section. `changes_entry_not_found` and `changes_cursor_expired` drop the selection, read the
  listing again and show "This diff couldn't be read" with Reload changes; a client-bound or other failure offers Retry. The
  turn picker (several members only) lists newest first, defaults to the current member and resets to it when a new member
  appears or the picked one is pruned; "Turn N of M" is index-based, so it renumbers after pruning. Every applied listing
  carries a fingerprint (per row status, counts, content and selector; per repository base, head, observation time and state;
  per scope state and row count): a changed fingerprint replaces the listing and invalidates the patch, an identical one keeps
  it. The diff is one read-only, selectable TextKit 1 text view (`NSViewRepresentable`) over an `NSAttributedString` built off the
  main actor from the classified lines (`TaskChangesDiffText`); only the lines in view are laid out and drawn, with full-width
  fills for added, removed and hunk lines, a capped height with its own scrolling and sideways scrolling instead of wrapping.
  Accessibility: the text view is labelled "Diff of <path>" and added, removed and context lines start with `+`, `-` or a space in
  the text itself, so the convention is the line prefix. Lines split on LF and classify on the first Unicode scalar; a trailing CR is
  dropped from each line and "Lines end in CRLF" is noted once beside the header. Bidi controls, other `Cf` characters,
  C1 controls, DEL and C0 controls except tab are drawn escaped (`TaskChangesDisplayText.diffSafe`); other text is unchanged.
  Diff equality compares an identity hashed from the patch bytes, never the lines. A superseded patch read is repeated once while its
  fence is current. Only a "Reload changes" failure survives a dropped selection, and the replacement listing clears it. Diff types
  describe themselves without their text.
  `TaskDetailVM+Summary.swift` rebuilds `SummaryPaneModel` synchronously on every `recompute()`
  from the task's own reported fields (`TaskInfo.summary`/`notices`/`permissionDenials`/
  `enforcement`/`totalCostUSD`/`numTurns`/`raw["usage"]`) and the observed activity summaries — "Files edited"
  merges each conversation member's already-paired projection
  (`observationFrames[_].summary`), never git. `TaskDetailUseCase.eventsAvailability(for:)`/`eventsAvailabilityPublisher(for:)`
  (backed by `EventStreamRepository`) carry the tailer's `loading`/`available`/`unavailable` state
  so an empty edit list is never confused with "the log couldn't be read".
- Take over (`TaskDetailVM+Actions.swift`'s `didTapTakeover()`, `ParallelVM`'s `didTapTakeover(taskID:)`)
  is an entry in the standalone task overflow, and a plain button in Group, embedded and the Graph
  inspector's Parallel column. A Parallel lane has none: its head's Lane actions menu holds Open task only
  (`ParallelColumnModel.onTapTakeover` is `nil` for `.lane`). There is exactly one destination. The confirmation dialog says the
  session opens in Terminal.app; the actual hand-off (`ctl takeover` grant → hand-off files →
  `open -a Terminal`) lives entirely in `HfRepository.TakeoverServiceImpl`, which this package only
  calls through `TaskDetailUseCase.beginTakeover(taskID:)`/`ParallelUseCase.beginTakeover(taskID:)`.
- Standalone task Stop uses the coordinator-owned `.stopTask` sheet, shared by the overflow and
  transcript composer. Its request captures the current run and client-derived earlier-turn
  exclusions. Confirm consumes only the active request once, then checks the captured current
  member before cancelling. Dismissal, a different conversation, runtime loss or modal replacement
  clears the request. Native sheet modality owns Escape; the right-pane monitor must leave it
  alone. The composer offers Stop only on an eligible standalone task that is not taken over,
  independently of a message draft, and disables it while busy. Group, embedded and Parallel retain
  their legacy dialogs.
- `.define("MOCKING", .when(configuration: .debug))` on the main target; `.define("MOCKING")`
  (unconditional) on the test target.
- Tests use Swift Testing (`givenX_whenY_thenZ`, `// given / when / then`), Mockable-generated
  `Mock*` types, and `waitUntil` from `HfTestUtilities`. Re-stubbing the same Mockable member twice in
  one test is FIFO/unreliable — see `ParallelVMTests`'s `Box` note and
  `TaskDetailVMTests`'s `refreshSnapshotEffect` box for the fix.
- The M05 task-state matrix (`M05*StateMatrixHostedTests` under `Tests/.../Coordinator`) mounts each approved task state in the production shell with a real standalone `TaskDetailVM` through `M05MatrixRunner` and `TopBarIntegratedFixture`'s injected-harness initialiser, at 1280x800 and 1000x620 in both appearances. Add a state by adding its row to `M05StateTable` (checked against the literal design id list in `M05StateTableTests`) and a recipe in its suite. Scope every landmark that the sidebar, toolbar or badge could also show to its component subtree or an identifier, and build fixtures inside `build` so sizes never share state.
- Main-pane gates after readiness (`MainWindowGate` and `LoadingWorkError` are defined in HfRepository, `Support/MainWindowGate.swift`; only the `givesSidebarToSetupLine` extension is here): `MainWindowGate.classify(runtimeReady:listError:storeState:)` (pure, `nonisolated static`) maps the current work listing error to a contract-refused or capability-missing gate by an allowlist (both carry an optional refusal `code`, drawn as a Code row: nil for an unsupported contract version or an unsupported command) of `WireEnvelope.Detail` values; any other error is unclassified. `MainWindowCoordinator` holds `mainGate`, written on change from the listing and runtime sinks after `receive(on: main)`. `MainWindowNavigationView` shows `MainWindowGateView` when `mainGate` is set; the top bar title is "Harflow · Runtime setup" under every gate. `workIsAvailable` (`runtimeIsReady && mainGate == nil`) gates creation and navigation (`handle(path:)`, `select(_:)`, `openNewSession()`, the workflow runner); a gate arriving closes an open workflow runner; `SidebarViewModel.showsSetupGate` (seeded from a standing list error at init) drives the setup line, the New task and workflow buttons and the collapsed rail. `mainGate`, `workIsAvailable` and `showsSetupGate` are protocol requirements, not extension members: the views are generic over their view model or coordinator, so an extension-only member would dispatch statically to its default. `loadingWorkError` is a `LoadingWorkError` (`message`, `code?`): the first-listing gate prints the refusal's sentence and puts its code on a Code row, unless an engine reason accompanies it. The store gate `storeUnusable(StoreAttention)` is keyed off `StoreRecoveryState` (`@GlobalEnvironment(\.stateRecoveryRepository)` on the coordinator, with an optional init override, subscribed after `receive(on: main)`), not the listing error, and wins over the contract cases: `.incompatible(refusal)` through `StoreAttention.from(refusal:)` and `.inspected(incompatible or interrupted)` through `StoreAttention.from(inspection:)` raise it; `.idle`, `.inspecting`, `.confirming`, `.recovering`, `.completed`, `.failed` and a ready or missing inspection do not. Its view is `RuntimeGateView` with the engine sentence as body, State root and Reason (or Code) rows, no status and `actionOpensSettings` (a `SettingsLink`, "Open Settings"). It does not give the sidebar to the setup line (`MainWindowGate.givesSidebarToSetupLine` is false, and `MainWindowGate.owns` covers listing errors only), so the populated sidebar and its store link stay, as drawn; `workIsAvailable` is false under it. `SidebarViewModel.creationIsAvailable` (an extension over the `creationBlock` requirement, never overridden; `creationBlock` is derived from the same `classify` over the observed store state in `applyStoreRecovery`) disables the New task and Workflows rows (`SidebarNavigationEntry.isEnabled`, no selectable destination), the collapsed rail's two buttons, and guards `didSelect` (creation destinations), `didTapNewSession` and `didTapNewWorkflow`. `SidebarViewModel.creationBlock` (the requirement; `SidebarCreationBlock?`: runtime not ready is `.setup`; otherwise `storeBlocksCreation` is `.store`, which wins over a listing error that `showsSetupGate` claims, as `MainWindowGate.classify` does for the main pane; otherwise `showsSetupGate` is `.setup`; else nil. The preview mock follows the same order with `forcesCreationBlocked`) is threaded into `SidebarNavigationEntry.unavailableReason` (`isEnabled` is a computed property over it, not a stored field, and the reason is part of the entry's equality): a dimmed row announces the value "Unavailable" and the reason as its hint, and the collapsed rail's two creation buttons carry the same hint but no value, because `.disabled` already reads "dimmed". Enabled rows have neither. The refresh note (`SidebarRefreshNote`, Sidebar/) is the sidebar's counterpart for a failure that no gate owns: `SidebarRefreshNote.shows(hasListed:listError:)` (pure, `nonisolated static`) is true only after the first listing and for an error that `SidebarRefreshNote.isOwnedElsewhere` does not claim (a managed-runtime error, a state-recovery refusal or a `MainWindowGate.owns` error). Before the first listing the first-listing gate in the main pane owns the failure and `listErrorMessage` forwards the raw line as before; after it, `SidebarVM.refreshListErrorPresentation()` (run from the list-error and has-listed sinks, after `receive(on: main)`) writes `showsRefreshNote` on change and keeps `listErrorMessage` nil, because the full message lives in the title bar dot's help text. `showsRefreshNote` and `didTapRetryRefresh()` are `SidebarViewModel` requirements and `retryLoadingWork()` is a `SidebarRouting` requirement (the coordinator already implements it). The unified list draws `.refreshFailed` (id `diagnostic:refresh-failed`, `SidebarRefreshNoteRow`) right after the navigation rows and before Running; the legacy fixture roles never draw it. A Bool written on change keeps unchanged polls from republishing. The VoiceOver announcement is posted by `SidebarVM.announce` only when the note goes from hidden to shown, never from the row (an outline row is measured off-window and re-hosted on reuse). Held task link: `heldTaskLink` (a `MainWindowNavigationCoordinator` requirement, default nil) is written by `MainWindowCoordinator.handle(path:)` for a `.task` destination while `!runtimeIsReady`, after the selection write; the latest link wins. It clears when the runtime becomes ready (the selection stays on the task, so the detail opens as the gate lifts) and when the selection moves to anything else (`selection`'s `didSet`); a failed setup keeps it for the retry, and an id the listing lacks gets the ordinary task-not-found state. `RuntimeSetupWelcomeView.statusText(for:holdsTaskLink:)` (pure, `nonisolated static`) adds the status line "After setup, Harflow opens the task you linked to." only where the status is otherwise empty (checking, installation required and update required). Update failed: `SidebarSetupGate.applies` (pure, `nonisolated static`) keeps the sidebar's setup line for `.updateFailed` while nothing has been listed (`!hasListed`), and shows the populated body once something has been listed; `SidebarVM.creationIsAvailable` also requires a ready runtime, so creation stays blocked. Under the 0.0.14 pin nothing is listed before a failed update, so only the setup-line branch is reachable (`docs/migration-receipts/M11.md`).

- **Resource slots focus return.** When a return will be attempted and the recorded window does not already hold focus, Back resigns the departing keyboard focus to the window, wherever it is and including focus held by a control the transition removes (such as the toolbar Back item), before it authorizes the focus return (`ResourceSlotsReadingState.authorizeFocusReturn`), so that focus is never mistaken for a user choice; ending field-editor or marked-text (IME) editing applies to any departing focused text field, not only one in the detail being left; a responder that refuses to resign, or an explicit responder, is captured as before.
