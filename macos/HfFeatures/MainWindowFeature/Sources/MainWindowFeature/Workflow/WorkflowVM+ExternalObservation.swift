import Foundation
import HfRepository
import MonitorCore

// MARK: - WorkflowExternalObservation

/// One read's immutable editor fence; equality of definitions alone does not fence edit/undo races.
struct WorkflowExternalObservation {
    let draftID: UUID
    let loadID: UUID
    let editID: UUID
    let generation: UUID
    let catalogReadID: UUID
    let name: String
    let loadedName: String
    let definition: [String: JSONValue]
    let baseline: [String: JSONValue]
    let revision: Int
    let context: WorkflowResponseContext
    let completion: WorkflowDraftCompletion?
    let selectedNodes: Set<String>
    let primaryNode: String?
    let selectedEdge: String?
    let conflict: String?

    @MainActor init?(_ vm: WorkflowVM, context: WorkflowResponseContext, readID: UUID) {
        guard vm.canObserveExternalDefinition, vm.editorDefinitionContext == context else { return nil }
        self.draftID = vm.draftID
        self.loadID = vm.editorLoadID
        self.editID = vm.editorEditID
        self.generation = vm.generationID
        self.catalogReadID = readID
        self.name = vm.name
        self.loadedName = vm.loadedName
        self.definition = vm.definition
        self.baseline = vm.savedDefinition
        self.revision = vm.revision
        self.context = context
        self.completion = WorkflowDraftCompletion.completed[vm.draftID]
        self.selectedNodes = vm.selectedNodeIDs
        self.primaryNode = vm.selectedNodeID
        self.selectedEdge = vm.selectedEdgeID
        self.conflict = vm.editorConflict
    }

    @MainActor func matches(_ vm: WorkflowVM) -> Bool {
        let current = WorkflowDraftCompletion.completed[draftID]
        return !Task.isCancelled && vm.canObserveExternalDefinition
            && vm.draftID == draftID && vm.editorLoadID == loadID && vm.editorEditID == editID
            && vm.generationID == generation && vm.catalogReadID == catalogReadID
            && vm.name == name && vm.loadedName == loadedName && vm.definition == definition
            && vm.savedDefinition == baseline && vm.revision == revision
            && vm.editorConflict == conflict
            && vm.editorDefinitionContext == context && vm.useCase.isDefinitionContextCurrent(context)
            && vm.selectedNodeIDs == selectedNodes && vm.selectedNodeID == primaryNode && vm.selectedEdgeID == selectedEdge
            && completion?.name == current?.name && completion?.revision == current?.revision
            && completion?.submitted == current?.submitted && completion?.saved == current?.saved
    }
}

// MARK: - WorkflowVM external definition observation

extension WorkflowVM {
    var canObserveExternalDefinition: Bool {
        isEditing && selectedRun == nil && !loadedName.isEmpty && initialLoadingKind == nil && !initialLoadFailed
            && !isBusy && !checkingEditorBaseline && !draftPersistenceSuspended && !validationSuspended
            && builderSession == nil && !builderDispatchPending && !isRefining && refinementContext == nil
            && !showsGenerateSheet && nodeDragSnapshot == nil
            && (WorkflowDraftCompletion.completed[draftID]?.revision ?? revision) <= revision
    }

    func observeExternalDefinition(_ records: [WorkflowRecord], context: WorkflowResponseContext,
                                   observation: WorkflowExternalObservation?) async {
        guard !retainChangedDefinitionContext(context), let observation, observation.matches(self) else { return }
        guard let record = records.first(where: { $0.id == observation.loadedName }) else {
            retainExternalDefinitionConflict(unreadable: true)
            return
        }
        let saved = observation.baseline
        let preparation = Task.detached { WorkflowExternalDefinition.prepare(record, baseline: saved) }
        let prepared = await withTaskCancellationHandler { await preparation.value } onCancel: { preparation.cancel() }
        guard observation.matches(self) else { return }
        guard let prepared else {
            retainExternalDefinitionConflict(unreadable: true)
            return
        }
        let candidate = prepared.definition
        let baseline = prepared.baseline
        if record.workflowID == baseline["workflow_id"]?.stringValue,
           record.revision == observation.revision, candidate == baseline { return }
        guard editorConflict == nil, !hasUnsavedChanges,
              !record.workflowID.isEmpty, record.workflowID == baseline["workflow_id"]?.stringValue,
              record.revision > observation.revision else {
            retainExternalDefinitionConflict()
            return
        }
        do {
            let validation = try await useCase.validate(definition: .object(candidate))
            guard observation.matches(self) else { return }
            guard validation["valid"]?.boolValue == true else {
                retainExternalDefinitionConflict(unreadable: true)
                return
            }
            adoptExternalDefinition(record, definition: candidate)
        } catch {
            guard observation.matches(self) else { return }
            retainExternalDefinitionConflict(unreadable: true)
        }
    }

