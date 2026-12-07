import Foundation
import HfRepository
@testable import MainWindowFeature
import MonitorCore

// MARK: - WorkflowUseCase definition context test defaults

extension WorkflowUseCase {
    func definitionContext() throws -> WorkflowResponseContext {
        WorkflowResponseContext(
            runtime: QualificationRuntimeToken(client: CtlClient(executable: "/fixture/ctl", environment: [:])),
            epoch: WorkflowDefinitionContextTestEpoch.value
        )
    }

    func isDefinitionContextCurrent(_ context: WorkflowResponseContext) -> Bool {
        guard let current = try? definitionContext() else { return false }
        return current == context
    }
}

private enum WorkflowDefinitionContextTestEpoch {
    static let value = UUID()
}
