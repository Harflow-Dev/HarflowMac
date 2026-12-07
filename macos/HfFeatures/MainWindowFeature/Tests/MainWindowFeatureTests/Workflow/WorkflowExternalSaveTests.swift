import Foundation
import HfRepository
import HfTestUtilities
@testable import MainWindowFeature
import Mockable
import MonitorCore
import Testing

// MARK: - WorkflowExternalSaveTests

@MainActor
@Suite struct WorkflowExternalSaveTests {
    @Test func givenCleanSavedWorkflow_whenPublicCatalogRefreshObservesExternalSave_thenEditorAdoptsNewBaseline() async throws {
        // given
        let harness = WorkflowTests().makeVM()
        var original = try WorkflowTests().fixture("definition")
        original["workflow_id"] = .string("implement-review")
        var changed = original
        changed["description"] = .string("Saved by another editor")
        let saved = Self.record(definition: original, revision: 1)
        let externallySaved = Self.record(definition: changed, revision: 2)
        given(harness.useCase)
.command(.value("get"), options: .any, positionals: .value(["implement-review"]), runtime: .any)
            .willReturn(saved)
        given(harness.useCase)
.command(.value("list"), options: .any, positionals: .any, runtime: .any)
            .willReturn(["workflows": .array([.object(externallySaved)])])
        given(harness.useCase).validate(definition: .any).willReturn(["valid": .bool(true)])
        harness.sut.selectWorkflow(WorkflowRecord(raw: externallySaved))
        await waitUntil { harness.sut.initialLoadingKind == nil }
        #expect(harness.sut.revision == 1)
        #expect(harness.sut.definition["description"] == original["description"])

        // when
        await harness.sut.refresh()

        // then
        #expect(harness.sut.revision == 2)
        #expect(harness.sut.savedDefinition == WorkflowStandalone.normalized(changed))
        #expect(harness.sut.definition == WorkflowStandalone.normalized(changed))
        #expect(!harness.sut.hasUnsavedChanges)
        #expect(harness.sut.editorConflict == nil)
        harness.sut.didDisappear()
    }

    @Test func givenDirtySavedWorkflow_whenPublicCatalogRefreshObservesExternalSave_thenLocalDraftIsRetainedAndConflictIsShown() async throws {
        // given
        let harness = WorkflowTests().makeVM()
        var original = try WorkflowTests().fixture("definition")
        original["workflow_id"] = .string("implement-review")
        var external = original
        external["description"] = .string("Saved by another editor")
        let saved = Self.record(definition: original, revision: 1)
        let externallySaved = Self.record(definition: external, revision: 2)
        given(harness.useCase)
.command(.value("get"), options: .any, positionals: .value(["implement-review"]), runtime: .any)
            .willReturn(saved)
        given(harness.useCase)
.command(.value("list"), options: .any, positionals: .any, runtime: .any)
            .willReturn(["workflows": .array([.object(externallySaved)])])
        given(harness.useCase).validate(definition: .any).willReturn(["valid": .bool(true)])
        harness.sut.selectWorkflow(WorkflowRecord(raw: saved))
        await waitUntil { harness.sut.initialLoadingKind == nil }
        var local = harness.sut.definition
        local["description"] = .string("My unsaved change")
        harness.sut.definition = local

        // when
        await harness.sut.refresh()

        // then
        #expect(harness.sut.definition["description"] == .string("My unsaved change"))
        #expect(harness.sut.savedDefinition == WorkflowStandalone.normalized(original))
        #expect(harness.sut.revision == 1)
        #expect(harness.sut.hasUnsavedChanges)
        #expect(harness.sut.editorConflict != nil)
        harness.sut.didDisappear()
    }

    @Test(arguments: ["unchanged", "unrelated", "same-revision", "older-revision", "replacement", "deleted"])
    func givenExistingEditor_whenCatalogDoesNotProveNewerSameIdentitySave_thenEditorBaselineIsPreserved(_ observation: String) async throws {
        // given
        let harness = WorkflowTests().makeVM()
        var original = try WorkflowTests().fixture("definition")
        original["workflow_id"] = .string("implement-review")
        let saved = Self.record(definition: original, revision: 4)
        var observed: [[String: JSONValue]]
        switch observation {
        case "unchanged":
            observed = [saved]
        case "unrelated":
            observed = [saved, Self.record(id: "other", definition: original, revision: 20)]
        case "same-revision":
            var divergent = original
            divergent["description"] = .string("Unexpected content at revision four")
            observed = [Self.record(definition: divergent, revision: 4)]
        case "older-revision":
            observed = [Self.record(definition: original, revision: 3)]
        case "replacement":
            observed = [Self.record(id: "implement-review", workflowID: "replacement-id", definition: original, revision: 5)]
        default:
            observed = []
        }
        given(harness.useCase)
.command(.value("get"), options: .any, positionals: .value(["implement-review"]), runtime: .any)
            .willReturn(saved)
        given(harness.useCase)
.command(.value("list"), options: .any, positionals: .any, runtime: .any)
            .willReturn(["workflows": .array(observed.map(JSONValue.object))])
        harness.sut.selectWorkflow(WorkflowRecord(raw: saved))
        await waitUntil { harness.sut.initialLoadingKind == nil }
        let baseline = harness.sut.savedDefinition

        // when
        await harness.sut.refresh()

        // then
        #expect(harness.sut.revision == 4)
        #expect(harness.sut.savedDefinition == baseline)
        #expect(harness.sut.definition == baseline)
        if observation == "unchanged" || observation == "unrelated" {
            #expect(harness.sut.editorConflict == nil)
        }
        harness.sut.didDisappear()
    }

