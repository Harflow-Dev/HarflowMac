import AppKit
import HfRepository
import HfTestUtilities
import HfUI
@testable import MainWindowFeature
import Mockable
import MonitorCore
import SwiftUI
import Testing

// MARK: - WorkflowValidationHostedTests external saves

@MainActor
extension WorkflowValidationHostedTests {
    @Test func givenCleanWorkflow_whenExternalSaveArrives_thenHostedCanvasShowsUpdatedDefinition() async throws {
        // given
        let harness = WorkflowTests().makeVM()
        var definition = try WorkflowTests().fixture("definition")
        definition["workflow_id"] = .string("implement-review")
        let initial = WorkflowExternalSaveTests.record(definition: definition, revision: 1)
        var changedDefinition = definition
        var nodes = WorkflowJSON.objects(definition["nodes"])
        if let index = nodes.firstIndex(where: { $0["id"]?.stringValue == "plan" }) {
            nodes[index]["title"] = .string("External Plan")
        }
        changedDefinition["nodes"] = .array(nodes.map(JSONValue.object))
        let changed = WorkflowExternalSaveTests.record(definition: changedDefinition, revision: 2)
        given(harness.useCase)
.command(.value("get"), options: .any, positionals: .value(["implement-review"]), runtime: .any)
            .willReturn(initial)
        given(harness.useCase)
.command(.value("list"), options: .any, positionals: .any, runtime: .any)
            .willReturn(["workflows": .array([.object(changed)])])
        given(harness.useCase).validate(definition: .any).willReturn(["valid": .bool(true)])
        harness.sut.selectWorkflow(WorkflowRecord(raw: initial))
        await waitUntil { harness.sut.initialLoadingKind == nil }
        let fixture = RedesignHost(VStack {
            WorkflowView(harness.sut)
            WorkflowValidationStatus(viewModel: harness.sut)
        }.frame(width: 1000, height: 620), size: CGSize(width: 1000, height: 620))
        defer { fixture.close(); harness.sut.didDisappear() }

        // when
        NSApp.activate(ignoringOtherApps: true)
        fixture.window.makeKeyAndOrderFront(nil)
        await waitUntil(timeout: 5) { NSApp.isActive && fixture.window.isKeyWindow }
        await harness.sut.refresh()
        await fixture.settle { fixture.hasElement(containing: "External Plan") }

        // then
        #expect(harness.sut.revision == 2)
        #expect(harness.sut.definition["nodes"] == changedDefinition["nodes"])
        #expect(fixture.hasElement(containing: "External Plan"))
        #expect(harness.sut.editorConflict == nil)
    }

    @Test func givenDirtyWorkflow_whenExternalSaveArrives_thenHostedEditorShowsConflictAndKeepsSaveDisabled() async throws {
        // given
        let harness = WorkflowTests().makeVM()
        var definition = try WorkflowTests().fixture("definition")
        definition["workflow_id"] = .string("implement-review")
        var external = definition
        external["description"] = .string("Saved by another editor")
        let initial = WorkflowExternalSaveTests.record(definition: definition, revision: 1)
        let changed = WorkflowExternalSaveTests.record(definition: external, revision: 2)
        given(harness.useCase)
.command(.value("get"), options: .any, positionals: .value(["implement-review"]), runtime: .any)
            .willReturn(initial)
        given(harness.useCase)
.command(.value("list"), options: .any, positionals: .any, runtime: .any)
            .willReturn(["workflows": .array([.object(changed)])])
        given(harness.useCase).validate(definition: .any).willReturn(["valid": .bool(true)])
        harness.sut.selectWorkflow(WorkflowRecord(raw: initial))
        await waitUntil { harness.sut.initialLoadingKind == nil }
        var local = harness.sut.definition
        local["description"] = .string("My unsaved edit")
        harness.sut.definition = local
        let fixture = RedesignHost(VStack {
            WorkflowView(harness.sut).saveButton
            WorkflowValidationStatus(viewModel: harness.sut)
        }
.padding()
.frame(width: 1000, height: 620), size: CGSize(width: 1000, height: 620))
        defer { fixture.close(); harness.sut.didDisappear() }

        // when
        NSApp.activate(ignoringOtherApps: true)
        fixture.window.makeKeyAndOrderFront(nil)
        await waitUntil(timeout: 5) { NSApp.isActive && fixture.window.isKeyWindow }
        let refresh = Task { await harness.sut.refresh() }
        await refresh.value
        let conflict = try #require(harness.sut.editorConflict)
        await fixture.settle { fixture.hasElement(containing: conflict) && fixture.element("Save copy and reload") != nil }

        // then
        #expect(harness.sut.definition["description"] == .string("My unsaved edit"))
        #expect(!harness.sut.canSave)
        #expect(fixture.hasElement(containing: "Your unsaved draft is preserved"))
        let reload = try #require(fixture.element("Save copy and reload"))
        #expect(fixture.string(reload, "accessibilityLabel") == "Save copy and reload")
        let save = try #require(fixture.element("Save"))
        try #require(save.responds(to: NSSelectorFromString("isAccessibilityEnabled")))
        let enabled = try #require(save.value(forKey: "accessibilityEnabled") as? NSNumber)
        #expect(!enabled.boolValue)
    }

}
