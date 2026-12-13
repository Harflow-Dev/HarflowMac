//
//  NativeMenuCapture.swift
//  HfTestUtilities
//

// Test-only and macOS-only: opens a SwiftUI `Menu` (accessibility press, or a click on its pop-up button) and reads the real `NSMenu`.
import AppKit
import Foundation
import Testing

// MARK: - NativeMenuCapture

/// Opens a menu and captures the real `NSMenu` AppKit tracks, then cancels tracking so the menu can be read (and its
/// items' actions performed) without staying open.
///
/// On macOS 27 a SwiftUI `Menu` has no `NSPopUpButton` behind it; its accessibility node is an `AXMenuButton` whose press
/// starts native menu tracking one run-loop turn later. On macOS 26 a SwiftUI `Menu` is an `NSPopUpButton` subclass that
/// refuses the accessibility press, so after the refused press it is opened with `performClick(_:)` from a run-loop timer, which runs the tracking
/// loop synchronously inside the wait. Either way the tracking loop owns the main run loop until it is cancelled, so the
/// cancel timer is registered in the tracking mode too. The menu object stays valid and keeps its items after tracking ends.
@MainActor
public final class NativeMenuCapture: NSObject {
    /// The menu AppKit began tracking before the deadline, `nil` when none did.
    public private(set) var menu: NSMenu?
    /// Whether no menu began tracking within the timeout.
    public private(set) var timedOut = false
    /// Whether the timeout fallback posted an Escape key event (only to the pressed element's own window, and only if it is key).
    public private(set) var sentEscape = false

    private var finished = false
    private var timeoutReached = false
    private var pendingCancel: NSMenu?
    private var deadline = Date.distantFuture

    override public init() { super.init() }

    /// Opens `node` and waits until its menu has been tracked and cancelled.
    ///
    /// The accessibility press is always tried first. Only when it is refused does the pop-up fallback run: the node itself if it
    /// is an `NSPopUpButton`, else its cell's button, else, for a view, the one `NSPopUpButton` among its descendants (up to 4
    /// levels; none or several resolve to nothing). That button is opened with `performClick(_:)` from a run-loop timer. When
    /// there is no such button the refused press returns `nil` without recording an issue.
    ///
    /// A timer registered before the press, in the default and tracking run-loop modes, enforces the deadline even while
    /// AppKit's tracking loop owns the run loop. Past the deadline with no menu, an Escape key event is posted to the pressed
    /// element's own window, but only when that window is key (never to another fixture's window); either way an issue is
    /// recorded and ``timedOut`` is `true`. The observer and timer stay installed through a short drain, so a menu that begins
    /// tracking late is cancelled too instead of hanging the run; it is not returned.
    ///
    /// - Parameters:
    ///   - node: An `NSPopUpButton`, its cell, a view hosting one, or an accessibility element that opens a menu when pressed.
    ///   - window: The window that owns the element, for the Escape fallback. Resolved from the element when omitted.
    ///   - timeout: How long to wait for tracking to begin, in seconds.
    /// - Returns: The tracked menu, or `nil` if the press was refused or no menu began tracking in time.
    @discardableResult
    public func open(
        pressing node: NSObject, in window: NSWindow? = nil, timeout: TimeInterval = 5,
        fileID: String = #fileID, filePath: String = #filePath, line: Int = #line, column: Int = #column
    ) -> NSMenu? {
        menu = nil
        timedOut = false
        sentEscape = false
        finished = false
        timeoutReached = false
        pendingCancel = nil
        let deadline = Date().addingTimeInterval(timeout)
        self.deadline = deadline
        let owner = window ?? Self.owningWindow(of: node)
        NotificationCenter.default.addObserver(self, selector: #selector(didBegin(_:)), name: NSMenu.didBeginTrackingNotification, object: nil)
        let poll = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick(deadline: deadline, owner: owner) }
        }
        RunLoop.main.add(poll, forMode: .default)
        RunLoop.main.add(poll, forMode: .eventTracking)
        defer {
            poll.invalidate()
            NotificationCenter.default.removeObserver(self) // swiftlint:disable:this notification_center_detachment
        }
        if NativeAXTree.press(node) {
            // The accessibility press was accepted: it starts tracking by itself, so nothing is clicked.
        } else if let popUp = Self.popUpButton(for: node) {
            // The press was refused (a macOS 26 SwiftUI `Menu`). `performClick` runs the tracking loop synchronously. Observed on the macOS 27 host (not documented AppKit
            // behaviour): called directly, cancelling it leaves the test process exiting at the end of this frame, so the
            // click starts from a timer, nested in the wait below.
            let click = Timer(timeInterval: 0, repeats: false) { _ in MainActor.assumeIsolated { popUp.performClick(nil) } }
            RunLoop.main.add(click, forMode: .default)
        } else {
            return nil
        }
        while !finished { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02)) }
        // Drain with the observer and timer still active: a late menu is cancelled by the timer.
        for _ in 0 ..< 15 { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02)) }
        timedOut = menu == nil
        if timedOut {
            NativeAXTree.report("NativeMenuCapture: pressing the element opened no menu within \(timeout) s",
                                sourceLocation: SourceLocation(fileID: fileID, filePath: filePath, line: line, column: column))
        }
        return menu
    }

    @objc private func didBegin(_ notification: Notification) {
        guard let began = notification.object as? NSMenu else { return }
        // A menu that begins after the deadline is late even if the timer that enforces the deadline has not run yet.
        if timeoutReached || Date() >= deadline {
            timeoutReached = true
            pendingCancel = began
        } else if menu == nil {
            menu = began
            pendingCancel = began
        } else {
            pendingCancel = began
        }
    }

    private func tick(deadline: Date, owner: NSWindow?) {
        if let pending = pendingCancel {
            pendingCancel = nil
            finished = true
            pending.cancelTracking()
        } else if !finished, Date() >= deadline {
            finished = true
            timeoutReached = true
            sendEscape(to: owner)
        }
    }

    /// Ends tracking that began without the notification being seen, aimed only at the pressed element's own window.
    private func sendEscape(to window: NSWindow?) {
        guard let window, window.isKeyWindow,
              let event = NSEvent.keyEvent(
                  with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                  windowNumber: window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                  isARepeat: false, keyCode: 53
              ) else { return }
        sentEscape = true
        NSApp.postEvent(event, atStart: true)
    }

    /// The pop-up button a node is, belongs to or uniquely hosts: the node itself, its cell's control view, or the only pop-up
    /// button among a view's descendants (bounded depth); `nil` when a view has none or several.
    private static func popUpButton(for node: NSObject) -> NSPopUpButton? {
        if let button = node as? NSPopUpButton { return button }
        if let button = (node as? NSPopUpButtonCell)?.controlView as? NSPopUpButton { return button }
        guard let view = node as? NSView else { return nil }
        var found: [NSPopUpButton] = []
        var level = view.subviews
        for _ in 0 ..< 4 {
            found += level.compactMap { $0 as? NSPopUpButton }
            level = level.flatMap(\.subviews)
        }
        return found.count == 1 ? found[0] : nil
    }

    /// The window an accessibility element belongs to, resolved through its accessibility parents.
    public static func owningWindow(of node: NSObject) -> NSWindow? {
        var current: NSObject? = node
        for _ in 0 ..< 32 {
            guard let object = current else { return nil }
            if let window = object as? NSWindow { return window }
            if let view = object as? NSView { return view.window }
            current = NativeAXTree.parent(of: object)
        }
        return nil
    }
}