    @Test func givenMalformedExternalDefinition_whenCatalogObservesNewerRevision_thenEditorDoesNotAdoptIt() async throws {
        // given
        let harness = WorkflowTests().makeVM()
        var original = try WorkflowTests().fixture("definition")
        original["workflow_id"] = .string("implement-review")
        let saved = Self.record(definition: original, revision: 1)
        let malformed = Self.record(definition: ["workflow_id": .string("implement-review"), "nodes": .array([.string("bad node")])], revision: 2)
        given(harness.useCase)
.command(.value("get"), options: .any, positionals: .value(["implement-review"]), runtime: .any)
            .willReturn(saved)
        given(harness.useCase)
.command(.value("list"), options: .any, positionals: .any, runtime: .any)
            .willReturn(["workflows": .array([.object(malformed)])])
        given(harness.useCase).validate(definition: .any).willReturn(["valid": .bool(false)])
        harness.sut.selectWorkflow(WorkflowRecord(raw: saved))
        await waitUntil { harness.sut.initialLoadingKind == nil }
        let baseline = harness.sut.savedDefinition

        // when
        await harness.sut.refresh()

        // then
        #expect(harness.sut.revision == 1)
        #expect(harness.sut.savedDefinition == baseline)
        #expect(harness.sut.definition == baseline)
        #expect(harness.sut.editorConflict != nil)
        #expect(!harness.sut.canSave)
        harness.sut.didDisappear()
    }

    @Test(arguments: ["runtime", "epoch", "aba"])
    func givenEditorLoadedUnderPriorContext_whenNewPublicCatalogReadCompletes_thenPriorDraftIsPreserved(_ transition: String) async throws {
        // given
        let owner = WorkflowExternalSaveContextOwner(context: Self.context("runtime-a"))
        let harness = WorkflowTests().makeVM(definitionContextProvider: { owner.context },
                                             isDefinitionContextCurrent: { owner.isCurrent($0) })
        var original = try WorkflowTests().fixture("definition")
        original["workflow_id"] = .string("implement-review")
        var external = original
        external["description"] = .string("External revision")
        let saved = Self.record(definition: original, revision: 1)
        let externallySaved = Self.record(definition: external, revision: 2)
        given(harness.useCase)
.command(.value("get"), options: .any, positionals: .value(["implement-review"]), runtime: .any)
            .willReturn(saved)
        given(harness.useCase)
.command(.value("list"), options: .any, positionals: .any, runtime: .any)
            .willReturn(["workflows": .array([.object(externallySaved)])])
        given(harness.useCase).validate(definition: .any).willReturn(["valid": .bool(true)])
        harness.sut.selectWorkflow(WorkflowRecord(raw: saved))
        await waitUntil { harness.sut.initialLoadingKind == nil }
        let baseline = harness.sut.savedDefinition
        var local = harness.sut.definition
        local["description"] = .string("Valid local draft")
        harness.sut.definition = local
        let runtimeA = owner.context.runtime
        let contextB = Self.context(transition == "runtime" ? "runtime-b" : "runtime-a")

        // when
        if transition == "aba" {
            owner.set(contextB)
            owner.set(Self.context("runtime-a"))
        } else {
            owner.set(contextB)
        }
        #expect(owner.context.runtime == (transition == "runtime" ? contextB.runtime : runtimeA))
        await harness.sut.refresh()

        // then
        #expect(harness.sut.revision == 1)
        #expect(harness.sut.savedDefinition == baseline)
        #expect(harness.sut.definition["description"] == .string("Valid local draft"))
        #expect(harness.sut.hasUnsavedChanges)
        #expect(harness.sut.editorConflict != nil)
        #expect(!harness.sut.canSave)
        harness.sut.didDisappear()
    }

