import AppKit
import HfRepository
import HfTestUtilities
import HfUI
import MonitorCore
@testable import SettingsFeature
import SwiftUI
import Testing

/// Hosted checks of the flat General settings layout. Only what the hosted accessibility tree
/// reliably exposes is asserted: SwiftUI's own nodes (headings, button identifiers, accessible names)
/// are not materialised without an assistive client, but its AppKit-backed switches and selectable
/// text are.
@MainActor @Suite(.serialized) struct GeneralSettingsLayoutHostedTests {
    @Test func givenGeneralSettings_whenHosted_thenExactlyOneVerticalScrollViewAndNoTable() async throws {
        // given
        let fixture = makeFixture(GeneralSettingsViewModelMock())
        defer { fixture.close() }
        // when
        await waitUntil(timeout: 5) { !fixture.scrolls().isEmpty }
        // then
        let scrolls = fixture.scrolls()
        #expect(scrolls.count == 1)
        #expect(scrolls.first?.hasVerticalScroller == true)
        #expect(!fixture.views().contains { $0 is NSTableView || $0 is NSOutlineView })
    }

    @Test func givenGeneralSettings_whenHosted_thenThreeSwitchesAreExposed() async throws {
        // given
        let fixture = makeFixture(GeneralSettingsViewModelMock())
        defer { fixture.close() }
        // when
        await waitUntil(timeout: 5) { fixture.switches().count == 3 }
        // then
        #expect(fixture.switches().count == 3)
    }

    @Test func givenDistinctSwitchValues_whenHosted_thenSwitchesFollowRowOrder() async throws {
        // given
        let viewModel = GeneralSettingsViewModelMock(openWindowOnStart: true, notifyOnFinish: false, notifyOnNeedsYou: true)
        let fixture = makeFixture(viewModel)
        defer { fixture.close() }
        // when
        await waitUntil(timeout: 5) { fixture.switches().count == 3 }
        // then
        #expect(fixture.switches().map(\.isOn) == [true, false, true])
    }

    @Test func givenNotificationsAllowed_whenHosted_thenAllSwitchesEnabledAndNoPermissionText() async throws {
        // given
        let fixture = makeFixture(GeneralSettingsViewModelMock())
        defer { fixture.close() }
        // when
        await waitUntil(timeout: 5) { fixture.switches().count == 3 }
        // then
        #expect(fixture.switches().map(\.isEnabled) == [true, true, true])
        await waitUntil(timeout: 5) { !fixture.texts().isEmpty }
        #expect(!fixture.texts().isEmpty, "the text lookup must see the rendered texts before an absence is asserted")
        #expect(!fixture.texts().contains(NotificationRowPresentation(state: .denied).detail))
    }

    @Test func givenNotificationsDenied_whenHosted_thenOnlyFirstSwitchEnabledAndPermissionTextShown() async throws {
        // given
        let row = NotificationRowPresentation(state: .denied)
        let fixture = makeFixture(GeneralSettingsViewModelMock(notificationRow: row))
        defer { fixture.close() }
        // when
        await waitUntil(timeout: 5) { fixture.switches().count == 3 && fixture.texts().contains(row.detail) }
        // then
        #expect(fixture.switches().map(\.isEnabled) == [true, false, false])
        #expect(fixture.texts().contains(row.detail))
    }

    @Test func givenRuntimeInstallationRequired_whenHosted_thenRuntimeDetailShown() async throws {
        // given
        let state = RuntimeSetupState.installationRequired(installedVersion: nil, requiredVersion: "1.0.0")
        let detail = RuntimeRowPresentation(state: state).detail
        let fixture = makeFixture(GeneralSettingsViewModelMock(runtimeSetupState: state))
        defer { fixture.close() }
        // when
        await waitUntil(timeout: 5) { fixture.texts().contains(detail) }
        // then
        #expect(fixture.texts().contains(detail))
    }

    @Test func givenRuntimeReady_whenHosted_thenInstallationDetailAbsent() async throws {
        // given
        let required = RuntimeSetupState.installationRequired(installedVersion: nil, requiredVersion: "1.0.0")
        let detail = RuntimeRowPresentation(state: required).detail
        let fixture = makeFixture(GeneralSettingsViewModelMock(runtimeSetupState: .ready))
        defer { fixture.close() }
        // when
        await waitUntil(timeout: 5) { fixture.switches().count == 3 }
        await waitUntil(timeout: 5) { !fixture.texts().isEmpty }
        // then
        #expect(!fixture.texts().isEmpty, "the text lookup must see the rendered texts before an absence is asserted")
        #expect(!fixture.texts().contains(detail))
    }

