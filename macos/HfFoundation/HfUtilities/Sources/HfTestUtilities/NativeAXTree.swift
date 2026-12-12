//
//  NativeAXTree.swift
//  HfTestUtilities
//

// Test-only and macOS-only: this file reads the AppKit accessibility tree of a mounted view hierarchy.
import AppKit
import Foundation
import Testing

// MARK: - NativeAXTree

/// A snapshot of the accessibility elements reachable from a mounted AppKit root, with the readers hosted tests use to
/// find them.
///
/// **Traversal.** The elements are the union of every `NSView` descendant of the root (subviews, recursively) and, from
/// each of them, its `accessibilityChildren`, recursively. Objects are de-duplicated by identity: the first occurrence
/// wins and keeps its position. The order is the view tree's pre-order, each view followed by its accessibility subtree,
/// so a lookup returns the same first match as a walk written by hand over views and their accessibility children.
/// Walking the views as well as the accessibility children keeps rows hosted in tables and scroll views reachable.
///
/// **Bounds.** A tree deeper than ``Limits/maxDepth`` or larger than ``Limits/maxNodes`` records a test issue naming the
/// path; it is never silently truncated.
///
/// **Enhanced accessibility.** SwiftUI materialises its accessibility nodes only while `AXEnhancedUserInterface` is on.
/// Scope the test with ``withEnhancedAccessibility(_:)`` (or ``enableEnhancedAccessibility()`` for fixtures that outlive a
/// closure); building a tree while it is off records an issue.
///
/// **Crash rule.** Reading `accessibilityLabel` or `accessibilityTitle` on SwiftUI's selectable-text view
/// (`AppKitTextInteractionView`) can recurse without end on macOS 27, so those two reads return `nil` on any object whose
/// class name contains that marker. Its identifier and value, and its children, are read normally; the value is its text.
@MainActor
public struct NativeAXTree {

    // MARK: Types

    /// An accessibility attribute read through its selector.
    public enum Attribute: String, Sendable {
        case label = "accessibilityLabel"
        case title = "accessibilityTitle"
        case value = "accessibilityValue"
        case identifier = "accessibilityIdentifier"
        case role = "accessibilityRole"
        case subrole = "accessibilitySubrole"
        case help = "accessibilityHelp"
    }

    /// Bounds that make an unexpectedly large or cyclic tree a test failure.
    public struct Limits: Sendable {
        /// The deepest view or accessibility nesting that is walked.
        public var maxDepth: Int
        /// The most distinct objects collected.
        public var maxNodes: Int

        public init(maxDepth: Int = 200, maxNodes: Int = 50_000) {
            self.maxDepth = maxDepth
            self.maxNodes = maxNodes
        }
    }

    // MARK: Properties

    /// The object the walk started from.
    public let root: NSObject
    /// The window that frames are reported in; the root's window when it has one.
    public let window: NSWindow?
    /// Every distinct element, in document order.
    public let elements: [NSObject]

    // MARK: Initialisation

    /// Walks `root` and everything reachable from it.
    ///
    /// - Parameters:
    ///   - root: The mounted view (or accessibility object) to start from.
    ///   - window: The window whose coordinates ``frame(of:)`` uses. Defaults to the root view's window.
    ///   - limits: The depth and size bounds.
    public init(
        root: NSObject, window: NSWindow? = nil, limits: Limits = Limits(),
        fileID: String = #fileID, filePath: String = #filePath, line: Int = #line, column: Int = #column
    ) {
        let sourceLocation = SourceLocation(fileID: fileID, filePath: filePath, line: line, column: column)
        if !Self.isEnhancedAccessibilityEnabled {
            Self.report("NativeAXTree needs AXEnhancedUserInterface; wrap the test in withEnhancedAccessibility", sourceLocation: sourceLocation)
        }
        var walker = Walker(limits: limits, sourceLocation: sourceLocation)
        walker.walkViews(root)
        self.root = root
        self.window = window ?? (root as? NSView)?.window
        self.elements = walker.elements
    }

    /// `root` and everything reachable from it through accessibility children only (not through subviews), de-duplicated, in
    /// pre-order. For scoping a lookup to one element's own accessibility subtree.
    public static func accessibilitySubtree(
        of root: NSObject, limits: Limits = Limits(),
        fileID: String = #fileID, filePath: String = #filePath, line: Int = #line, column: Int = #column
    ) -> [NSObject] {
        var walker = Walker(limits: limits, sourceLocation: SourceLocation(fileID: fileID, filePath: filePath, line: line, column: column))
        walker.walkAccessibility(root)
        return walker.elements
    }

