import HfUI
import MonitorCore
import SwiftUI

// MARK: - WorkflowActivityMessageTarget

/// An Activity composer never silently redirects a node message to its parent run.
struct WorkflowActivityMessageTarget: Equatable, Hashable {
    let runID: String?
    let taskID: String?
    let unavailableReason: String?

    static func resolve(run: WorkflowRunModel?, sidebar: WorkflowRunSidebarPresentation) -> Self {
        guard let run else { return .init(runID: nil, taskID: nil, unavailableReason: "The workflow is not loaded.") }
        guard let activationID = sidebar.activationID,
              let activation = run.activations.first(where: { $0["id"]?.stringValue == activationID }) else {
            return .init(runID: nil, taskID: nil, unavailableReason: "This node has no issued task or child workflow to message yet.")
        }
        if let child = sidebar.childRunID, !child.isEmpty {
            let currentChild = activation["invocation"]?["child_workflow_run_id"]?.stringValue
                ?? activation["child_workflow_run_id"]?.stringValue ?? activation["workflow_run_id"]?.stringValue
            guard currentChild == child else {
                return .init(runID: nil, taskID: nil, unavailableReason: "The selected Activity target is refreshing.")
            }
            return .init(runID: child, taskID: nil, unavailableReason: nil)
        }
        if let task = sidebar.taskIDs.last, !task.isEmpty {
            guard WorkflowJSON.objects(activation["tasks"]).contains(where: { $0["task_id"]?.stringValue == task }) else {
                return .init(runID: nil, taskID: nil, unavailableReason: "The selected Activity target is refreshing.")
            }
            return .init(runID: run.id, taskID: task, unavailableReason: nil)
        }
        return .init(runID: nil, taskID: nil,
                     unavailableReason: "This node has no issued task or child workflow to message yet.")
    }

    func includes(_ message: JSONValue) -> Bool {
        guard let taskID else { return message["target"]?["kind"]?.stringValue == "workflow" }
        return message["target"]?["task_id"]?.stringValue == taskID || message["delivery_task_id"]?.stringValue == taskID
    }
}

// MARK: - WorkflowActivityMessageComposer

/// Fallback Activity footer for native, child and unavailable execution surfaces.
/// Headless conversations use the same footer inside their Parallel column.
struct WorkflowActivityMessageComposer<VM: WorkflowViewModel>: View {
    var viewModel: VM
    /// Native Activity draws its bubbles in the transcript. This footer keeps them when it is the
    /// only transcript on the surface.
    var showsBubbles = true
    /// The approved failed root keeps ordinary queueing without immediate-delivery controls.
    var queueOnly = false
    var composerEdge = false
    var selectedTaskInspector = false
    /// The selected node pane's own composer. Its plain variant (no `composerEdge`, no `selectedTaskInspector`) takes the
    /// approved insets; every other mount, including the steering footer, keeps its metrics.
    var isSelectedPane = false

    /// HarflowDesign b710856, `v2/scripts/states-run-actions.js:117,127` and `v2/styles/bundle.css:139`, state
    /// `workflow-run/node-message-unavailable`: the wrapper pads `--space-3` on every side under a full-width top border, and
    /// `.hd-composer` pads `--space-2 --space-2 --space-2 --space-3`.
    private var usesPlainSelectedPaneInsets: Bool { isSelectedPane && !composerEdge && !selectedTaskInspector }
    private var plainBoxInsets: EdgeInsets {
        EdgeInsets(top: HfRadius.Metrics.spacing8, leading: HfRadius.Metrics.spacing12,
                   bottom: HfRadius.Metrics.spacing8, trailing: HfRadius.Metrics.spacing8)
    }

    /// An existing reason ("Not called yet.") keeps its own copy; unsupported applies to an otherwise sendable target,
    /// locking with no placeholder, no hint and no Send now.
    static func boxModel(target: WorkflowActivityMessageTarget, unsupported: Bool, isBusy: Bool, queueOnly: Bool = false,
                         phaseLock: ParallelMessageLock? = nil) -> MessageBoxModel {
        let reason = phaseLock?.disabledReason
        let unsupported = unsupported && target.unavailableReason == nil && reason == nil
        return MessageBoxModel(
            canSend: target.unavailableReason == nil && reason == nil && !unsupported, canContinue: false, isBusy: isBusy,
            label: queueOnly ? "Message the orchestrator" : target.taskID == nil ? "Message the child workflow orchestrator" : "Message this node",
            hint: unsupported || queueOnly || reason != nil ? "" : "Send queues; Send now requests immediate delivery when safe",
            placeholder: reason?.text ?? (unsupported ? "" : target.unavailableReason ?? "Queue a message…"), buttonLabel: "Send",
            isLocked: reason != nil || target.unavailableReason != nil || unsupported,
            showsSendNow: reason == nil && !unsupported && !queueOnly)
    }

    var body: some View {
        let target = viewModel.activityMessageTarget
        let unsupported = viewModel.messagingUnsupported
        let submit = viewModel.activityMessageSubmitter(now: false)
        let submitNow = viewModel.activityMessageSubmitter(now: true)
        VStack(spacing: HfRadius.Metrics.zero) {
            if showsBubbles {
                WorkMessageBubblesView(bubbles: viewModel.activityMessageBubbles, onCancel: viewModel.cancelActivityMessage,
                                         isCancelDisabled: viewModel.isBusy)
            }
            if let reason = viewModel.activityMessageReadError {
                Text(reason).font(.hf(.caption)).foregroundStyle(Color.secondaryText)
            }
            if composerEdge { Divider().padding(.bottom, 4) }
            MessageBoxView(model: Self.boxModel(target: target, unsupported: unsupported, isBusy: viewModel.isBusy, queueOnly: queueOnly,
                                               phaseLock: viewModel.activityMessagePhaseLock),
                           onSubmitNow: queueOnly ? nil : submitNow,
                           isCompact: true, wrapperTopInset: composerEdge ? 0 : nil,
                           wrapperInset: usesPlainSelectedPaneInsets ? HfRadius.Metrics.spacing12 : nil,
                           showsTopDivider: usesPlainSelectedPaneInsets,
                           boxInsets: usesPlainSelectedPaneInsets ? plainBoxInsets : nil,
                           selectedTaskInspector: selectedTaskInspector) {
                submit($0)
            }
            .id(target)
        }
        .padding(.horizontal, composerEdge ? 16 : 0)
        .padding(.bottom, composerEdge ? 16 : 0)
        .accessibilityIdentifier("workflow-activity-message-composer")
        .task(id: target) { await viewModel.refreshActivityMessageState() }
    }
}

#if DEBUG
#Preview("Selected node Activity composer") {
    WorkflowActivityMessageComposer(viewModel: WorkflowPreview.make(run: true))
        .frame(width: 420)
}
#endif
