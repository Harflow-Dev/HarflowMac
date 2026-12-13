# Development

Build with Xcode 26.6 on macOS 26 or later. Open `macos/Harflow.xcodeproj` directly (there is no wrapper workspace) and select the shared HarflowHost scheme. The thin HarflowHost Xcode application target owns the sole entry point, packaging and signing; the Harflow SwiftPM library retains coordination/lifecycle code and its guarded tests. `macos/build-app.sh` produces `macos/build/Harflow.app` without installing or launching it.

Use [the terminology guide](terminology.md) for user-facing copy and compatibility mappings.

Validate formatting and lint with the same versions as CI: SwiftFormat 0.60.1 and SwiftLint 0.63.2. CI verifies their release archive hashes; use those versions locally:

```sh
swiftformat macos scripts/support --lint
swiftlint lint --strict
python3 scripts/check-legacy-names.py
python3 -m pytest tests/test_swift_package_runner.py tests/test_monitor_profile.py tests/ci
macos/build-app.sh
```

The build script delegates to the Xcode project in Release by default (`CONFIGURATION=debug` selects Debug), builds arm64 and applies only a local ad-hoc signature. Both configurations disable the separate debug dylib so the bundle retains one known executable. A native Xcode build automatically registers the generated app bundle with LaunchServices; it does not install the app or perform MCP/backend registration. Building does not authorize running the ordinary app against user state. Package resolution uses committed pins with automatic updates disabled; it does not authorize dependency installation or upgrades. SwiftPM package builds are library/test builds, not a second application packaging route.

To apply formatting, run `swiftformat macos scripts/support` separately.

Run Swift Testing through `scripts/test-swift-package.py`, which validates supported Testing Library 1902 (Xcode 26) and 2403 (Xcode 27) output and fails closed. MainWindowFeature uses `--mode suites` with `HARFLOW_NATIVE_SIDEBAR_BENCHMARK=1`; the other eight packages use `--mode aggregate` with `HARFLOW_NATIVE_BENCHMARK=1`. Do not run all package tests concurrently.

## Xcode project, schemes and test plan

