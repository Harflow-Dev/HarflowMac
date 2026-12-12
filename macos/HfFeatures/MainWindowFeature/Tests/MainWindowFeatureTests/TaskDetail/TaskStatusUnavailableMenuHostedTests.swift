import AppKit
import HfRepository
import HfTestUtilities
import HfUI
@testable import MainWindowFeature
import MonitorCore
import SwiftUI
import Testing

// MARK: - TaskStatusUnavailableHostedTests + Menu

extension TaskStatusUnavailableHostedTests {
    @Test func givenMountedUnavailableStatus_whenMoreMenuOpens_thenOnlyReadOnlyCommandsRemain() async throws {
        // given — the real VM has retained task data but its latest status attempt failed.
        let fixtures = TaskDetailVMTests.Fixtures()
        let fixture = TaskDetailVMTests().makeSUT(chrome: .standalone, fixtures: fixtures)
        let task = try #require(TaskInfo(.object([
            "task_id": .string("abc12345"), "backend": .string("claude"), "status": .string("running"),
            "repo_path": .string("/fixture/repository"), "session_id": .string("fixture-session"),
            "resume_command": .string("fixture resume command"),
            "spawned_by": .string("parent"), "live_input": .bool(true)
        ])))
        let parent = try #require(TaskInfo(.object(["task_id": .string("parent"), "backend": .string("claude"), "status": .string("running")])))
        fixture.detailBox.value = task
        fixture.snapshotBox.value = task
        fixtures.taskProvider.value = { $0 == "parent" ? parent : task }
        fixtures.ancestorsBox.value = [parent]
        fixtures.statusReadProvider.value = { _ in .init(revision: 2, task: nil) }
        var invoked: [String] = []
        let actions = TaskDetailToolbarActions(
            takeover: { invoked.append("terminal") }, cancel: { invoked.append("stop") },
            copyResumeCommand: { invoked.append("resume") }, openTask: { invoked.append($0) },
            showRawEvents: {}, toggleInspector: {}, copyTaskID: { invoked.append(task.taskID) },
            openRepository: { invoked.append("finder") }, copyRepoPath: { invoked.append("path") }
        )
        let enhancedLease = NativeAXTree.enableEnhancedAccessibility()
        let root = UnavailableMenuHarness(sut: fixture.sut, actions: actions)
        let controller = NSHostingController(rootView: root)
        controller.sceneBridgingOptions = .all
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1000, height: 600),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        defer { fixture.sut.didDisappear(); window.contentViewController = nil; window.close(); enhancedLease.release() }
        fixture.sut.didAppear()
        fixture.tasksSubject.send([task])
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        await waitUntil {
            window.layoutIfNeeded()
            return fixture.sut.isStatusUnavailable && window.toolbar?.items.contains { $0.itemIdentifier.rawValue == "task-detail.more" } == true
        }
        #expect(fixture.sut.openParentTaskID == "parent")
        let more = try #require(window.toolbar?.items.first { $0.itemIdentifier.rawValue == "task-detail.more" }?.view)
        await waitUntil { !NativeAXTree(root: more).elements(role: NSAccessibility.Role.menuButton.rawValue).isEmpty }
        let node = try #require(NativeAXTree(root: more).elements(role: NSAccessibility.Role.menuButton.rawValue).first)

        // when — open the actual SwiftUI Menu through its accessibility press and read the native menu it tracks.
        let capture = NativeMenuCapture()
        let menu = try #require(capture.open(pressing: node))
        #expect(!capture.timedOut)

        let entries = menu.items.filter { !$0.isSeparatorItem }
        let commands = entries.filter { $0.title != Format.repoName(task.repoPath) }

        // then — no Stop, Terminal or resume command is present, while retained navigation stays usable.
        #expect(commands.map(\.title) == ["Open parent task", "Copy task ID", "Open in Finder", "Copy path"])
        for command in commands {
            #expect(command.isEnabled)
            menu.performActionForItem(at: try #require(menu.items.firstIndex(of: command)))
        }
        #expect(invoked == ["parent", task.taskID, "finder", "path"])
    }
}

private struct UnavailableMenuHarness: View {
    @State var sut: TaskDetailVM
    let actions: TaskDetailToolbarActions
    var body: some View {
        NavigationStack {
            Text("Retained activity").background {
                if let task = sut.task {
                    TaskDetailToolbar(snapshot: TaskDetailToolbarSnapshot(sut, task: task, showsInspector: false, isRightPane: true), actions: actions)
                }
            }
        }
    }
}
