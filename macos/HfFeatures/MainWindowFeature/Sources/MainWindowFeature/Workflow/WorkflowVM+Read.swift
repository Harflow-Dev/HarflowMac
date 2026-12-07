import Foundation
import HfCommon
import HfRepository
import MonitorCore

// MARK: - WorkflowReadContext

struct WorkflowReadContext {
    let runID: String?
    let loadingID: UUID
    let generation: UUID?
    var source: String { runID.map { "workflow-run:" + $0 } ?? "workflow-definitions" }

    @MainActor func isCurrent(_ vm: WorkflowVM) -> Bool {
        !Task.isCancelled && vm.selectedRun?.id == runID && vm.initialLoadingID == loadingID
            && (generation == nil || generation == vm.generationID)
    }
}

// MARK: - WorkflowVM read lifecycle

extension WorkflowVM {
    func reportReadFailure(_ message: String, source: String, retry: AlertAction) {
        readFailures[source] = message
        readRetries[source] = retry
        currentReadFailureSource = source
        refreshErrorText = message
        errorText = message
        publishViewEvent(.incident(source: source, message: message, retry: retry))
    }

    func resolveReadFailure(source: String) {
        let previous = readFailures.removeValue(forKey: source)
        readRetries.removeValue(forKey: source)
        if currentReadFailureSource == source {
            currentReadFailureSource = nil
            if errorText == previous { errorText = nil }
            if refreshErrorText == previous { refreshErrorText = nil }
        } else if currentReadFailureSource == nil, errorText == refreshErrorText || errorText == WorkflowRunPolling.staleDetailMessage {
            errorText = nil
            refreshErrorText = nil
        }
        publishViewEvent(.incidentResolved(source: source))
    }

    func retryReadFailure() {
        guard let source = currentReadFailureSource else { return }
        readRetries[source]?.action()
    }

    func refresh(generation: UUID? = nil) async {
        guard validateBuilderRuntime() else { return }
        reconnectBuilderSession()
        guard validateBuilderRuntime(), !builderDispatchPending || selectedRun != nil else { return }
        prepareMessagingSupport()
        let context = WorkflowReadContext(runID: selectedRun?.id, loadingID: initialLoadingID, generation: generation)
        if context.runID == nil {
            await refreshCatalog(context)
            return
        }
        catalogReadID = UUID()
        catalogPreparationTask?.cancel()
        catalogPreparationTask = nil
        var preparing = false
        defer { finishRunRead(context, preparing: preparing) }
        do {
            let response = try await readWorkflow(context)
            guard validateBuilderRuntime(), context.isCurrent(self) else { return }
            let state = CatalogState(raw: response)
            switch state.status {
            case .preparing: preparing = true
            case .blocked: reportReadFailure(state.reason ?? "Workflow catalog is blocked.", source: context.source, retry: readRetry(context))
            case .ready:
                try applyWorkflowRead(response, context: context)
                resolveReadFailure(source: context.source)
                requestSteeringRead()
                await refreshActivityMessageState()
            }
        } catch is CancellationError {
            // A newer poll or command refresh superseded this read; it is not a load failure.
            return
        } catch {
            guard validateBuilderRuntime(), context.isCurrent(self) else { return }
            reportReadFailure(Self.message(error), source: context.source, retry: readRetry(context))
        }
    }

    private func refreshCatalog(_ context: WorkflowReadContext) async {
        let readID = UUID()
        catalogReadID = readID
        catalogPreparationTask?.cancel()
        catalogPreparationTask = nil
        var capturedRuntime: WorkflowResponseContext?
        do {
            let runtime = try useCase.definitionContext()
            capturedRuntime = runtime
            let observation = WorkflowExternalObservation(self, context: runtime, readID: readID)
            guard useCase.isDefinitionContextCurrent(runtime) else { return }
            let response = try await useCase.command("list", options: [], positionals: [], runtime: runtime.runtime)
            guard context.isCurrent(self), catalogReadID == readID, useCase.isDefinitionContextCurrent(runtime) else { return }
            let preparation = WorkflowCatalogPreparation.start(response)
            catalogPreparationTask = preparation
            defer {
                if catalogReadID == readID { catalogPreparationTask = nil }
            }
            let catalog = try await WorkflowCatalogPreparation.value(of: preparation)
            guard context.isCurrent(self), catalogReadID == readID, useCase.isDefinitionContextCurrent(runtime) else { return }
            switch catalog {
            case .preparing: return
            case let .blocked(reason):
                reportReadFailure(reason ?? "Workflow catalog is blocked.", source: context.source, retry: readRetry(context))
            case let .ready(records):
                applyCatalog(records)
                await observeExternalDefinition(records, context: runtime, observation: observation)
                guard context.isCurrent(self), catalogReadID == readID, useCase.isDefinitionContextCurrent(runtime) else { return }
                resolveReadFailure(source: context.source)
                requestSteeringRead()
                await refreshActivityMessageState()
            }
        } catch is CancellationError {
            return
        } catch {
            guard context.isCurrent(self), catalogReadID == readID,
                  capturedRuntime.map({ useCase.isDefinitionContextCurrent($0) }) ?? true else { return }
            let failure: any Error = error is WorkflowDefinitionCatalog.ReadError
                ? StartScreenHistoryScanner.ScanError.incomplete : error
            reportReadFailure(Self.message(failure), source: context.source, retry: readRetry(context))
        }
    }