`macos/Harflow.xcodeproj` is opened directly. Its navigator shows `HarflowHost` (the app target's folder), `Configuration`, and the `HfFeatures`, `HfCore` and `HfFoundation` group folders; each package under a group folder appears as a local package, so no `XCLocalSwiftPackageReference` is declared. The shared `HarflowHost` scheme builds the app and defaults to `macos/Configuration/Harflow-UnitTests.xctestplan`, which lists all nine package test targets and runs eight of them serially (`MainWindowFeatureTests` is disabled, see below). Its build entry has `buildForTesting` off, so running the plan does not build or register an app copy. Each package also has a shared scheme named after it that builds the package and runs its tests (Product > Test).

These Xcode entry points are a local convenience. MainWindowFeature holds every suite that the guarded runner hosts in its dedicated AppKit process (`HOSTED_SUITES` in `scripts/test-swift-package.py`); those suites need the runner's scratch HOME and AppKit host and must never run in Xcode's process against the real home folder. Xcode 26.6 does not honor per-suite skips (test plan `skippedTests` or scheme `SkippedTests`) for these Swift Testing targets, so the whole `MainWindowFeatureTests` target is disabled in the test plan and marked skipped in the MainWindowFeature scheme; the guarded runner (`--mode suites`) is the only route for that package. Do not re-enable it in Xcode, and never run individual MainWindowFeature tests from Xcode (test navigator, gutter diamonds) or with `xcodebuild -only-testing`: hosted suites would run under the real HOME. Use the guarded runner. The guarded runner stays the authority for CI and releases. Xcode 26 or later is required for the synchronized folders.

Adding a package: create it one level inside `HfFoundation`, `HfCore` or `HfFeatures` (never at a group root, or it is not discovered), add its shared scheme and its test target to the test plan, and add it to the CI loop in `.github/workflows/macos.yml`; `tests/ci/test_app_host.py` checks each of these.

Packages live in `macos/HfFoundation`, `macos/HfCore`, and `macos/HfFeatures`; the app-shell package is `macos/HfFeatures/Harflow`. Public dependency versions remain SwiftEnvironment 4.1.8, Mockable 0.6.2, and Dummyable 1.1.6. Ctl/setup/normalized event wire envelopes use explicit Harflow v1 contracts; persisted task/workflow storage migration is separate.

Never launch development builds against real user state. Use an isolated generated fixture and temporary HOME. Pre-seed that HOME through the production ManagedRuntimeInstaller with constructor-injected local acquisitions, then launch the ordinary app against the qualified managed generation. A bare fake harflow-ctl cannot satisfy completion receipt, native import, pip, and version-info qualification. See [managed runtime](managed-runtime.md) for pinned input maintenance. No environment variable or preference overrides production acquisition endpoints.

Managed runtime launchers are published by exclusively creating a UUID sibling in their destination directory, writing and setting mode 0700 through its descriptor, closing it, then renaming it over the destination. This keeps temporary writes inside the managed runtime under restrictive development profiles; Foundation's atomic-write option can fail in those profiles even when direct writes succeed. Failures before publication preserve the existing launcher and remove the owned sibling. This provides atomic replacement, without a crash-durability guarantee.

Do not assume `TMPDIR` redirects Foundation's per-user temporary directory on macOS.
Qualify actual write paths under the development profile. Workflow validation/save input
files honor the ctl client's explicit `TMPDIR`; an invalid explicit root refuses without
ambient fallback. A missing key retains the platform default. Inputs are private,
exclusively created and complete before their paths reach ctl. Workflow drafts stage
their private replacement beside the destination and rename only after write/close
success. These operations do not need a broader sandbox temp-directory allowance.

Temporary HOME does not by itself establish application-preference isolation. On the S02 macOS 26.6.2 host, Foundation resolved the scratch home but did not read the preseeded scratch preferences, including notification flags. Before launching a development app, verify the effective preference domain and notification settings as well as the managed engine root. Use a separate test bundle identity without URL schemes, and do not write owner preferences without explicit authorization. See the [S02 fixture evidence](migration-receipts/S02-fixture.md).

### Preference isolation

cfprefsd ignores `HOME` and `CFFIXED_USER_HOME`, so any launch that writes `UserDefaults.standard` writes into the real `~/Library/Preferences` whatever the harness sets. The app therefore decides its preference store once per process from its identity, in `PreferenceIsolation` (HfRepository). This is what is implemented:

- `dev.harflow.mac` uses `UserDefaults.standard`, unchanged.
- Every other bundle identifier, and a missing one, keeps its settings, the agent usage counts and the interaction notification ledger in an absolute-path suite at `<HOME>/Library/Application Support/<bundle id>/isolated-preferences.plist` (directory mode 0700), and `@AppStorage` is pointed at the same suite with `.defaultAppStorage` on each scene root. This covers Check builds (`dev.harflow.mac.check`), benchmark and fixture copies, test hosts and the XCTest runner. A Check build uses the new path for its settings from now on; its old `dev.harflow.mac.check.plist` values are not migrated and are not read.
- There is no environment switch. An isolated identity needs an absolute `HOME`; a missing or relative one, an uncreatable directory or an unopenable suite stops the app at startup rather than falling back to `.standard`.
- An isolated identity also adds `ApplePersistenceIgnoreState=YES` and `NSQuitAlwaysKeepsWindows=NO` to the argument domain, and clears the main and Settings windows' frame autosave name and every split view's autosave name. The clearing is applied when the window appears and again when it becomes key, resizes, moves or closes, so a reused Settings window stays cleared. The production identity is untouched.
- The isolated main window uses an AppKit sidebar split without an autosave name. SwiftUI’s `NavigationSplitView` assigns the AppKit split a scene-derived autosave name during construction, before the window clearing can prevent a write to standard preferences. The shipped identity still uses `NavigationSplitView`.
- Argument-domain values still win over the suite: launch with `-notifyOnFinish '<false/>'` (the XML form, which yields a Boolean; a plain `NO` yields a string that the Boolean read rejects).
- Views mounted directly in hosted tests (`RedesignHost` and the other host roots) set a scratch `.defaultAppStorage`; a test that needs a value passes its own.
- The guarded runner gives ordinary (non-hosted) test partitions a scratch `HOME`, `CFFIXED_USER_HOME` and `TMPDIR` under its output directory, as it does for the hosted ones, so a suite that builds the production modules (the app shell's module registry test) creates its isolated store there and not under the real `~/Library/Application Support`. The package build and test discovery still run with the real environment.

Running the tests outside the runner (plain `swift test`, or an Xcode test plan) uses the real `HOME`, so the production-module tests create `~/Library/Application Support/<xctest bundle id>/isolated-preferences.plist` there; the guarded runner is the supported path.

The fresh isolated Release fixture passed its post-exit Preferences checks after sidebar collapse and expansion, divider movement, window sizing, Settings, a Graph-to-Parallel switch, and closing and reopening the main window in the same process. These checks cover the unnamed AppKit split used by isolated identities. The menu bar extra still needs its own fixture check. `NSOpenPanel` can write `NSNav*` keys into the identity's real domain, and folder selection remains outside the fixture checks. The guard below detects matching preference files if a later fixture exercises that path.

`scripts/prefs_guard.py` is a read-only detector, not a proof. It records every `*.plist` whose name contains `harflow` in `~/Library/Preferences` and `ByHost` (the real home comes from the password database, not `$HOME`), then, after the launched process tree has been reaped, waits at least 2 seconds and observes for 5 seconds in 0.5 second steps. It fails on any new, changed or removed entry seen at any read, and when the last two reads disagree. Bounded observation is detection evidence: a write after the window is not seen until the next snapshot. The guard never writes, deletes or restores anything under Preferences, never talks to cfprefsd and never repairs a leak.

Two production policies, both by design:

- Within a run, any change to `dev.harflow.mac*`, including `ByHost`, fails the run as an unattributed concurrent change, exactly as a test identity does. A guarded hosted runner run therefore also fails if the shipped app writes its preferences while it runs; do not use Harflow during a measurement or test run.
- Between runs, the persisted post-check snapshot (kept per configuration under `<state>/strict` and `<state>/leak`; `HARFLOW_PREFS_GUARD_STATE`, default `~/Library/Caches/dev.harflow.prefs-guard`) is compared at the next snapshot and fails on drift as a late write by a previous run, except for the shipped identity's own files (`dev.harflow.mac.plist` and its ByHost copies), because the owner legitimately uses the shipped app between runs. `dev.harflow.mac.check` and every test identity are never excepted. After reviewing a drift, delete the named `post.json` by hand. A stored snapshot for another root or configuration is a guard error.

`python3 scripts/prefs_guard.py selftest` and `tests/test_prefs_guard.py` exercise the guard on temporary directories only.

`scripts/test-swift-package.py` runs the guard around host activation and after each hosted partition, plus one final check after the last partition (ordinary partitions run after the hosted ones). This costs about 7 seconds per hosted partition. It also fails on any new file whose name is a bare UUID or starts with `Hf`, `TaskChromeFixture-` or `LoadingHandoffHostedTests-`, and its verdict folds the guard result in, including after a timeout, a host setup failure or an interruption. `scripts/profile-monitor.py` uses the same module around each launch, checked after the process is reaped even when the observation is interrupted.

## Swift Testing runner

`scripts/test-swift-package.py` builds once, discovers target-qualified function IDs with
`swift test list --skip-build`, and rejects empty, duplicate or unrecognized discovery.
`--mode suites` runs each suite once in a fresh serialized process with anchored filters validated
to cover discovery exactly and disjointly; `--mode aggregate` uses one guarded process.
MainWindowFeature uses suite isolation as an AppKit fixture policy. The cause of premature aggregate
exit remains unresolved, and suite isolation does not validate shared-process ordering or state
leakage. An incomplete isolated suite still fails.

`--build-timeout SECONDS` sets one budget (default 600) that starts when the build starts and covers `swift build --build-tests` and, for hosted suites, the AppKit test-host setup (build, signing and activation check). A host-setup timeout is therefore bounded by this option. macOS CI passes 1800 because the hosted runner builds the MainWindowFeature tests more slowly than local machines.

Each suite named in `HOSTED_SUITES` in `scripts/test-swift-package.py` (all in MainWindowFeature) runs in a separate temporary,
ad-hoc signed AppKit application process with a synchronous main function and a retained application
delegate. Its main thread runs `NSApplication.run()` throughout testing. Before loading the actual
built test bundle, a separate bare application activation check must become active with a key
fixture window. The host loads the original test bundle locally and invokes the selected toolchain's
Testing entrypoint with the original anchored suite filter; it never invokes the bundle entrypoint.
The runner admits only those exact suite identities with their own exact
anchored filters. Aggregate selections, mixed hosted/ordinary tests, and combinations of several hosted
suites in one partition are rejected; `--mode suites` keeps their processes isolated.
The runner stably places the admitted hosted suites first immediately after activation preflight,
preserving their relative order and the canonical order of ordinary partitions. This reduces the
activation-to-suite delay; it does not guarantee a shorter unlocked-desktop window. The desktop
must remain available throughout native execution.
`TaskDetailObservationHostedTests` remains ordinary geometry coverage.

The M05 task-state matrix suites (`M05StatusStateMatrixHostedTests`, `M05ActionsTopBarStateMatrixHostedTests`, `M05PaneStateMatrixHostedTests`, `M05ChangesStateMatrixHostedTests` and `M05TranscriptStateMatrixHostedTests`, each in `HOSTED_SUITES`) write review captures only when `HARFLOW_M05_MATRIX_CAPTURE_DIR` is set: per state and size, a host bitmap, the exact owned window capture and a JSON naming the HarflowDesign route and commit. Without it they assert and write nothing.

`HARFLOW_M04_DIAGNOSTIC_DIR` makes the M04 state matrix write optional readiness observations (a JSON receipt and capture per state, size and appearance) into that directory. It never changes readiness or assertions, and a write failure is printed to stderr instead of failing the test.

`PendingLaunchesTopBarHostedTests` (`HARFLOW_PENDING_TOPBAR_CAPTURE_DIR`) and `ParallelGroupMinimumHostedTests` (`HARFLOW_PARALLEL_LANES_CAPTURE_DIR`) follow the same shape for the Pending launches top bar (inventory, qualified detail, checking detail) and the titled Parallel lanes with captions: light and dark at 1000 x 620 and 1280 x 800, each with a host bitmap, the exact owned window capture and a JSON naming the HarflowDesign route, file and commit. Without the variable they only assert.

`StatusGlyphCaptureHostedTests` (`HARFLOW_STATUS_GLYPH_CAPTURE_DIR`, in `HOSTED_SUITES`) writes review captures of every task status glyph, light and dark: the real sidebar shell (two pages of rows, one selected), shared task and group rows in the sidebar and menu-bar appearances, every `StatusBadge` and the top bar badge, the Statistics expanded ranking row and the workflow canvas nodes. Each state produces a host bitmap, the exact owned window capture and a JSON naming the HarflowDesign route, file and commit. Without the variable it only asserts that each surface mounted.

`WorkflowOrchestratorAttentionHostedTests` (`HARFLOW_ORCHESTRATOR_ATTENTION_CAPTURE_DIR`, in
`HOSTED_SUITES`) hosts worker-approval and awaiting-caller states in light and dark at 1000 × 620.
It checks cue visibility and accessibility, retained running metadata and exact worker approval
ownership, and the caller's question, reply field and Dismiss control. A direct summary transition
checks that waiting removes the stale choosing-next-node line while retaining durable decisions.
With the variable set to a fresh evidence directory it writes each state’s host bitmap, exact owned
window capture and design JSON pinned to `dbb933a`; without it the suite asserts and writes nothing.

`ModelPickerStatesHostedTests` (`HARFLOW_MODEL_PICKER_CAPTURE_DIR`, in `HOSTED_SUITES`) hosts the real New task view with the harness popover open through `NewSessionView`'s `harnessPresented:` seam, driving the real `NewSessionVM` over fixed model listings. For loading, unavailable (`source_missing` and `exit_nonzero`), not installed, truncated (0 and 3 dropped rows), empty, default tag and the unavailable-harness state it asserts the note text, that the Model field's accessibility hint equals the note, that "Try again" shows only for an unavailable listing and that the removed "Use default model" button is absent. With the variable set it also writes, per state, size (1280 x 800 and 1000 x 620) and appearance, a host bitmap and the popover's own bitmap, and a text record of the native menus the popover holds for the default-tag state. For the default-tag and truncated states (light, 1280 x 800) it also opens the real native suggestions menu through its button, waits for the expected rows, asserts them (for the default row: a " default" run in the attributed title with nothing selected and with Auto selected, and its VoiceOver label), and records the items, attributed-title runs and accessibility labels and a bitmap of the menu window; if the menu cannot be opened the test fails with an "UNVERIFIED" message. Without the variable it asserts and writes nothing.

The host uses the `xcrun` selected compiler and Testing.framework (the detected Library profile),
checks that exactly that Testing image remains loaded, and uses an isolated HOME,
CFFIXED_USER_HOME and TMPDIR with saved-state restoration disabled. Setup, signing and activation share the build budget. A real
legacy-only SwiftPM probe and the host share one partition deadline. The probe must exit zero with
at least one genuine XCTest report, all reporting zero tests/failures; under Library 2403 it may
instead print nothing on stdout and the `warning: No matching test cases were run` line on stderr.
The host's real completion summary is validated from stderr separately from the probe's
stdout; both original logs and host setup/toolchain evidence remain in the manifest. Missing tools, bundle, registration, activation,
unsupported inputs or incomplete evidence fail without an ordinary-runner fallback.

Each partition must exit zero, define and execute every discovered function exactly once in a
complete event stream, and print a passing summary with the
exact logical count. Parameterized cases do not inflate that count. Recorded issues, failed
suites/tests, skips, malformed or truncated evidence, and unsupported toolchains fail validation;
legacy XCTest must report zero tests and failures. Exit code alone never establishes success.

The runner reads the Testing Library version once per run from the public Testing.framework
interfaces (`-user-module-version`) before the build; a missing, conflicting or unknown version
fails the run, and the manifest records the profile and the interfaces read. Library 1902 (CI,
Xcode 26) requires schema 6.3.0 for ordinary and hosted streams and an XCTest report in every run.
Library 2403 (Xcode 27) requires schema 6.4.0 for ordinary streams and 6.3.0 for hosted streams (the
host pins it); filtered runs may print no XCTest report, but any report present must be 0/0, and an
XCTest test in the discovery output is rejected, which is the XCTest-absence evidence for filtered runs.
Build/discovery time out after 600 seconds (build: overridable with `--build-timeout`), suites after 300, and aggregate runs after 1200.
Timeout cleanup signals only the runner-owned process group: TERM, five seconds of grace, then
KILL including surviving descendants. Surviving descendants after normal exit fail the run;
interruptions also clean up the owned group. The runner supports Python 3.9+. Flushed partition
progress identifies the log directory; full logs, event streams and a final manifest retain
evidence. Remaining independent partitions run after failures, then the runner exits nonzero.
Fake-Swift regression tests live in `tests/test_swift_package_runner.py`.

For the suites the runner executes in the AppKit host (`HOSTED_SUITES` in `scripts/test-swift-package.py`),
window frames are not limited in size by the display, so a test window keeps its requested content size on a
small CI display, while its position is still constrained: the top edge is capped at the top of the visible
screen and the left edge clamped to its left boundary, and overflow falls below the bottom. Because later `setFrame`, `setContentSize` and SwiftUI-driven resizes bypass that constraint, the host also observes window move and resize notifications and moves a visible titled window that has left that position rule back with `setFrameOrigin` (never changing its size); the self-test requires a window placed above the screen to be brought back. Plain `swift test`
suites remain subject to the display. The activation self-test proves this with the required receipt
`APPKIT_WINDOW_UNCONSTRAINED ok=true topOnScreen=true` and also prints the diagnostic `APPKIT_KEYBOARD` line.
Hosted keyboard-traversal suites need Full Keyboard Access: CI enables it with `defaults write -g
AppleKeyboardUIMode -int 2` and fails if the value is not 2, and locally it follows the developer's own
setting.

### Accessibility lookups in hosted tests

Tests that read the accessibility tree of a mounted view use `NativeAXTree` and `NativeMenuCapture` from `HfTestUtilities` (macOS only, test-only), not hand-written walks. `NativeAXTree` collects every `NSView` descendant of the root and each one's accessibility children (de-duplicated, view pre-order), so rows hosted in tables stay reachable, and a tree deeper or larger than its bounds records a test issue. SwiftUI builds its accessibility nodes only while `AXEnhancedUserInterface` is on: take it with `NativeAXTree.enableEnhancedAccessibility()` (or `withEnhancedAccessibility`) and release it when the fixture closes. Leases only coordinate with other lease holders: a suite that sets `AXEnhancedUserInterface` directly or uses `AccessibilityEnhancedUITrait` saves and restores the flag on its own, so mix them only in suites that run serialized. On macOS 27:

- Accessibility strings can be `NSAttributedString` (a `Menu`'s title is one); read them through `NativeAXTree.string`, never `as? String` or the typed `accessibilityLabel()` accessors.
- Reading label or title on `AppKitTextInteractionView` (the view behind `.textSelection(.enabled)` text) can recurse without end inside SwiftUI. The helper reads only identifier, value and children there; a selectable text's string is its value, and `staticTexts()` and `distinctElements(matching:)` count the view and its own accessibility node once. A window is walked from its theme frame with `NativeAXTree.elements(of:)` so toolbar views are reached.
- A SwiftUI `Menu` has no `NSPopUpButton`. Press its `AXMenuButton` element with `NativeMenuCapture.open(pressing:)` and read the items from the `NSMenu` it returns.
- `NSHostingView.accessibilityHitTest` returned a nested hosting view for every target in the workflow steering fixture; `NSWindow.accessibilityHitTest` resolved AppKit-backed controls and some SwiftUI buttons but not the SwiftUI buttons inside its hosting scroll view. Do not treat a hit test as proof of reachability without checking the path on both macOS 26 and 27.

## Continuous integration

`.github/workflows/macos.yml` runs both guards, the Python runner and CI tests, SwiftFormat `--lint`
and SwiftLint `--strict`, `macos/build-app.sh`, a packaged-startup bundle check, and the guarded
Swift package tests. `release.yml` and `apple-signing-preflight.yml` cover releases and credential
preflight; see `docs/releasing.md` and `docs/ci-signing.md`. Signed runs upload the app to Apple and,
like pushes and releases, need explicit owner authorization in the active task.

Interaction presentation and public routes are documented in [interaction surfaces](interaction-surfaces.md). Native fixture captures are separate evidence from browser specimens.

`WorkMessageBubblesHostedTests` is a guarded hosted suite covering queued-message controls and read-only delivery states. Run it only through the package runner; desktop execution remains a separate validation gate.

GitHub-hosted macOS build jobs approve only the reviewed DummyableMacro (Dummyable 1.1.6), MockableMacro (Mockable 0.6.2) and SwiftEnvironmentMacro (SwiftEnvironment 4.1.8) fingerprints through `scripts/ci/trust_swift_macros.py`. The helper validates all nine tracked lockfiles before exclusively installing the exact three-entry approval set at the runner account’s `Library/org.swift.swiftpm/security/macros.json`; conflicting approvals or pin drift fail the build. Dependency updates must explicitly review and update this allowlist. Local developers continue to approve macros in Xcode; local build scripts retain their trust checks and committed-pin enforcement. The signing job consumes the validated artifact and does not install macro approvals.
