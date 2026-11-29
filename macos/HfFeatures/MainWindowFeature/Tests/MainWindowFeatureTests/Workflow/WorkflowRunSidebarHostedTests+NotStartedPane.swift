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

        // then: the composer's lowest edge, over every element carrying its identifier, is at the design's distance from the pane
        // bottom. HarflowDesign b710856, `v2/scripts/states-run-actions.js:117,127` and `v2/styles/bundle.css:139`, state
        // `workflow-run/node-message-unavailable`: wrapper padding `--space-3` (12) + the `.hd-composer` 1 pt border + its
        // `--space-2` (8) bottom padding = 21. The design's border takes CSS layout space; the product's glass stroke overlays
        // without taking layout, so the controls measure 20, inside 21 at the unchanged tolerance of 1 in both directions.
        let frames = composerFrames(in: fixture)
        let composerBottom = try #require(frames.map(\.minY).min())
        let bottomGap = composerBottom - paneRect.minY
        let designBottom = HfRadius.Metrics.spacing12 + 1 + HfRadius.Metrics.spacing8
        #expect(bottomGap >= designBottom - 1, "The composer sits \(bottomGap) points above the pane bottom (design \(designBottom), lower limit)")
        #expect(bottomGap <= designBottom + 1, "The composer floats \(bottomGap) points above the pane bottom (design \(designBottom), upper limit)")

        // then: the same design's field leading inset is the wrapper's 12 plus the `.hd-composer` 1 pt border plus its 12 pt left
        // padding = 25 (`.hd-root *` is `box-sizing:border-box`, `bundle.css:5`; the border is `bundle.css:139`; the inline padding
        // `--space-2 --space-2 --space-2 --space-3` is in `states-run-actions.js` `composer()`, with `--space-3` 12). It is the
        // same border the 21 bottom counts. The wrapper also carries a full-width top border above its inset
        // (`border-top:1px solid var(--border)`, `states-run-actions.js:117`).
        let leadingInset = try #require(frames.map(\.minX).min()) - paneRect.minX
        let designLeading = HfRadius.Metrics.spacing12 + 1 + HfRadius.Metrics.spacing12
        #expect(abs(leadingInset - designLeading) <= 1, "The composer's leading inset is \(leadingInset) points (design \(designLeading) ±1), frames \(frames)")
        let composerTop = try #require(frames.map(\.maxY).max())
        #expect(hasFullWidthDivider(in: fixture.host, paneRect: paneRect, composerTop: composerTop),
                "No full-width divider row within 14 to 28 points above the composer top \(composerTop) in pane \(paneRect)")
    }

    /// Whether the wrapper's top border, a thin full-width line, sits 14 to 28 points above `composerTop` (window space): the
    /// border, then the wrapper's 12 point inset and the box's 8 point padding. The raster is the root hosting view's, so the
    /// pane's offset inside it is applied here. The rule is `FullWidthDividerDetector.containsLine`.
    func hasFullWidthDivider(in host: NSView, paneRect: CGRect, composerTop: CGFloat) -> Bool {
        let shot = Shot(host)
        let originX = paneRect.minX, originY = host.bounds.height - paneRect.maxY
        let columns = stride(from: 2, through: Int(paneRect.width) - 3, by: 8).map { Int((originX + CGFloat($0)) * shot.scale) }
        let top = originY + (paneRect.maxY - composerTop)
        let rows = Int(((top - 28) * shot.scale).rounded()) ... Int(((top - 14) * shot.scale).rounded())
        return FullWidthDividerDetector.containsLine(columns: columns, rows: rows) { shot.rgb(px: $0, $1) }
    }

    /// The selected pane's composer variants that keep their own approved metrics when the plain variant changes. Each one
    /// is mounted as `WorkflowSelectedSidebar` does (`isSelectedPane: true`, and `selectedFallbackComposerEdge` implies the
    /// inspector document, so the edge variant is always an inspector too).
    enum ComposerVariantGuard: String, CaseIterable, CustomTestStringConvertible, Sendable {
        /// Divider, top inset 0, 16 point outer bottom padding, and no wrapper bottom (inspector document).
        case composerEdgeInspector
        /// `usesInlineDocument` with a task and no edge: wrapper bottom 0.
        case selectedTaskInspector

        var testDescription: String { rawValue }
        var composerEdge: Bool { self == .composerEdgeInspector }

        /// Lowest composer element above the host bottom. A regression guard for values from before the plain-variant change,
        /// not a design value. `selectedTaskInspector` (12) was measured in a hosted run, the same in both appearances.
        /// `composerEdgeInspector` (28) is arithmetic and not yet measured: 0 wrapper bottom + 12 box padding + 16 outer padding;
        /// the next hosted run confirms it. The earlier measurement of 48 was the edge variant without the inspector flag, which
        /// the product never mounts.
        var pinnedBottomGap: CGFloat {
            switch self {
            case .composerEdgeInspector: 28
            case .selectedTaskInspector: 12
            }
        }
    }

    @Test(arguments: ComposerVariantGuard.allCases, [ColorScheme.light, .dark])
    func givenComposerEdgeOrInspectorVariant_whenMountedAtTheHostBottom_thenBottomGapKeepsItsMeasuredValue(
        variant: ComposerVariantGuard, appearance: ColorScheme
    ) async throws {
        // given
        let vm = WorkflowPreview.make(run: true)
        defer { vm.didDisappear() }
        let composer = WorkflowActivityMessageComposer(
            viewModel: vm, composerEdge: variant.composerEdge, selectedTaskInspector: true, isSelectedPane: true)
        let fixture = RedesignHost(
            VStack(spacing: 0) { Spacer(minLength: 0); composer }.preferredColorScheme(appearance), size: CGSize(width: 420, height: 280))
        defer { fixture.close() }

        // when
        func composerElements() -> [NSObject] {
            fixture.descendants.flatMap { fixture.elements(in: $0) }.filter { fixture.matches($0, "workflow-activity-message-composer") }
        }
        await fixture.settle { !composerElements().isEmpty }

        // then
        let gap = try #require(composerElements().compactMap(fixture.frame).map(\.minY).min())
        #expect(abs(gap - variant.pinnedBottomGap) <= 0.5, "\(variant.rawValue) \(appearance): measured bottom gap \(gap), pinned \(variant.pinnedBottomGap)")
    }

    /// The window-space frames of every pane element with the fallback composer's identifier (it may resolve to children).
    func composerFrames(in fixture: RedesignHost) -> [CGRect] {
        paneElements(in: fixture)
            .filter { fixture.matches($0, "workflow-activity-message-composer") }
            .compactMap { fixture.frame($0) }
    }
}
