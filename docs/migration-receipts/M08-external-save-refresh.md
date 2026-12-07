# M08 — External saved-workflow observation

Date: 2026-12-07. Base: `3bffa743f20c3e5a4951b49b1fc9461c636bb58f`.
Scope: the open saved workflow editor for
[Mac #53](https://github.com/Harflow-Dev/HarflowMac/issues/53).
This does not accept M08, M12, Rust integration or the complete issue.

## Behavior

The existing editor catalog poll previously refreshed the catalog without
reconciling the open definition. It now adopts a complete, publicly validated
newer revision of the same workflow when the editor is clean. Dirty drafts,
replacement, deletion, revision regression, same-revision divergence and
malformed records preserve the current definition and baseline with the existing
conflict/reload presentation.

The loaded baseline and each catalog request retain runtime/root observation
and epoch. Selection, edit/undo, draft/load identity, teardown, busy operations
and late save completions fence suspended work. A known-stale loaded context
also disables Save. This does not redesign the existing in-flight save transport.
Clean adoption resets stale undo state and retains still-valid graph selection.
No timer, engine API, private persistence reader or runtime pin was added.

Presentation reuses approved HarflowDesign
`b710856a31702e46e3b8f3a54be19f3cb7c422dc`,
`v2/scripts/states-workflow-gaps.js`, `workflow-editor/conflict` and
`workflow-editor/conflict-unreadable`.

## Verification

- The two initial guarded regressions failed against the unchanged implementation:
  a clean editor remained on revision 1 after observing revision 2, and a dirty
  editor did not report a conflict.
- Final selected model checks passed: 135 test definitions in eight isolated
  suites, including external-save, conflict, draft, discard, undo, catalog,
  library and general workflow regressions. Parameter cases are not additional
  logical test definitions. This is a focused subset, not a full package gate.
- All eight other package gates passed: 2,518 test definitions. The app-shell
  package's first build was stopped after the runner's process-exit probe timed
  out; the retained retry passed with two build jobs and unchanged guard rules.
- The native Release build and local signature verification passed.
- Python runner/profile/CI checks passed: 895 tests.
- Pinned SwiftFormat 0.60.1, SwiftLint 0.63.2 and the legacy/private-reference
  and whitespace guards passed. Final independent source review closed after
  three rounds with no actionable findings.

Native hosted verification stopped during preflight with
`APPKIT_ACTIVATION active=false key=false`. No hosted UI tests executed.
The registered clean-canvas and dirty-conflict accessibility regressions remain
to run on an available desktop. The full MainWindowFeature gate is not green.
Headless managed-runtime smoke evidence is recorded separately below.

Raw commands, manifests and logs are retained outside the repository under
`.claude-work/mac/mac53-20261207/` in the shared workspace.

## Headless smoke

A fresh private HOME was seeded by the current production
`ManagedRuntimeInstaller` using verified local 0.0.14 artifacts. Reuse required
zero acquisitions. A uniquely identified app copy had URL types removed and
notifications/window opening disabled; the installed app was not launched or
stopped by the check.

The copy remained alive for 45 seconds. Eight `task-list-page` attempts were
sampled across startup and a later poll around 32 seconds, with transport/decode
metrics retained. No matching preferences changed, and no captured descendant
identity remained after the owned app exited. Process sampling proves attempts,
not individual successful replies or native pixels. The first observer attempt
was inconclusive because it matched the shell launcher name rather than its
verified Python exec form; both attempts are retained. This does not pass the
blocked native editor checks or the complete MainWindowFeature gate.

## Limits

The owner's installed-build observation did not identify an exact app version,
operation, runtime/root or view. This fixes a reproduced current-source editor
gap; it does not establish that every possible stale-view report is resolved.
The dedicated library already polls independently. Production Python external
CLI-to-native and later Rust workflow observation still need integration
acceptance. No installed app, user state, provider, push, release or issue closure
is authorized by this receipt.