    /// The window itself, everything under its theme frame (so titlebar and toolbar views are reached, not only the content
    /// view), then the window's own accessibility subtrees, de-duplicated.
    public static func elements(of window: NSWindow, limits: Limits = Limits()) -> [NSObject] {
        guard let content = window.contentView else { return [window] }
        var seen: Set<ObjectIdentifier> = [ObjectIdentifier(window)]
        var result: [NSObject] = [window]
        let walked = NativeAXTree(root: content.superview ?? content, window: window, limits: limits).elements
            + children(of: window).flatMap { accessibilitySubtree(of: $0, limits: limits) }
        for object in walked where seen.insert(ObjectIdentifier(object)).inserted { result.append(object) }
        return result
    }

    // MARK: Lookup

    /// Whether any of the object's label, title, value or identifier equals `needle`.
    public func matches(_ object: NSObject, _ needle: String) -> Bool {
        Self.matches(object, needle)
    }

    /// Whether any of the object's label, title, value or identifier equals `needle`.
    public static func matches(_ object: NSObject, _ needle: String) -> Bool {
        [Attribute.label, .title, .value, .identifier].contains { string(object, $0) == needle }
    }

    /// The first element, in document order, whose label, title, value or identifier equals `needle`.
    public func element(_ needle: String) -> NSObject? {
        elements.first { matches($0, needle) }
    }

    /// Every element whose label, title, value or identifier equals `needle`, in document order.
    public func elements(matching needle: String) -> [NSObject] {
        elements.filter { matches($0, needle) }
    }

    /// Like ``elements(matching:)``, but a selectable `Text` is counted once: an accessibility node whose parent is the
    /// text-interaction view that carries the same string is dropped in favour of that view. Any other match whose parent
    /// also matches (two genuine, nested matches) is kept.
    public func distinctElements(matching needle: String) -> [NSObject] {
        let all = elements(matching: needle)
        let identities = Set(all.map(ObjectIdentifier.init))
        return all.filter { element in !Self.isDuplicateOfTextInteractionParent(element, among: identities) }
    }

    private static func isDuplicateOfTextInteractionParent(_ element: NSObject, among identities: Set<ObjectIdentifier>) -> Bool {
        guard !isTextInteractionView(element), let parent = parent(of: element), isTextInteractionView(parent),
              identities.contains(ObjectIdentifier(parent)) else { return false }
        return string(parent, .value) == string(element, .value)
    }

    /// The first element whose identifier equals `identifier`; identifiers only, never labels.
    public func element(identifier: String) -> NSObject? {
        elements.first { Self.string($0, .identifier) == identifier }
    }

    /// Every element whose identifier equals `identifier`, in document order.
    public func elements(identifier: String) -> [NSObject] {
        elements.filter { Self.string($0, .identifier) == identifier }
    }

    /// Every element with the given role (for example `NSAccessibility.Role.menuButton.rawValue`).
    public func elements(role: String) -> [NSObject] {
        elements.filter { Self.string($0, .role) == role }
    }

    /// The text of every static-text element, in document order, each distinct element counted once.
    ///
    /// A selectable `Text` is reported both by its text-interaction view and by an accessibility node carrying the same
    /// string; an accessibility node whose parent is a text-interaction view already counted with the same string is not counted again.
    public func staticTexts() -> [String] {
        var result: [String] = []
        var counted = Set<ObjectIdentifier>()
        for element in elements(role: NSAccessibility.Role.staticText.rawValue) {
            guard let text = Self.string(element, .value), !text.isEmpty else { continue }
            if !Self.isTextInteractionView(element), let parent = Self.parent(of: element),
               Self.isTextInteractionView(parent), counted.contains(ObjectIdentifier(parent)),
               Self.string(parent, .value) == text { continue }
            counted.insert(ObjectIdentifier(element))
            result.append(text)
        }
        return result
    }

    // MARK: Readers

    /// The attribute as a string. A `String` or `NSAttributedString` is accepted; anything else (numbers, `nil`) is `nil`.
    /// Label and title are never read on the selectable-text view (see the crash rule).
    public static func string(_ object: NSObject, _ attribute: Attribute) -> String? {
        if attribute == .label || attribute == .title, isTextInteractionView(object) { return nil }
        let selector = NSSelectorFromString(attribute.rawValue)
        guard object.responds(to: selector), let value = object.perform(selector)?.takeUnretainedValue() else { return nil }
        if let text = value as? String { return text }
        if let attributed = value as? NSAttributedString { return attributed.string }
        return nil
    }

