import AppKit
import HfTestUtilities
import SwiftUI
import Testing

// MARK: - Fixtures

/// An accessibility object that is not a view, reporting whatever the test gives it (including attributed strings).
final class FakeNode: NSObject {
    var label: Any?
    var title: Any?
    var value: Any?
    var identifier: String?
    var role: String?
    var kids: [NSObject] = []
    var parent: NSObject?

    @objc func accessibilityLabel() -> Any? { label }
    @objc func accessibilityTitle() -> Any? { title }
    @objc func accessibilityValue() -> Any? { value }
    @objc func accessibilityIdentifier() -> Any? { identifier }
    @objc func accessibilityRole() -> Any? { role }
    @objc func accessibilityChildren() -> Any? { kids }
    @objc func accessibilityParent() -> Any? { parent }
}

/// A view that exposes fake accessibility children.
final class HostView: NSView {
    var fakeChildren: [NSObject] = []
    override func accessibilityChildren() -> [Any]? { fakeChildren }
}

/// A view whose class name carries the selectable-text marker; its label and title must never be read.
final class FakeAppKitTextInteractionView: NSView {
    nonisolated(unsafe) static var forbiddenReads = 0
    override func accessibilityLabel() -> String? { Self.forbiddenReads += 1; return "label" }
    override func accessibilityTitle() -> String? { Self.forbiddenReads += 1; return "title" }
    var fakeChildren: [NSObject] = []
    override func accessibilityChildren() -> [Any]? { fakeChildren }
    override func accessibilityValue() -> Any? { "selectable text" }
    override func accessibilityIdentifier() -> String { "selectable-id" }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
}

@MainActor func pump(_ turns: Int = 15) {
    for _ in 0 ..< turns { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02)) }
}

@MainActor func mountedWindow(_ content: NSView, size: CGSize = CGSize(width: 320, height: 240)) -> NSWindow {
    _ = NSApplication.shared
    let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = content
    content.frame = CGRect(origin: .zero, size: size)
    window.orderFront(nil)
    return window
}

/// Runs the whole test with enhanced accessibility on.
struct EnhancedAccessibilityTrait: SuiteTrait, TestScoping {
    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        try await NativeAXTree.withEnhancedAccessibility { try await function() }
    }
}

struct Boom: Error {}

// MARK: - NativeAXSuites

/// Every suite that touches the process-wide enhanced-accessibility flag runs inside this one serialized parent, so the
/// lease and baseline assertions never race a suite that holds a lease.
@MainActor @Suite(.serialized) enum NativeAXSuites {}
