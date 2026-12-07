#if DEBUG
import Combine
import Foundation
import HfRepository
import HfUI
import HfUtilities
import MonitorCore
import SwiftUI

// MARK: - WorkflowPreview

@MainActor
enum WorkflowPreview {
    static func make(run: Bool = false) -> WorkflowVM {
        let routing = PreviewWorkflowRouting()
        let useCase = PreviewWorkflowUseCase()
        let vm = WorkflowVM(
            useCase: useCase,
            routing: routing,
            parallel: ParallelVM(groupName: "Workflow", useCase: ParallelViewRepository(), routing: routing),
            draftStore: WorkflowDraftStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
            visibility: NullMonitorVisibility(),
            scheduler: NullScheduling()
        )
        vm.newWorkflow()
        vm.name = "code-review"
        vm.loadedName = "code-review"
        vm.savedDefinition = vm.definition
        vm.selectedNodeID = nil
        if run {
            vm.selectedRun = WorkflowRunModel(raw: [
                "workflow_run_id": .string("preview-run"),
                "name": .string("code-review"),
                "status": .string("needs_attention"),
                "attention_reason": .string("Implementation reached its attempt limit."),
                "definition": .object(vm.definition),
                "tasks": .array([
                    .object([
                        "id": .string("tests"),
                        "title": .string("Add regression coverage"),
                        "status": .string("completed"),
                        "reason": .string("Orchestrator confirmed the successful test result.")
                    ]),
                    .object(["id": .string("fix"), "title": .string("Implement the change"), "status": .string("pending")])
                ])
            ])
            useCase.run = vm.selectedRun?.raw ?? [:]
        }
        return vm
    }

    static func synchronizeRun(_ vm: WorkflowVM) {
        (vm.useCase as? PreviewWorkflowUseCase)?.run = vm.selectedRun?.raw ?? [:]
    }

    /// A run with a long input question, for the recovery banner's wrapping and the
    /// diagnostics viewport's scroll fallback. Dummy preview data only.
    static func makeLongQuestionRun() -> WorkflowVM {
        let vm = make(run: true)
        var raw = vm.selectedRun?.raw ?? [:]
        raw["input_question"] = .string(
            "The review node rejected the latest attempt because the public API of TokenStore changed, "
                + "which the original request explicitly forbids. Decide whether to instruct the implementation "
                + "node to restore the previous signature or to accept the new API and update the call sites."
        )
        vm.selectedRun = WorkflowRunModel(raw: raw)
        return vm
    }

    /// A selected agent node with no activation, for the run sidebar's not-started state.
    static func makeNotStartedNodeRun() -> WorkflowVM {
        let vm = make(run: true)
        guard let node = vm.nodes.first(where: { $0.type == "agent" }) else { return vm }
        vm.selectedNodeID = node.id
        vm.runSidebar = WorkflowRunSidebarPresentation.build(
            run: vm.selectedRun?.raw ?? [:], nodeID: node.id, attemptID: nil
        )
        return vm
    }

    /// A populated child run for the side panel: parent/root/owner links, a child-workflow
    /// invocation with its assigned request, a technical plan, and a selected node — the
    /// side panel's every disclosure has real dummy content. Preview data only.
    static func makePopulatedChildRun() -> WorkflowVM {
        let vm = make(run: true)
        var raw = vm.selectedRun?.raw ?? [:]
        raw["parent_workflow_run_id"] = .string("preview-parent-run")
        raw["root_workflow_run_id"] = .string("preview-root-run")
        raw["orchestrator_session_owner_run_id"] = .string("preview-owner-run")
        raw["prompt"] = .string("Prepare the release: update the version, run the suite, and draft the changelog.")
        raw["technical_plan"] = .string("1. Bump the version constant.\n2. Run the regression suite.\n3. Draft the changelog entry.")
        raw["repo_path"] = .string("/tmp/OrbitDesk")
        raw["created_at"] = .number(1_700_000_000)
        raw["activations"] = .array([
            .object([
                "id": .string("preview-invocation"),
                "role": .string("node"),
                "node_id": .string("implementation"),
                "status": .string("completed"),
                "invocation": .object([
                    "child_workflow_run_id": .string("preview-child-run"),
                    "workflow_name": .string("Review")
                ])
            ]),
            .object([
                "id": .string("preview-decision"),
                "role": .string("orchestrator"),
                "node_id": .string("implementation"),
                "status": .string("completed"),
                "reason": .string("Proceed to the review node after the implementation reported its task IDs.")
            ])
        ])
        vm.selectedRun = WorkflowRunModel(raw: raw)
        vm.selectedNodeID = vm.nodes.first { $0.type == "agent" }?.id
        return vm
    }
}

