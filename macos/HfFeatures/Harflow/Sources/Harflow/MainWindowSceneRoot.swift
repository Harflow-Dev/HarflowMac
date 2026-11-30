//
//  MainWindowSceneRoot.swift
//  Harflow
//
//  Decision 3 + 6 of the "behave like a normal Mac app" plan. Two responsibilities that have to live
//  in the app target rather than in `MainWindowFeature` (features never reach into AppKit's window
//  machinery or `@Environment(\.openWindow)` registration — see the root AGENTS.md's package graph):
//
//  - Capturing SwiftUI's `@Environment(\.openWindow)` opener and registering it through
//    `WindowPresenting`, independent of whether the menu-bar status item has ever appeared
//    (`MenuBarLabelView.onAppear` is a second, redundant route to the same registration). A URL
//    launch only `orderOut`s the window (`App.swift`'s `AppDelegate.applicationDidFinishLaunching`),
//    it never closes it, so this view's `onAppear` always fires at launch.
//  - Hosting the one-time full-screen collection-behaviour fix (`MainWindowConfigurator`) as an
//    invisible background view, since SwiftUI's `Window` scene has no direct API for
//    `NSWindow.collectionBehavior`.
//

import AppKit
import HfCommon
import HfRepository
import SwiftUI

// MARK: - MainWindowSceneRoot

/// Wraps the main window's content (`AppCoordinator.mainWindowCoordinator.start()`) with the two
/// app-target-only concerns above.
struct MainWindowSceneRoot<Content: View>: View {

    // MARK: - Environment

    @Environment(\.openWindow) private var openWindow

    // MARK: - Properties

    let windowPresenting: any WindowPresenting
    @ViewBuilder let content: () -> Content

    // MARK: - View Body

    var body: some View {
        content()
            .background(MainWindowConfiguratorView())
            .onAppear {
                windowPresenting.registerWindowOpener { openWindow(id: "main") }
            }
    }
}

// MARK: - MainWindowConfigurator

/// The pure logic behind decision 6's full-screen fix — kept separate from the `NSViewRepresentable`
/// plumbing so it can be unit tested directly.
enum MainWindowConfigurator {
    /// Removes the collection-behavior flags that make AppKit fall back to the "zoom" full-screen
    /// behaviour (`.fullScreenAuxiliary`, `.fullScreenNone`), inserts `.fullScreenPrimary` so
    /// `⌃⌘F`/View → Enter Full Screen gives a real full-screen space, and keeps every other flag
    /// untouched.
    static func fullScreenCollectionBehavior(_ behavior: NSWindow.CollectionBehavior) -> NSWindow.CollectionBehavior {
        var result = behavior
        result.remove(.fullScreenAuxiliary)
        result.remove(.fullScreenNone)
        result.insert(.fullScreenPrimary)
        return result
    }

    /// Applies the full-screen fix to the main window.
    @MainActor
    static func configure(_ window: NSWindow, isolated: Bool = PreferenceIsolation.current.isIsolated) {
        window.collectionBehavior = fullScreenCollectionBehavior(window.collectionBehavior)
        disableFrameAutosave(in: window, isolated: isolated)
    }

    /// For a non-production identity, clears the window's frame autosave name and every split view's autosave
    /// name in its view tree, so AppKit stops writing `NSWindow Frame …` and `NSSplitView Subview Frames …` keys
    /// into the identity's real preferences domain. The shipped identity is left untouched.
    @MainActor
    static func disableFrameAutosave(in window: NSWindow, isolated: Bool) {
        guard isolated else { return }
        if !window.frameAutosaveName.isEmpty {
            _ = window.setFrameAutosaveName("")
        }
        for splitView in splitViews(in: window.contentView) where !(splitView.autosaveName ?? "").isEmpty {
            splitView.autosaveName = nil
        }
    }

    @MainActor
    private static func splitViews(in root: NSView?) -> [NSSplitView] {
        guard let root else { return [] }
        let own = (root as? NSSplitView).map { [$0] } ?? []
        return own + root.subviews.flatMap { splitViews(in: $0) }
    }
}

// MARK: - MainWindowConfiguratorView

/// An invisible `NSViewRepresentable` whose sole job is to reach the hosting `NSWindow` once it
/// exists and apply `MainWindowConfigurator.configure(_:)` to it, exactly once.
struct MainWindowConfiguratorView: NSViewRepresentable {

    /// Whether the window also gets the full-screen collection-behaviour fix. The Settings window only
    /// needs its autosave names cleared.
    var appliesFullScreenFix = true

    func makeNSView(context: Context) -> ConfiguringNSView {
        ConfiguringNSView(appliesFullScreenFix: appliesFullScreenFix)
    }

    func updateNSView(_ nsView: ConfiguringNSView, context: Context) {}

    /// `viewDidMoveToWindow` can fire more than once (e.g. the view is removed and re-added to the
    /// hierarchy), so `didConfigure` makes the fix idempotent rather than reapplying it every time.
    /// For a non-production identity SwiftUI may set the autosave names again after the first pass, so
    /// the clearing is re-applied when the window becomes key, resizes, moves or closes, and the observers
    /// are removed only when this view is deallocated.
    final class ConfiguringNSView: NSView {
        private let appliesFullScreenFix: Bool
        private var didConfigure = false
        private var observers: [NSObjectProtocol] = []

        init(appliesFullScreenFix: Bool) {
            self.appliesFullScreenFix = appliesFullScreenFix
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        isolated deinit { removeObservers() }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, !didConfigure else { return }
            if appliesFullScreenFix {
                MainWindowConfigurator.configure(window)
            } else {
                MainWindowConfigurator.disableFrameAutosave(in: window, isolated: PreferenceIsolation.current.isIsolated)
            }
            didConfigure = true
            observeIfIsolated(window)
        }

        private func observeIfIsolated(_ window: NSWindow) {
            guard PreferenceIsolation.current.isIsolated, observers.isEmpty else { return }
            let center = NotificationCenter.default
            // The window is held weakly. The observers stay until this view goes away, so a reused window (the
            // Settings window is closed and reopened, not recreated) stays cleared after a close.
            let names: [Notification.Name] = [
                NSWindow.didBecomeKeyNotification, NSWindow.didResizeNotification,
                NSWindow.didMoveNotification, NSWindow.willCloseNotification
            ]
            for name in names {
                observers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak window] _ in
                    MainActor.assumeIsolated {
                        guard let window else { return }
                        MainWindowConfigurator.disableFrameAutosave(in: window, isolated: true)
                    }
                })
            }
        }

        private func removeObservers() {
            for observer in observers { NotificationCenter.default.removeObserver(observer) }
            observers.removeAll()
        }
    }
}