    @Test(arguments: ["edit", "selection", "disappear"])
    func givenCatalogReadInFlight_whenEditorChanges_thenLateResponseCannotReplaceCurrentDraft(_ action: String) async throws {
        // given
        var original = try WorkflowTests().fixture("definition")
        original["workflow_id"] = .string("implement-review")
        var external = original
        external["description"] = .string("External revision")
        let saved = Self.record(definition: original, revision: 1)
        let externallySaved = Self.record(definition: external, revision: 2)
        let responses = WorkflowExternalSaveResponseGate()
        let other = Self.record(id: "other", definition: original, revision: 1)
        let harness = makeControlledVM(records: ["implement-review": saved, "other": other], responses: responses)
        harness.sut.selectWorkflow(WorkflowRecord(raw: saved))
        await waitUntil { harness.sut.initialLoadingKind == nil }
        let refresh = Task { await harness.sut.refresh() }
        await waitUntil { responses.count == 1 }

        // when
        switch action {
        case "edit":
            var local = harness.sut.definition
            local["description"] = .string("Local edit during read")
            harness.sut.definition = local
        case "selection":
            harness.sut.selectWorkflow(WorkflowRecord(raw: Self.record(id: "other", definition: original, revision: 1)))
            await waitUntil { harness.sut.loadedName == "other" }
        default:
            harness.sut.didDisappear()
        }
        responses.finish(["workflows": .array([.object(externallySaved)])])
        await refresh.value

        // then
        if action == "edit" {
            #expect(harness.sut.definition["description"] == .string("Local edit during read"))
            #expect(harness.sut.revision == 1)
        } else if action == "selection" {
            #expect(harness.sut.loadedName == "other")
            #expect(harness.sut.definition == WorkflowStandalone.normalized(original))
        } else {
            #expect(harness.sut.revision == 1)
            #expect(harness.sut.definition == WorkflowStandalone.normalized(original))
        }
        harness.sut.didDisappear()
    }

    nonisolated static func record(id: String = "implement-review", workflowID: String = "implement-review",
                                   definition: [String: JSONValue], revision: Int) -> [String: JSONValue] {
        var definition = definition
        definition["workflow_id"] = .string(workflowID)
        return ["name": .string(id), "workflow_id": .string(workflowID),
                "revision": .number(Double(revision)), "definition": .object(definition)]
    }

    private nonisolated static func context(_ runtime: String) -> WorkflowResponseContext {
        WorkflowResponseContext(runtime: QualificationRuntimeToken(client: CtlClient(executable: "/fixture/" + runtime, environment: [:])),
                                epoch: UUID())
    }

    private func makeControlledVM(
        records: [String: [String: JSONValue]], responses: WorkflowExternalSaveResponseGate
    ) -> (sut: WorkflowVM, useCase: ControlledExternalSaveUseCase) {
        let useCase = ControlledExternalSaveUseCase(records: records, responses: responses, context: Self.context("runtime-a"))
        let sut = WorkflowVM(
            useCase: useCase, routing: MockWorkflowRouting(), parallel: ParallelVMTests().makeSUT().sut,
            draftStore: WorkflowDraftStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
            visibility: FakeMonitorVisibility(), scheduler: CapturingScheduler()
        )
        return (sut, useCase)
    }
}

private final class WorkflowExternalSaveContextOwner: @unchecked Sendable {
    private let lock = NSLock()
    private var value: WorkflowResponseContext
    var context: WorkflowResponseContext { lock.withLock { value } }
    init(context: WorkflowResponseContext) { self.value = context }
    func set(_ context: WorkflowResponseContext) { lock.withLock { value = context } }
    func isCurrent(_ context: WorkflowResponseContext) -> Bool { lock.withLock { value == context } }
}

private final class WorkflowExternalSaveResponseGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<[String: JSONValue], Never>?
    private var calls = 0
    var count: Int { lock.withLock { calls } }

    func read() async -> [String: JSONValue] {
        await withCheckedContinuation { continuation in
            lock.withLock {
                self.continuation = continuation
                calls += 1
            }
        }
    }

    func finish(_ response: [String: JSONValue]) {
        let pending = lock.withLock { () -> CheckedContinuation<[String: JSONValue], Never>? in
            defer { continuation = nil }
            return continuation
        }
        pending?.resume(returning: response)
    }
}

@MainActor
private final class ControlledExternalSaveUseCase: WorkflowUseCase, @unchecked Sendable {
    private let records: [String: [String: JSONValue]]
    private let responses: WorkflowExternalSaveResponseGate
    private let context: WorkflowResponseContext
    var backendIDs: [String] { [] }

    init(records: [String: [String: JSONValue]], responses: WorkflowExternalSaveResponseGate, context: WorkflowResponseContext) {
        self.records = records
        self.responses = responses
        self.context = context
    }

    func definitionContext() throws -> WorkflowResponseContext { context }
    func isDefinitionContextCurrent(_ candidate: WorkflowResponseContext) -> Bool { candidate == context }

    func command(_ command: String, options _: [String], positionals: [String], runtime _: QualificationRuntimeToken?) async throws -> [String: JSONValue] {
        if command == "get", let id = positionals.first { return records[id] ?? [:] }
        if command == "list" { return await responses.read() }
        return [:]
    }

    func validate(definition _: JSONValue) async throws -> [String: JSONValue] { ["valid": .bool(true)] }
    func save(name _: String, definition _: JSONValue, expectedRevision _: Int, expectedWorkflowID _: String?) async throws -> [String: JSONValue] { [:] }
    func refreshTasks() async {}
    func modelOptions(backend _: String) async -> [ModelOption] { [] }
}
