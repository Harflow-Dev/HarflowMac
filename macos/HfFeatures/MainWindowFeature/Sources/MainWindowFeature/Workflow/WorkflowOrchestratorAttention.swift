import MonitorCore

// MARK: - WorkflowOrchestratorAttention

/// Display-only attention evidence; never an execution status or command permission.
enum WorkflowOrchestratorAttention: Equatable {
    case none
    case runNeedsYou
    case needsYou

    static func make(run: WorkflowRunModel, awaitingCaller: Bool? = nil) -> Self {
        guard !run.isBuilder, run.status != "cancelling",
              !WorkflowGoalPresentation.terminalRunStatuses.contains(run.status) else { return .none }
        let waiting = awaitingCaller ?? (run.raw["steering_summary"]?["state"]?.stringValue == "awaiting_caller"
            && WorkflowSteeringPresentation.hasPositiveHold(run.raw))
        if waiting { return .needsYou }
        return (run.raw["approval_summary"]?["pending_count"]?.intValue ?? 0) > 0 ? .runNeedsYou : .none
    }

    var label: String? {
        switch self {
        case .none: nil
        case .runNeedsYou: "Run needs you"
        case .needsYou: "Needs you"
        }
    }

    var replacesRunningMetadata: Bool { self == .needsYou }
}
