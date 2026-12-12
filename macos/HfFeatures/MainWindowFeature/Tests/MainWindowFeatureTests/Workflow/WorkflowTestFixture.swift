import Combine
import Foundation
import HfRepository
@testable import MainWindowFeature
import Mockable
import MonitorCore

@MainActor
extension WorkflowTests {
    func makeVM(qualification: QualificationFixture = QualificationFixture(gated: false),
                session: QualificationSession? = nil,
                runtime: QualificationRuntimeToken? = nil,
                runtimeProvider: (@Sendable () -> QualificationRuntimeToken)? = nil,
                definitionContextProvider: (@Sendable () -> WorkflowResponseContext)? = nil,
                isDefinitionContextCurrent: @escaping @Sendable (WorkflowResponseContext) -> Bool = { _ in true })
        -> (sut: WorkflowVM, useCase: MockWorkflowUseCase) {
        let useCase = MockWorkflowUseCase()
        useCase.stubBackendCatalog(definitionContextProvider: definitionContextProvider,
                                   isDefinitionContextCurrent: isDefinitionContextCurrent)
        given(useCase).qualificationSession().willReturn(session ?? QualificationSession(repository: qualification))
        let routing = MockWorkflowRouting()
        given(useCase).validate(definition: .any).willReturn(["valid": .bool(true)])
        given(useCase).backendIDs.willReturn(["codex", "claude"])
        given(useCase).modelOptions(backend: .any).willReturn([])
        given(useCase).agentUsageSnapshot.willReturn(.init())
        given(useCase).agentUsagePublisher().willReturn(Just(.init()).eraseToAnyPublisher())
        given(useCase).callerApprovalBackends.willReturn([])
        given(useCase).recordAgentUsage(.any, acknowledgementID: .any).willReturn()
        given(useCase).refreshTasks().willReturn()
        if let runtimeProvider {
            // A provider closure registered once lets a test change the runtime later; re-stubbing is unreliable.
            given(useCase).activityRuntime().willProduce { runtimeProvider() }
        } else {
            given(useCase).activityRuntime().willReturn(runtime ?? QualificationRuntimeToken(client: CtlClient(executable: "/fixture/ctl", environment: [:])))
        }
        given(useCase).activity(runID: .any, executionID: .any, intent: .any, runtime: .any).willProduce { runID, executionID, _, _ in
            WorkflowActivityPage(raw: ["workflow_run_id": .string(runID), "execution_id": .string(executionID),
                                      "events": .array([]), "has_more": .bool(false)], runID: runID, executionID: executionID)!
        }
        given(routing).chooseDirectory().willReturn(nil)
        given(routing).selectTask(.any).willReturn()
        given(routing).didSaveWorkflow(name: .any).willReturn()
        given(routing).openWorkflowEditor(name: .any).willReturn()
        let store = WorkflowDraftStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let vm = WorkflowVM(useCase: useCase, routing: routing, parallel: ParallelVMTests().makeSUT().sut, draftStore: store,
                visibility: FakeMonitorVisibility(), scheduler: CapturingScheduler())
        return (vm, useCase)
    }

}
