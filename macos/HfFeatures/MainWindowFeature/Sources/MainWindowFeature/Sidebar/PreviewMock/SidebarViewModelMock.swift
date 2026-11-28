//
//  SidebarViewModelMock.swift
//  MainWindowFeature
//

#if DEBUG

import Foundation
import HfCommon
import HfRepository
import HfUI
import MonitorCore
import SwiftUI

// MARK: - SidebarViewModelMock

/// Preview mock for `SidebarView`.
@MainActor
@Observable
final class SidebarViewModelMock: SidebarViewModel {
    var appAppearance: AppAppearance = .system
    func didSelectAppearance(_ appearance: AppAppearance) { appAppearance = appearance }

    var sections: [SidebarSection]
    var savedWorkflows: [WorkflowRecord] = []
    var needsYouBadge: NeedsYouBadge = .count(3, atLeast: false)
    var listErrorMessage: String?
    var emptyStateMessage: String?
    var showsLoadingSkeleton: Bool
    var isConnected: Bool
    var connectionLine: String
    var backendTabs: [BackendTab]
    var selectedBackend: String
    var catalogUnavailableNote: String?
    var searchQuery: String
    var selection: MonitorDestination?
    /// Dummy preview inputs (Phase 1, §8): history surfaces, the workflow error line, and tap
    /// counters so render previews and tests can show and drive every state. No production data.
    var taskHistoryState: HistoryLoadingState
    var workflowHistoryState: HistoryLoadingState
    var workflowErrorMessage: String?
    var runtimeSetupState: RuntimeSetupState
    /// Preview and test input: a contract or capability gate shows although the runtime is ready.
    var forcesSetupGate = false
    var showsSetupGate: Bool { !runtimeSetupState.isReady || forcesSetupGate }
    var storeNeedsAttention = false
    /// Preview and test input: the task store gate blocks creation although the sidebar body shows.
    var forcesCreationBlocked = false
    var creationBlock: SidebarCreationBlock? {
        if !runtimeSetupState.isReady { return .setup }
        if forcesCreationBlocked { return .store }
        return showsSetupGate ? .setup : nil
    }

    /// Preview and test input: the refresh note leads the list.
    var showsRefreshNote = false
    var refreshRetryTapCount = 0
    func didTapRetryRefresh() { refreshRetryTapCount += 1 }
    var runtimeSetupTapCount = 0
    var newSessionTapCount = 0
    var loadOlderTasksTapCount = 0
    var loadOlderWorkflowsTapCount = 0

    init(
        sections: [SidebarSection] = SidebarViewModelMock.defaultSections,
        listErrorMessage: String? = nil,
        emptyStateMessage: String? = nil,
        showsLoadingSkeleton: Bool = false,
        isConnected: Bool = true,
        connectionLine: String = "connected · harflow-ctl",
        backendTabs: [BackendTab] = [.all, BackendTab(id: "claude", isNotFound: false), BackendTab(id: "codex", isNotFound: false)],
        selectedBackend: String = "all",
        catalogUnavailableNote: String? = nil,
        searchQuery: String = "",
        selection: MonitorDestination? = nil,
        taskHistoryState: HistoryLoadingState = HistoryLoadingState(),
        workflowHistoryState: HistoryLoadingState = HistoryLoadingState(),
        workflowErrorMessage: String? = nil,
        runtimeSetupState: RuntimeSetupState = .ready
    ) {
        self.sections = sections
        self.listErrorMessage = listErrorMessage
        self.emptyStateMessage = emptyStateMessage
        self.showsLoadingSkeleton = showsLoadingSkeleton
        self.isConnected = isConnected
        self.connectionLine = connectionLine
        self.backendTabs = backendTabs
        self.selectedBackend = selectedBackend
        self.catalogUnavailableNote = catalogUnavailableNote
        self.searchQuery = searchQuery
        self.selection = selection
        self.taskHistoryState = taskHistoryState
        self.workflowHistoryState = workflowHistoryState
        self.workflowErrorMessage = workflowErrorMessage
        self.runtimeSetupState = runtimeSetupState
    }

    /// A Running tree (expanded, with a running child), a parallel run and finished Today/Earlier rows.
    static var defaultSections: [SidebarSection] {
        let groupTasks = [
            TaskInfo(.object(["task_id": .string("g1"), "backend": .string("claude"), "status": .string("running"), "group": .string("review-bot")]))!,
            TaskInfo(.object(["task_id": .string("g2"), "backend": .string("codex"), "status": .string("completed"), "group": .string("review-bot")]))!
        ]
        return [
            SidebarSection(bucket: .running, items: [
                .task(TaskRowModel(
                    id: "abc123", backend: "claude", title: "Fix the login bug", status: .running, repoName: "repo",
                    ageText: "", indent: 0, subTaskSummary: "1 sub-task",
                    startedAt: .now.addingTimeInterval(-42), hasChildren: true, isExpanded: true, guides: []
                )),
                .task(TaskRowModel(
                    id: "abc123-child", backend: "codex", title: "Write the migration", status: .running, repoName: "repo",
                    ageText: "", indent: 1, startedAt: .now.addingTimeInterval(-10),
                    hasChildren: false, isExpanded: true, guides: [.last]
                )),
                .group(Lineage.sections(groupTasks).parallel[0])
            ]),
            SidebarSection(bucket: .today, items: [
                .task(TaskRowModel(
                    id: "def456", backend: "codex", title: "Refactor the parser", status: .completed, repoName: "repo",
                    ageText: "3h", indent: 0, startedAt: nil
                ))
            ]),
            SidebarSection(bucket: .earlier, items: [
                .task(TaskRowModel(
                    id: "ghi789", backend: "vibe", title: "Bump dependencies", status: .failed, repoName: "app",
                    ageText: "2d", indent: 0, startedAt: nil
                ))
            ])
        ]
    }

    func didAppear() {}
    func didDisappear() {}
    func didChangeSearchQuery(_ text: String) { searchQuery = text }
    func didSelectBackendFilter(_ backend: String) { selectedBackend = backend }
    func didSelect(_ destination: MonitorDestination?) { selection = destination }
    func didTapNewSession() { newSessionTapCount += 1 }
    func didTapRuntimeSetup() { runtimeSetupTapCount += 1 }
    func didToggleExpansion(taskID: String) {}
    func didPressMoveCommand(_ direction: MoveCommandDirection) {}
    func didTapLoadMoreTasks() { loadOlderTasksTapCount += 1 }
    func didTapLoadMoreWorkflows() { loadOlderWorkflowsTapCount += 1 }
}

#endif