    private func applyCatalog(_ records: [WorkflowRecord]) {
        let metricStart = MonitorMetrics.begin()
        defer { MonitorMetrics.end(metricStart, stage: .workflowViewUpdate) }
        if workflows != records { workflows = records }
        if !hasLoadedWorkflowList { hasLoadedWorkflowList = true }
    }

    private func readWorkflow(_ context: WorkflowReadContext) async throws -> [String: JSONValue] {
        if let id = context.runID {
            guard WorkflowRunIdentity.isValid(id) else { throw WorkflowReadResponseError.invalidIdentity }
            return try await runPolling.load(id: id, useCase: useCase, expectedRuntime: selectedRun?.isBuilder == true ? builderRuntime : nil)
        }
        return try await useCase.command("list", options: [], positionals: [])
    }

    private func readRetry(_ context: WorkflowReadContext) -> AlertAction {
        AlertAction(title: "Refresh workflow") { [weak self] in
            guard let self, selectedRun?.id == context.runID else { return }
            Task { await self.refresh() }
        }
    }

    private func applyWorkflowRead(_ response: [String: JSONValue], context: WorkflowReadContext) throws {
        let metricStart = MonitorMetrics.begin()
        defer { MonitorMetrics.end(metricStart, stage: .workflowViewUpdate) }
        let raw = response["run"]?.objectValue ?? response
        guard raw["workflow_run_id"]?.stringValue == context.runID,
              let status = raw["status"]?.stringValue, !status.isEmpty else {
            throw WorkflowReadResponseError.invalidRun
        }
        // An unchanged 2 s poll (same run document) re-renders nothing.
        let next = WorkflowRunModel(raw: raw)
        if let checkpoint = continuationDraftContext?.interactionID,
           let receipt = next.interactionHistory.last(where: { $0.interactionID == checkpoint }),
           interactionOutcome != receipt {
            retainInteractionOutcome(receipt, draft: receipt.answeredBy == .caller && !instructions.isEmpty ? instructions : nil)
        }
        let runChanged = selectedRun != next
        if runChanged { selectedRun = next }
        let failed = selectedRun?.raw["status"]?.stringValue == nil
        if initialLoadFailed != failed { initialLoadFailed = failed }
        if runChanged { updateActivityMembership() } else { pulseNativeActivity() }
        MonitorMetrics.end(metricStart, stage: .workflowContentReady)
    }

    private func finishRunRead(_ context: WorkflowReadContext, preparing: Bool) {
        guard !preparing, context.isCurrent(self), context.runID != nil, initialLoadingKind == "run" else { return }
        initialLoadingKind = nil
        requestSteeringRead()
        initialLoadFailed = selectedRun?.raw["status"]?.stringValue == nil
    }
}

// MARK: - WorkflowReadResponseError

private enum WorkflowReadResponseError: LocalizedError {
    case invalidRun
    case invalidIdentity
    var errorDescription: String? {
        switch self {
        case .invalidRun: "Harflow returned incomplete details or a different workflow run. Refresh to try again."
        case .invalidIdentity: "This workflow link has an invalid run identifier. Select a workflow from the sidebar."
        }
    }
}

// MARK: - WorkflowUIError

enum WorkflowUIError: LocalizedError {
    case missingRun
    var errorDescription: String? { "Harflow returned no workflow run identifier." }
}