    private func retainChangedDefinitionContext(_ context: WorkflowResponseContext) -> Bool {
        guard canObserveExternalDefinition, let loadedContext = editorDefinitionContext, loadedContext != context,
              !useCase.isDefinitionContextCurrent(loadedContext) else { return false }
        retainExternalDefinitionConflict(unreadable: true)
        return true
    }

    private func retainExternalDefinitionConflict(unreadable: Bool = false) {
        let message = unreadable
            ? "The current saved workflow could not be read. It may have been deleted. Your unsaved draft is preserved."
            : "The saved workflow changed or was replaced. Your unsaved draft is preserved. "
                + "Save a copy and reload to reconcile it with the current version."
        if editorConflict != message { editorConflict = message }
    }

    private func adoptExternalDefinition(_ record: WorkflowRecord, definition candidate: [String: JSONValue]) {
        draftWriteTask?.cancel()
        draftWriteTask = nil
        draftPersistenceSuspended = true
        validationSuspended = true
        resetEditHistory()
        canonicalValidationDefinition = nil
        canonicalValidationSource = nil
        savedDefinition = candidate
        revision = record.revision
        definition = candidate
        // Keep every still-valid selection; stale nodes and edges cannot address the new graph.
        let validNodes = Set(nodes.map(\.id) + standaloneNodes.map(\.id) + [WorkflowStandalone.orchestratorID])
        selectedNodeIDs.formIntersection(validNodes)
        if let selectedNodeID, !validNodes.contains(selectedNodeID) { self.selectedNodeID = WorkflowStandalone.orchestratorID }
        if let selectedEdgeID, !edges.contains(where: { $0.id == selectedEdgeID }) { self.selectedEdgeID = nil }
        connectionSourceID = nil
        validationSuspended = false
        draftPersistenceSuspended = false
        scheduleValidation()
        persistDraft()
    }
}

// MARK: - WorkflowExternalDefinition

private enum WorkflowExternalDefinition {
    /// Shape checks distinguish a complete definition from a catalog summary before public validation.
    nonisolated static func prepare(
        _ record: WorkflowRecord, baseline: [String: JSONValue]
    ) -> (definition: [String: JSONValue], baseline: [String: JSONValue])? {
        guard !Task.isCancelled, record.revision > 0, record.raw["revision"]?.doubleValue == Double(record.revision),
              !record.workflowID.isEmpty, record.definition["orchestrator"]?.objectValue != nil,
              let nodes = record.definition["nodes"]?.arrayValue, !nodes.isEmpty,
              let connections = record.definition["connections"]?.arrayValue,
              nodes.allSatisfy({ $0.objectValue != nil }), connections.allSatisfy({ $0.objectValue != nil }),
              record.definition["workflow_id"]?.stringValue == record.workflowID else { return nil }
        let identifiers = nodes.compactMap { $0["id"]?.stringValue }
        guard identifiers.count == nodes.count, Set(identifiers).count == nodes.count,
              identifiers.allSatisfy({ !$0.isEmpty }),
              nodes.allSatisfy({ $0["type"]?.stringValue?.isEmpty == false }) else { return nil }
        if let onDemand = record.definition["on_demand_nodes"],
           onDemand.arrayValue?.allSatisfy({ $0.objectValue != nil }) != true { return nil }
        guard !Task.isCancelled else { return nil }
        return (WorkflowStandalone.normalized(record.definition), WorkflowStandalone.normalized(baseline))
    }
}
