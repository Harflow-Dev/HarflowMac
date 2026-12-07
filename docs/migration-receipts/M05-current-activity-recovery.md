# M05 — Running current activity recovery

Date: 2026-12-07. Base: `2f2af87d9b74fb549bb737a16b1a4dac70fc780a`.
Scope: [Mac #52](https://github.com/Harflow-Dev/HarflowMac/issues/52).
This receipt does not accept M05, M12, Rust integration or the complete issue.

## Behavior

Task detail and Parallel request the existing scoped window rebase once when a
freshly running current member reaches capacity. Deferred admission rechecks
selection, lease, lifecycle, epoch and source scope. A task/session/source latch
survives failed window replacements; a newer healthy drained replacement retires
it. Loading is a separate presentation flag. Refusal or replacement failure keeps
manual recovery, and late callbacks cannot revive a departed selection.

Source adoption, ordinary retry-read failures and terminal members remain manual.
Parallel accepts only the recovered current member and preserves older-member
reading history and explicit adoption gates. No engine contract, runtime pin,
private persistence reader or new screen layout was added.

Presentation reuses owner-approved HarflowDesign
`227da87ade53fd30af7a3e28776258c1bd72c72c`,
`v2/docs/d2b-observation-proposal.md`, `v2/scripts/screens-d2b-proposal.js`,
`v2/scripts/d2b-proposal.js` and `v2/styles/d2b-proposal.css`, the existing
loading, capacity and error surfaces. Issue #52 supplies the behavior request.

## Verification

The initial two regressions failed against the unchanged implementation: neither
mounted running surface requested its scoped recovery. The remaining 427 selected
TaskDetail/Parallel definitions passed in that RED run. The first subsequent build
was invalidated by a source edit during compilation and provides no test evidence.

An intermediate guarded model run built successfully. TaskDetail (274 definitions),
Workflow (70) and WorkflowExternalSave (6) passed; Parallel failed one regression:
after recovering the current member, an older unrevealed member lost its manual
source-adoption notice and action, because `needsAdoption` considered only the
revealed members held in `completedInputs`.

The fix classifies pending source changes over the complete conversation
membership. A blocked member anywhere disables the adoption action, matching
`adoptObservationWindow`; a hidden member raises the notice only for a pending
source change, never for capacity; scope comparison and capacity classification
keep using displayed members. A manual replacement completes only once displayed
members are settled and no hidden member still has a pending source change, so the
notice cannot return after a single press. Unit tests cover hidden adoption,
blocked adoption, hidden capacity, and replacement completion with pending,
missing and loading hidden frames. The failing regression's assertions are
unchanged. A test fixture helper was split to satisfy the five-parameter lint rule.

Final verification on the frozen source: focused TaskDetail (274), Parallel (168,
then 170 after the last test additions), Workflow (70) and WorkflowExternalSave (6)
passed, including the former regression. The app-shell Harflow package passed in
aggregate mode (126 tests). The seven other package gates and 895 Python
runner/profile/CI checks passed against the #52 work before this fix. They were not rerun,
because the fix touches only MainWindowFeature. Pinned SwiftFormat 0.60.1 lint, strict
SwiftLint 0.63.2, legacy-name, private-reference and whitespace guards are clean.
The Release app build succeeded. A bounded isolated headless smoke ran a signed
copy with a fresh bundle identity against a runtime pre-seeded through
`ManagedRuntimeInstaller` under a scratch HOME. The app stayed alive for 45
seconds and eight public `task-list-page` read attempts were sampled; process
samples prove attempts, not replies. No preferences drift and no remaining child
identities were observed. Focused model evidence is not the complete
MainWindowFeature package gate. Native hosted UI acceptance remains open; the
earlier desktop preflight reported `APPKIT_ACTIVATION active=false key=false`
and executed zero hosted tests.

Source review: three earlier rounds found nothing actionable. A fourth,
owner-authorized round on the fix found one major issue: replacement could
complete while a hidden source change was still pending. That issue is fixed,
and the reviewers approved in the following round.

Raw commands and logs are retained outside this repository under
`.claude-work/mac/mac52-20261207/` in the shared workspace.
