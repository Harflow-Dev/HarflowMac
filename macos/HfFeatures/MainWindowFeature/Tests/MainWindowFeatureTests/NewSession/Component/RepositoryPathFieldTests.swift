import AppKit
@testable import MainWindowFeature
import SwiftUI
import Testing

// MARK: - RepositoryPathFieldTests

@MainActor @Suite struct RepositoryPathFieldTests {
    /// The coordinator is built outside a view graph, so `field.isEnabled` reads the default
    /// `@Environment(\.isEnabled)` value (true), which these tests rely on.
    private func makeField() -> RepositoryPathField {
        RepositoryPathField(text: .constant("/path/to/repo"), selectionGeneration: { 0 }, canEdit: { true },
                            canFlush: { true }, flush: RepositoryFieldFlush(), help: "Help", commit: {})
    }

    @Test func givenUnchangedEnabledState_whenUpdatedAgain_thenNoIsEnabledChangeIsPosted() {
        // given
        _ = NSApplication.shared
        let descriptor = makeField()
        let coordinator = RepositoryPathField.Coordinator(field: descriptor)
        let view = NSTextField(string: "/path/to/repo")
        coordinator.update(field: descriptor, view: view)
        var changes = 0
        let observation = view.observe(\.isEnabled, options: [.prior]) { _, _ in changes += 1 }
        defer { observation.invalidate() }

        // when
        coordinator.update(field: descriptor, view: view)
        coordinator.update(field: descriptor, view: view)

        // then — unchanged writes still post KVO, which the system AutoFill helper observes.
        #expect(changes == 0)
        #expect(view.isEnabled)
    }

    @Test func givenDifferingEnabledState_whenUpdated_thenItIsWrittenOnce() {
        // given
        _ = NSApplication.shared
        let descriptor = makeField()
        let coordinator = RepositoryPathField.Coordinator(field: descriptor)
        let view = NSTextField(string: "/path/to/repo")
        view.isEnabled = false
        var notifications = 0
        let observation = view.observe(\.isEnabled, options: [.prior]) { _, _ in notifications += 1 }
        defer { observation.invalidate() }

        // when
        coordinator.update(field: descriptor, view: view)

        // then — prior and new notifications for the one real change.
        #expect(view.isEnabled)
        #expect(notifications == 2)
    }

    @Test func givenObservedField_whenTheSameValueIsWrittenRaw_thenKVOStillPostsBothNotifications() {
        // given — the positive control: without the guard, an unchanged write is observable.
        _ = NSApplication.shared
        let view = NSTextField(string: "/path/to/repo")
        var notifications = 0
        let observation = view.observe(\.isEnabled, options: [.prior]) { _, _ in notifications += 1 }
        defer { observation.invalidate() }

        // when
        view.isEnabled = view.isEnabled

        // then
        #expect(notifications == 2)
    }
}
