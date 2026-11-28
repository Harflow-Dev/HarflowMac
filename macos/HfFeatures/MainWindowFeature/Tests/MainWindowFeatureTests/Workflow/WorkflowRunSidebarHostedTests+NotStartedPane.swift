import AppKit
import HfTestUtilities
import HfUI
@testable import MainWindowFeature
import MonitorCore
import SwiftUI
import Testing

// MARK: - WorkflowRunSidebarHostedTests empty selected-node pane

/// Issue #48: a selected node without activity drew its header, placeholder and composer as one block centred in the
/// pane. Two selected-pane paths draw the placeholder, and each case names the one it guards:
///
/// - A worker node (`steeringOwnsComposer == false`) takes the inline-document path: the placeholder is the last row of
///   `WorkflowInspectorFiniteDocument`, a scroll view that fills the pane.
/// - An orchestrator-kind selection without steering takes the `ContentUnavailableView` branch of `activityRegion`
///   that bdb74cba fixed with `.frame(maxWidth: .infinity, maxHeight: .infinity)`. Only these cases fail if that frame is removed.
extension WorkflowRunSidebarHostedTests {
    enum EmptyNodePaneCase: String, CaseIterable, CustomTestStringConvertible, Sendable {
        case workerNotStarted, workerNoTaskActivityWithPicker
        case orchestratorNotStarted, orchestratorNoTaskActivity, orchestratorNoTaskActivityWithPicker

        var testDescription: String { rawValue }
        var isOrchestrator: Bool { [.orchestratorNotStarted, .orchestratorNoTaskActivity, .orchestratorNoTaskActivityWithPicker].contains(self) }
        var attemptCount: Int {
            switch self {
            case .workerNotStarted, .orchestratorNotStarted: 0
            case .orchestratorNoTaskActivity: 1
            case .workerNoTaskActivityWithPicker, .orchestratorNoTaskActivityWithPicker: 2
            }
        }

        var placeholder: String { attemptCount == 0 ? "Not started" : "No task activity" }
    }

    /// One case at one size and appearance (a `@Test` takes at most two argument collections).
    struct EmptyNodePaneRun: CustomTestStringConvertible, Sendable {
        let testCase: EmptyNodePaneCase
        let size: CGSize
        let appearance: ColorScheme

        var testDescription: String { "\(testCase.rawValue) \(Int(size.width))x\(Int(size.height)) \(appearance)" }

        static let all: [EmptyNodePaneRun] = EmptyNodePaneCase.allCases.flatMap { testCase in
            [CGSize(width: 1000, height: 620), CGSize(width: 1440, height: 900)].flatMap { size in
                [ColorScheme.light, .dark].map { EmptyNodePaneRun(testCase: testCase, size: size, appearance: $0) }
            }
        }
    }

    @Test(arguments: EmptyNodePaneRun.all)
    func givenNodeWithoutActivity_whenSelected_thenHeaderSitsAtThePaneTopAndComposerAtItsBottom(run: EmptyNodePaneRun) async throws {
        let (testCase, size, appearance) = (run.testCase, run.size, run.appearance)
        // given
        let vm = WorkflowPreview.make(run: true)
        defer { vm.didDisappear() }
        var raw = try #require(vm.selectedRun?.raw)
        let workerID = try #require(vm.nodes.first { $0.type == "agent" }?.id)
        let nodeID = testCase.isOrchestrator ? WorkflowStandalone.orchestratorID : workerID
        // A nested run is not a regular root, so selecting its orchestrator never hands the composer to steering.
        if testCase.isOrchestrator { raw["parent_workflow_run_id"] = .string("empty-pane-parent") }
        raw["activations"] = .array((0 ..< testCase.attemptCount).map { index in
            .object(["id": .string("attempt-\(index + 1)"), "role": .string(testCase.isOrchestrator ? "orchestrator" : "node"),
                     "node_id": .string(nodeID), "status": .string("completed"), "tasks": .array([])])
        })
        vm.selectedRun = WorkflowRunModel(raw: raw)
        WorkflowPreview.synchronizeRun(vm)
        vm.primaryNodeID = nodeID
        vm.selectedNodeIDs = [nodeID]
        vm.selectedNodeID = nodeID
        vm.runSidebar = WorkflowRunSidebarPresentation.build(run: raw, nodeID: nodeID, attemptID: nil)
        vm.scheduleRunSidebar()
        await vm.sidebarTask?.value
        let fixture = RedesignHost(WorkflowView(vm).preferredColorScheme(appearance), size: size)
        defer { fixture.close() }

        // when
        await fixture.settle {
            paneContains(testCase.placeholder, in: fixture) && !composerFrames(in: fixture).isEmpty
        }

        // then: the case reaches the path it names, with no activity at all.
        #expect(vm.runSidebar.attempts.count == testCase.attemptCount)
        #expect(vm.runSidebar.childRunID == nil)
        #expect(vm.nativeActivity == nil)
        #expect(vm.selectedActivity == nil)
        #expect(!vm.steeringOwnsComposer)
        #expect(vm.runSidebar.header.kind == (testCase.isOrchestrator ? .orchestrator : .worker))
        let paneView = try #require(pane(in: fixture))
        let paneRect = paneView.convert(paneView.bounds, to: nil)
        #expect(paneRect.height > size.height / 2, "The selected pane spans the run view: \(paneRect)")

        // then: the header's top edge is at the pane top inside the head's own inset (the head pads 12 points on every
        // side, and a shorter head child may sit up to as far again below the tallest child's top).
        var headerLabels = [vm.runSidebar.title, "Show workflow summary"]
        if !testCase.isOrchestrator { headerLabels.append("workflow-selected-status") }
        var headerFrames: [CGRect] = []
        for label in headerLabels {
            let element = try #require(paneElement(label, in: fixture), "header element \(label)")
            headerFrames.append(try #require(fixture.frame(element), "frame of header element \(label)"))
        }
        let headerTop = try #require(headerFrames.map(\.maxY).max())
        let headerInset = HfRadius.Metrics.spacing12
        let topGap = paneRect.maxY - headerTop
        #expect(topGap >= -1, "The header does not extend above the pane: gap \(topGap)")
        #expect(topGap <= 2 * headerInset, "The header floats \(topGap) points below the pane top (limit \(2 * headerInset))")

        // then: the composer's lowest edge, over every element carrying its identifier, is at the pane bottom, at most the
        // composer wrapper's bottom padding above it.
        let composerBottom = try #require(composerFrames(in: fixture).map(\.minY).min())
        let bottomGap = composerBottom - paneRect.minY
        let wrapperBottom = WorkflowCompactMetrics.regularWrapperBottom
        #expect(bottomGap >= -1, "The composer does not extend below the pane: gap \(bottomGap)")
        #expect(bottomGap <= wrapperBottom + 1, "The composer floats \(bottomGap) points above the pane bottom (limit \(wrapperBottom + 1))")
    }

    /// The window-space frames of every pane element with the fallback composer's identifier (it may resolve to children).
    func composerFrames(in fixture: RedesignHost) -> [CGRect] {
        paneElements(in: fixture)
            .filter { fixture.matches($0, "workflow-activity-message-composer") }
            .compactMap { fixture.frame($0) }
    }
}