    /// The raw value attribute, for numeric values such as a switch state.
    public static func rawValue(_ object: NSObject) -> Any? {
        let selector = NSSelectorFromString(Attribute.value.rawValue)
        guard object.responds(to: selector) else { return nil }
        return object.perform(selector)?.takeUnretainedValue()
    }

    /// Whether the element reports itself enabled, `nil` when it does not answer `isAccessibilityEnabled`. The BOOL result is
    /// read through its exact C signature, which `perform` would misread.
    public static func isEnabled(_ object: NSObject) -> Bool? {
        let selector = NSSelectorFromString("isAccessibilityEnabled")
        guard object.responds(to: selector) else { return nil }
        typealias Enabled = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(object.method(for: selector), to: Enabled.self)(object, selector)
    }

    /// The object's accessibility children, `[]` when it reports none.
    public static func children(of object: NSObject) -> [NSObject] {
        let selector = NSSelectorFromString("accessibilityChildren")
        guard object.responds(to: selector),
              let children = object.perform(selector)?.takeUnretainedValue() as? [Any] else { return [] }
        return children.compactMap { $0 as? NSObject }
    }

    /// The object's accessibility parent, if it reports one.
    public static func parent(of object: NSObject) -> NSObject? {
        let selector = NSSelectorFromString("accessibilityParent")
        guard object.responds(to: selector) else { return nil }
        return object.perform(selector)?.takeUnretainedValue() as? NSObject
    }

    /// Whether the object is SwiftUI's selectable-text view, on which label and title must not be read.
    public static func isTextInteractionView(_ object: NSObject) -> Bool {
        String(describing: type(of: object)).contains("AppKitTextInteractionView")
    }

    // MARK: Frames and actions

    /// The element's frame in screen coordinates.
    public func screenFrame(of object: NSObject) -> CGRect? {
        Self.screenFrame(of: object)
    }

    /// The element's frame in `window`'s coordinates.
    public static func frame(of object: NSObject, in window: NSWindow) -> CGRect? {
        screenFrame(of: object).map { window.convertFromScreen($0) }
    }

    /// The element's frame in screen coordinates.
    public static func screenFrame(of object: NSObject) -> CGRect? {
        if let accessible = object as? any NSAccessibilityProtocol { return accessible.accessibilityFrame() }
        guard object.responds(to: NSSelectorFromString("accessibilityFrame")),
              let value = object.value(forKey: "accessibilityFrame") as? NSValue else { return nil }
        return value.rectValue
    }

    /// The element's frame in the tree's window coordinates.
    public func frame(of object: NSObject) -> CGRect? {
        guard let window else { return nil }
        return Self.frame(of: object, in: window)
    }

    /// Performs an accessibility press and reports whether the element handled it.
    @discardableResult
    public func press(_ object: NSObject) -> Bool {
        Self.press(object)
    }

    /// Performs an accessibility press and reports whether the element handled it.
    @discardableResult
    public static func press(_ object: NSObject) -> Bool {
        if let accessible = object as? any NSAccessibilityProtocol { return accessible.accessibilityPerformPress() }
        let selector = NSSelectorFromString("accessibilityPerformPress")
        guard object.responds(to: selector) else { return false }
        typealias Press = @convention(c) (AnyObject, Selector) -> Bool
        let implementation = unsafeBitCast(object.method(for: selector), to: Press.self)
        return implementation(object, selector)
    }

    // MARK: Issue reporting

    private static var issueSink: (([String]) -> Void)?
    private static var capturedIssues: [String] = []

    /// Records a test issue; while ``capturingIssues(_:)`` runs the message is collected instead.
    static func report(_ message: String, sourceLocation: SourceLocation) {
        if issueSink != nil {
            capturedIssues.append(message)
        } else {
            Issue.record(Comment(rawValue: message), sourceLocation: sourceLocation)
        }
    }

    /// Runs `body` and returns the issue messages the tree would have recorded, without recording them. For tests of the
    /// helper itself, which the guarded runner would otherwise reject as recorded issues.
    public static func capturingIssues<Result>(_ body: () throws -> Result) rethrows -> (result: Result, issues: [String]) {
        let previousSink = issueSink
        let previousIssues = capturedIssues
        issueSink = { _ in }
        capturedIssues = []
        defer {
            issueSink = previousSink
            capturedIssues = previousIssues
        }
        let result = try body()
        return (result, capturedIssues)
    }

    // MARK: Enhanced accessibility

    private static let enhancedAttribute = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
    private static var leaseCount = 0
    private static var savedEnhancedValue: Any?

