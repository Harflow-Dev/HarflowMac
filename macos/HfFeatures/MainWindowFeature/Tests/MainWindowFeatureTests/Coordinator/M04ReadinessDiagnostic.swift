import AppKit
import Foundation
import HfTestUtilities
import Testing

// MARK: - M04ReadinessDiagnostic

/// Optional observations of seeded M04 windows. Never changes readiness, activation, scrolling or assertions.
@MainActor final class M04ReadinessDiagnostic {
    private let directory: URL
    private let name: String
    private let passingControl: Bool
    private var receipt: [String: Any]
    private static let enhanced = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")

    private init(directory: URL, state: String, size: NSSize, dark: Bool, previousAX: Any?) {
        self.directory = directory
        self.name = "\(state)-\(dark ? "dark" : "light")-\(Int(size.width))x\(Int(size.height))"
        self.passingControl = state == "shell" && !dark && size.width == 1280
        self.receipt = ["state": state, "width": size.width, "height": size.height, "dark": dark,
                   "previousAX": Self.axValue(previousAX), "pid": ProcessInfo.processInfo.processIdentifier,
                   "afterEnableAX": Self.axValue(NSApp.accessibilityAttributeValue(Self.enhanced))]
    }

    static func make(state: String, size: NSSize, dark: Bool, previousAX: Any?) -> M04ReadinessDiagnostic? {
        guard let path = ProcessInfo.processInfo.environment["HARFLOW_M04_DIAGNOSTIC_DIR"], !path.isEmpty else { return nil }
        return M04ReadinessDiagnostic(directory: URL(fileURLWithPath: path, isDirectory: true),
                                      state: state, size: size, dark: dark, previousAX: previousAX)
    }

    func record(window: NSWindow, host: NSView, landmarks: [(String, Bool)], sidebarReady: Bool, toolbarReady: Bool) async {
        let active = NSApp.isActive
        let keyOrMain = window.isKeyWindow || window.isMainWindow
        let ready = active && keyOrMain && landmarks.allSatisfy(\.1) && sidebarReady && toolbarReady
        receipt["atReadinessAX"] = Self.axValue(NSApp.accessibilityAttributeValue(Self.enhanced))
        receipt["active"] = active
        receipt["key"] = window.isKeyWindow
        receipt["main"] = window.isMainWindow
        receipt["visible"] = window.isVisible
        receipt["windowNumber"] = window.windowNumber
        receipt["hasScreen"] = window.screen != nil
        receipt["finishedLaunching"] = NSRunningApplication.current.isFinishedLaunching
        receipt["landmarks"] = landmarks.map { ["expected": $0.0, "matched": $0.1] as [String: Any] }
        receipt["sidebarReady"] = sidebarReady
        receipt["toolbarReady"] = toolbarReady
        receipt["readyAfterOriginalWait"] = ready
        receipt["hostBounds"] = NSStringFromRect(host.bounds)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if !ready || passingControl {
                receipt["ownedAXNodes"] = Self.nodes(window: window)
                receipt["ownedScrollViews"] = Self.scrolls(host)
                try writeReceipt()
                try await capture(window: window, host: host)
            }
            try writeReceipt()
        } catch {
            receipt["diagnosticError"] = String(describing: error)
            try? writeReceipt()
            // Diagnostic only: report on stderr and never fail the test.
            FileHandle.standardError.write(Data("M04 observation failed for \(name): \(error)\n".utf8))
        }
    }

    private func writeReceipt() throws {
        try JSONSerialization.data(withJSONObject: receipt, options: [.sortedKeys, .prettyPrinted])
            .write(to: directory.appendingPathComponent(name + ".json"))
    }

    private func capture(window: NSWindow, host: NSView) async throws {
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
            throw M04NativeWindowEvidence.DiagnosticFailure(reason: "host bitmap unavailable")
        }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            throw M04NativeWindowEvidence.DiagnosticFailure(reason: "host bitmap PNG encoding failed")
        }
        try data.write(to: directory.appendingPathComponent(name + "-host-bitmap.png"))
        try await M04NativeWindowEvidence.recordWithoutAsserting(window: window, name: name, directory: directory)
    }

    private static func axValue(_ value: Any?) -> [String: Any] {
        ["type": value.map { String(describing: type(of: $0)) } ?? "nil", "bool": (value as? Bool).map { $0 as Any } ?? NSNull()]
    }

    private static func string(_ object: NSObject, _ key: String) -> String? {
        let selector = NSSelectorFromString(key)
        guard object.responds(to: selector), let value = object.perform(selector)?.takeUnretainedValue() as? String else { return nil }
        return String(value.prefix(256))
    }

    private static func nodes(window: NSWindow) -> [[String: Any]] {
        var result: [[String: Any]] = []
        var visited = Set<ObjectIdentifier>()
        let roots: [NSObject] = (window.toolbar?.items.compactMap(\.view) ?? []) + [window.contentView].compactMap(\.self)
        func visit(_ object: NSObject, parent: Int?, depth: Int) {
            guard result.count < 1024, depth <= 24, visited.insert(ObjectIdentifier(object)).inserted else { return }
            let index = result.count
            var node: [String: Any] = ["index": index, "depth": depth, "type": String(describing: type(of: object))]
            node["parent"] = parent.map { $0 as Any } ?? NSNull()
            for key in ["accessibilityRole", "accessibilityIdentifier", "accessibilityLabel", "accessibilityTitle", "accessibilityValue"] {
                if let text = string(object, key) { node[key] = text }
            }
            if let accessible = object as? any NSAccessibilityProtocol { node["frame"] = NSStringFromRect(accessible.accessibilityFrame()) }
            if let view = object as? NSView { node["hidden"] = view.isHidden; node["bounds"] = NSStringFromRect(view.bounds) }
            result.append(node)
            if let view = object as? NSView { for child in view.subviews { visit(child, parent: index, depth: depth + 1) } }
            let selector = NSSelectorFromString("accessibilityChildren")
            if object.responds(to: selector), let children = object.perform(selector)?.takeUnretainedValue() as? [NSObject] {
                for child in children { visit(child, parent: index, depth: depth + 1) }
            }
        }
        for root in roots { visit(root, parent: nil, depth: 0) }
        return result
    }

    private static func scrolls(_ host: NSView) -> [[String: String]] {
        func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
        return views(host).compactMap { $0 as? NSScrollView }.prefix(16).map {
            ["frame": NSStringFromRect($0.frame), "clipBounds": NSStringFromRect($0.contentView.bounds),
             "visibleDocument": NSStringFromRect($0.documentVisibleRect),
             "documentFrame": $0.documentView.map { NSStringFromRect($0.frame) } ?? "nil"]
        }
    }
}
