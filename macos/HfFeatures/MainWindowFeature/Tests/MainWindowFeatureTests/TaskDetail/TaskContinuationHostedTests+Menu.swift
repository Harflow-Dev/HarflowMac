import AppKit
import HfTestUtilities
import HfUI
@testable import MainWindowFeature
import SwiftUI
import Testing

// MARK: - TaskContinuationHostedTests + Menu

extension TaskContinuationHostedTests {
    /// Mount the real toolbar snapshot from the uncertain real VM, then inspect SwiftUI Menu's native items.
    func assertUncertainNativeMenu(_ fixture: HostedContinuationFixture) async throws {
        let task = try #require(fixture.vm.sut.task)
        var readActions: [String] = []
        let actions = TaskDetailToolbarActions(
            takeover: fixture.vm.sut.didTapTakeover, cancel: fixture.vm.sut.didTapCancel,
            copyResumeCommand: fixture.vm.sut.didTapCopyResumeCommand, openTask: { readActions.append($0) },
            showRawEvents: {}, toggleInspector: {}, copyTaskID: { readActions.append("id") },
            openRepository: { readActions.append("repository") }, copyRepoPath: { readActions.append("path") })
        let snapshot = TaskDetailToolbarSnapshot(fixture.vm.sut, task: task, showsInspector: false, isRightPane: true)
        let enhancedLease = NativeAXTree.enableEnhancedAccessibility()
        let controller = NSHostingController(rootView: NavigationStack {
            Text("Read-only task context").background { TaskDetailToolbar(snapshot: snapshot, actions: actions) }
        })
        controller.sceneBridgingOptions = .all
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1000, height: 600),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.makeKeyAndOrderFront(nil)
        defer { window.contentViewController = nil; window.close(); enhancedLease.release() }
        await waitUntil { window.layoutIfNeeded(); return window.toolbar?.items.isEmpty == false }
        let itemView = try #require(window.toolbar?.items.first { $0.itemIdentifier.rawValue == "task-detail.more" }?.view)
        await waitUntil { !NativeAXTree(root: itemView).elements(role: NSAccessibility.Role.menuButton.rawValue).isEmpty }
        let node = try #require(NativeAXTree(root: itemView).elements(role: NSAccessibility.Role.menuButton.rawValue).first)
        let capture = NativeMenuCapture()
        let menu = try #require(capture.open(pressing: node))
        #expect(!capture.timedOut)
        for item in menu.items where ["Stop task…", "Take over", "Copy resume command"].contains(item.title) {
            #expect(!item.isEnabled, "Uncertain Continue must suppress or disable \(item.title)")
        }
        for title in ["Copy task ID", "Open in Finder", "Copy path"] {
            let item = try #require(menu.items.first { $0.title == title })
            #expect(item.isEnabled)
            let index = try #require(menu.items.firstIndex(of: item))
            menu.performActionForItem(at: index)
        }
        #expect(readActions == ["id", "repository", "path"])
    }
}