    /// Whether `AXEnhancedUserInterface` is currently on for the application.
    public static var isEnhancedAccessibilityEnabled: Bool {
        (NSApplication.shared.accessibilityAttributeValue(enhancedAttribute) as? Bool) == true
    }

    /// A claim on enhanced accessibility; the previous setting returns when the last claim is released.
    @MainActor public final class EnhancedLease {
        private var isReleased = false

        fileprivate init() {}

        /// Releases the claim. Safe to call more than once.
        public func release() {
            guard !isReleased else { return }
            isReleased = true
            NativeAXTree.releaseEnhancedLease()
        }
    }

    /// Turns enhanced accessibility on until the returned lease is released. Leases nest and may overlap in any order:
    /// the setting from before the first lease returns when the last one is released.
    public static func enableEnhancedAccessibility() -> EnhancedLease {
        if leaseCount == 0 {
            savedEnhancedValue = NSApplication.shared.accessibilityAttributeValue(enhancedAttribute)
            NSApplication.shared.accessibilitySetValue(true, forAttribute: enhancedAttribute)
        }
        leaseCount += 1
        return EnhancedLease()
    }

    fileprivate static func releaseEnhancedLease() {
        leaseCount -= 1
        guard leaseCount == 0 else { return }
        // An attribute that was never set reads back as nil, which setting does not undo: restore it as off.
        NSApplication.shared.accessibilitySetValue((savedEnhancedValue as? Bool) ?? false, forAttribute: enhancedAttribute)
        savedEnhancedValue = nil
    }

    /// Runs `body` with enhanced accessibility on, restoring the previous setting afterwards, also when it throws.
    public static func withEnhancedAccessibility<Result>(_ body: () throws -> Result) rethrows -> Result {
        let lease = enableEnhancedAccessibility()
        defer { lease.release() }
        return try body()
    }

    /// Runs `body` with enhanced accessibility on, restoring the previous setting afterwards, also when it throws.
    public static func withEnhancedAccessibility<Result>(_ body: () async throws -> Result) async rethrows -> Result {
        let lease = enableEnhancedAccessibility()
        defer { lease.release() }
        return try await body()
    }
}

// MARK: - Walker

private extension NativeAXTree {
    @MainActor struct Walker {
        let limits: Limits
        let sourceLocation: SourceLocation
        var elements: [NSObject] = []
        private var seen = Set<ObjectIdentifier>()
        private var reported = false
        private var stopped = false

        init(limits: Limits, sourceLocation: SourceLocation) {
            self.limits = limits
            self.sourceLocation = sourceLocation
        }

        /// The view pre-order, each view followed by its accessibility subtree.
        mutating func walkViews(_ root: NSObject) {
            var path: [String] = []
            visitView(root, depth: 0, path: &path)
        }

        /// Accessibility children only, starting at `root`.
        mutating func walkAccessibility(_ root: NSObject) {
            var path: [String] = []
            visitAccessibility(root, depth: 0, path: &path)
        }

        private mutating func visitView(_ object: NSObject, depth: Int, path: inout [String]) {
            guard !stopped, !exceeded(depth: depth, path: path) else { return }
            path.append(String(describing: type(of: object)))
            defer { path.removeLast() }
            visitAccessibility(object, depth: 0, path: &path)
            guard let view = object as? NSView else { return }
            for subview in view.subviews where !stopped { visitView(subview, depth: depth + 1, path: &path) }
        }

        private mutating func visitAccessibility(_ object: NSObject, depth: Int, path: inout [String]) {
            guard !stopped, seen.insert(ObjectIdentifier(object)).inserted else { return }
            guard elements.count < limits.maxNodes else {
                report("more than \(limits.maxNodes) elements", path: path)
                stopped = true
                return
            }
            elements.append(object)
            guard !exceeded(depth: depth + 1, path: path) else { return }
            path.append(String(describing: type(of: object)))
            defer { path.removeLast() }
            for child in NativeAXTree.children(of: object) where !stopped { visitAccessibility(child, depth: depth + 1, path: &path) }
        }

        private mutating func exceeded(depth: Int, path: [String]) -> Bool {
            guard depth > limits.maxDepth else { return false }
            report("nesting deeper than \(limits.maxDepth)", path: path)
            return true
        }

        private mutating func report(_ reason: String, path: [String]) {
            guard !reported else { return }
            reported = true
            NativeAXTree.report("NativeAXTree bound exceeded: \(reason) at \(path.suffix(12).joined(separator: " > "))", sourceLocation: sourceLocation)
        }
    }
}