@MainActor
private final class PreviewWorkflowUseCase: WorkflowUseCase, @unchecked Sendable {
    private let definitionObservation = WorkflowResponseContext(
        runtime: QualificationRuntimeToken(client: CtlClient(executable: "/preview/ctl", environment: [:])), epoch: UUID()
    )
    func definitionContext() throws -> WorkflowResponseContext { definitionObservation }
    func isDefinitionContextCurrent(_ context: WorkflowResponseContext) -> Bool { context == definitionObservation }
    var run: [String: JSONValue] = [:]
    var backendIDs: [String] { ["codex", "claude", "vibe"] }
    /// Representative engine facts: claude-like with a turn cap, codex without one, vibe without model or effort.
    var backendCatalog: BackendCatalog {
        func facts(model: Bool, turn: Bool, levels: [String], gate: BackendControlFacts.ModelSelectionGate) -> BackendControlFacts {
            BackendControlFacts(
                supportsModelSelection: model, supportsTurnCap: turn,
                effort: .init(acceptsParameter: !levels.isEmpty, levels: levels), modelSelection: gate
            )
        }
        let full = ["low", "medium", "high", "xhigh"]
        return BackendCatalog(entries: [
            BackendCatalogEntry(backend: "codex", installed: true, controls: facts(model: true, turn: false, levels: full, gate: .notDeclared)),
            BackendCatalogEntry(backend: "claude", installed: true, controls: facts(model: true, turn: true, levels: full, gate: .notDeclared)),
            BackendCatalogEntry(backend: "vibe", installed: true, controls: facts(model: true, turn: true, levels: [], gate: .notReady))
        ], state: .available)
    }

    func backendCatalogPublisher() -> AnyPublisher<BackendCatalog, Never> { Just(backendCatalog).eraseToAnyPublisher() }
    func modelOptions(backend _: String) async -> [ModelOption] { [] }
    func refreshTasks() async {}
    func command(_ command: String, options _: [String], positionals _: [String], runtime _: QualificationRuntimeToken?) async throws -> [String: JSONValue] {
        command == "status" ? run : [:]
    }

    func validate(definition _: JSONValue) async throws -> [String: JSONValue] { ["valid": .bool(true)] }

    func save(name _: String, definition _: JSONValue, expectedRevision _: Int, expectedWorkflowID _: String?) async throws -> [String: JSONValue] { [:] }
}

@MainActor
private struct PreviewWorkflowRouting: WorkflowRouting {
    func showNeedsYou(itemID _: String?) {}
    func chooseDirectory() async -> String? { nil }
    func selectTask(_: String) {}
    func copyToPasteboard(_: String) -> Bool { false }
    func publishTopBar(_: GroupTopBarContent, tag _: TaskTopBarHolder.Tag) {}
    func clearTopBar(tag _: TaskTopBarHolder.Tag) {}
    func activateTopBar(tag _: TaskTopBarHolder.Tag) {}
    func deactivateTopBar(tag _: TaskTopBarHolder.Tag) {}
    func retryTopBarActivation(tag _: TaskTopBarHolder.Tag) {}
    func didSaveWorkflow(name _: String) {}
    func openWorkflowEditor(name _: String?) {}
    func openWorkflowRun(id _: String) {}
}

// MARK: - Workflow previews

#Preview("Workflow editor - light") {
    WorkflowView(WorkflowPreview.make())
        .frame(width: HfRadius.Metrics.workflowPreviewWidth, height: HfRadius.Metrics.workflowPreviewHeight)
        .preferredColorScheme(.light)
}

#Preview("Workflow editor - dark") {
    WorkflowView(WorkflowPreview.make())
        .frame(width: HfRadius.Metrics.workflowPreviewWidth, height: HfRadius.Metrics.workflowPreviewHeight)
        .preferredColorScheme(.dark)
}

#Preview("Workflow editor - narrow") {
    WorkflowView(WorkflowPreview.make())
        .frame(width: HfRadius.Metrics.workflowNarrowPreviewWidth, height: HfRadius.Metrics.workflowPreviewHeight)
}

#Preview("Workflow editor - unsaved changes") {
    let vm = WorkflowPreview.make()
    vm.updateNode("start", key: "title", value: .string("kickoff"))
    return WorkflowView(vm)
        .frame(width: HfRadius.Metrics.workflowPreviewWidth, height: HfRadius.Metrics.workflowPreviewHeight)
        .preferredColorScheme(.light)
}

#Preview("Workflow run - light") {
    WorkflowView(WorkflowPreview.make(run: true))
        .frame(width: HfRadius.Metrics.workflowPreviewWidth, height: HfRadius.Metrics.workflowPreviewHeight)
        .preferredColorScheme(.light)
}

#Preview("Workflow run - dark") {
    WorkflowView(WorkflowPreview.make(run: true))
        .frame(width: HfRadius.Metrics.workflowPreviewWidth, height: HfRadius.Metrics.workflowPreviewHeight)
        .preferredColorScheme(.dark)
}

#Preview("Workflow run - populated child sidebar") {
    WorkflowView(WorkflowPreview.makePopulatedChildRun())
        .frame(width: HfRadius.Metrics.workflowPreviewWidth, height: HfRadius.Metrics.workflowPreviewHeight)
        .preferredColorScheme(.light)
}

#Preview("Workflow run - long question") {
    WorkflowView(WorkflowPreview.makeLongQuestionRun())
        .frame(width: HfRadius.Metrics.workflowPreviewWidth, height: HfRadius.Metrics.workflowPreviewHeight)
        .preferredColorScheme(.dark)
}

#Preview("Workflow run - reduced motion") {
    WorkflowView(WorkflowPreview.make(run: true))
        .frame(width: HfRadius.Metrics.workflowPreviewWidth, height: HfRadius.Metrics.workflowPreviewHeight)
        .environment(\.hfReduceMotionOverride, true)
}
#endif