    @Test func givenLongRuntimeFailure_whenHosted_thenFullDetailShownAsSelectableText() async throws {
        // given
        let message = (1 ... 30).map { "step\($0) failed" }.joined(separator: "; ")
        let state = RuntimeSetupState.failed(message)
        let detail = RuntimeRowPresentation(state: state).detail
        let fixture = makeFixture(GeneralSettingsViewModelMock(runtimeSetupState: state))
        defer { fixture.close() }
        // when
        await waitUntil(timeout: 5) { fixture.texts().contains(detail) }
        // then
        #expect(message.count > 250)
        #expect(detail.contains(message))
        #expect(fixture.texts().contains(detail))
    }

    @Test func givenIncompatibleInspection_whenHosted_thenEngineMessageAndStateRootShown() async throws {
        // given
        let root = "/Users/someone/Library/Application Support/Harflow/a/very/long/state/root/path/that/keeps/going/state"
        let engineMessage = "Unmarked state root contains data"
        let inspection = try #require(StateInspection([
            "state_root": .string(root), "engine_version": .string("0.0.2"),
            "status": .string("incompatible"), "reason": .string("unmarked_nonempty"),
            "message": .string(engineMessage),
            "recovery_supported": .bool(false), "cooperative_ownership_only": .bool(true)
        ]))
        let presentation = StoreRecoveryPresentation(state: .inspected(inspection))
        let fixture = makeFixture(GeneralSettingsViewModelMock(recoveryPresentation: presentation))
        defer { fixture.close() }
        // when
        await waitUntil(timeout: 5) { fixture.texts().contains(root) && fixture.texts().contains(engineMessage) }
        // then
        #expect(fixture.texts().contains(engineMessage))
        #expect(fixture.texts().contains(root))
    }

    @Test func givenRuntimeNotReady_whenHosted_thenWaitingMessageShown() async throws {
        // given
        let presentation = StoreRecoveryPresentation(state: .idle, runtimeReady: false)
        let fixture = makeFixture(GeneralSettingsViewModelMock(recoveryPresentation: presentation))
        defer { fixture.close() }
        // when
        await waitUntil(timeout: 5) { fixture.texts().contains(StoreRecoveryPresentation.waitingMessage) }
        // then
        #expect(fixture.texts().contains(StoreRecoveryPresentation.waitingMessage))
    }

    // MARK: - Fixture

    private func makeFixture(_ viewModel: GeneralSettingsViewModelMock) -> Fixture {
        _ = NSApplication.shared
        let enhancedLease = NativeAXTree.enableEnhancedAccessibility()
        let host = NSHostingView(rootView: AnyView(
            GeneralSettingsView(viewModel)
                .frame(maxWidth: HfRadius.Metrics.settingsContentMaxWidth)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .frame(width: 620, height: 460)
        ))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 620, height: 460),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFront(nil)
        return Fixture(host: host, window: window, enhancedLease: enhancedLease)
    }

    private struct SwitchState: Equatable {
        let isEnabled: Bool
        let isOn: Bool
    }

    @MainActor private struct Fixture {
        let host: NSHostingView<AnyView>
        let window: NSWindow
        /// Held for the fixture's lifetime: SwiftUI exposes its switches and selectable text only while enhanced accessibility is on.
        let enhancedLease: NativeAXTree.EnhancedLease

        func close() {
            window.contentView = nil
            window.close()
            enhancedLease.release()
        }

        func views() -> [NSView] {
            host.layoutSubtreeIfNeeded()
            return collect(host)
        }

        func scrolls() -> [NSScrollView] {
            views().compactMap { $0 as? NSScrollView }
        }

        /// Accessibility switches in document order. With enhanced accessibility on, a SwiftUI toggle reports the checkbox
        /// role with the toggle subrole and a numeric value (0 or 1); an AppKit-backed switch reports the button role with no
        /// subrole and the same numeric value. The localised role description is not relied on.
        func switches() -> [SwitchState] {
            host.layoutSubtreeIfNeeded()
            return NativeAXTree(root: host, window: window).elements.compactMap { element -> SwitchState? in
                let role = NativeAXTree.string(element, .role)
                let subrole = NativeAXTree.string(element, .subrole)
                let isSwitch = (role == NSAccessibility.Role.checkBox.rawValue
                        && [NSAccessibility.Subrole.toggle.rawValue, NSAccessibility.Subrole.switch.rawValue].contains(subrole))
                    || (role == NSAccessibility.Role.button.rawValue && subrole == nil)
                guard isSwitch, let value = (NativeAXTree.rawValue(element) as? NSNumber)?.intValue else { return nil }
                return SwitchState(isEnabled: NativeAXTree.isEnabled(element) ?? false, isOn: value == 1)
            }
        }

        /// Values of the accessibility static texts (selectable text is exposed as such), each text counted once.
        func texts() -> [String] {
            host.layoutSubtreeIfNeeded()
            return NativeAXTree(root: host, window: window).staticTexts()
        }

        private func collect(_ view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap { collect($0) }
        }
    }
}
