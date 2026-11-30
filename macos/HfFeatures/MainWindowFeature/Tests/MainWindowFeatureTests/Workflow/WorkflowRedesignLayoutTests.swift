import AppKit
import HfTestUtilities
import HfUI
@testable import MainWindowFeature
import MonitorCore
import SwiftUI
import Testing

// MARK: - WorkflowRedesignLayoutTests

/// Native hosted layout checks, complementary to the redesign's screenshot acceptance.
@MainActor @Suite(.serialized) struct WorkflowRedesignLayoutTests {
    @Test(arguments: [ColorScheme.light, .dark])
    func givenOnDemandEditor_whenHostedAtReferenceSize_thenStandaloneBarIsContiguousAndAccessible(appearance: ColorScheme) async throws {
        // given
        let vm = WorkflowOnDemandPreview.make(orchestrator: true)
        let fixture = RedesignHost(WorkflowView(vm).preferredColorScheme(appearance), size: CGSize(width: 1440, height: 900))
        defer { vm.didDisappear(); fixture.close() }
        await fixture.settle { fixture.element("Standalone nodes, outside the workflow path") != nil }

        // then
        #expect(fixture.element("Always present") != nil)
        #expect(fixture.element("Add on-demand node") != nil)
        #expect(fixture.element("API researcher, pending") != nil)
        #expect(fixture.element("Input to API researcher") == nil)
        let standalone = try #require(fixture.element("Standalone nodes, outside the workflow path"))
        let bar = try #require(fixture.frame(standalone))
        let canvas = try #require(fixture.canvasScroll)
        let canvasFrame = canvas.convert(canvas.bounds, to: fixture.window.contentView)
        #expect(bar.maxY >= canvasFrame.minY - 2, "Standalone bar must touch the canvas column without a detached panel gap")
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func givenOnDemandRun_whenSelectingNode_thenCallListShowsNewestFirstAndOpenTask(appearance: ColorScheme) async throws {
        // given
        let vm = WorkflowOnDemandPreview.make(run: true, status: "succeeded")
        let fixture = RedesignHost(WorkflowView(vm).preferredColorScheme(appearance), size: CGSize(width: 1440, height: 900))
        defer { vm.didDisappear(); fixture.close() }
        await fixture.settle { fixture.element("Standalone nodes, outside the workflow path") != nil }

        // when
        vm.selectedNodeID = nil
        await vm.sidebarTask?.value
        vm.selectStandalone("preview-run:research")
        await vm.sidebarTask?.value
        await waitForCallRows(in: fixture)

        // then
        #expect(fixture.element("Runs only when the orchestrator calls it, one call at a time.") != nil)
        // The call list lives in the inspector document (ae337f06): its selectors are NSButtons in one scroll view.
        let selectors = fixture.descendants
.compactMap { $0 as? NSButton }
            .filter { $0.accessibilityIdentifier().hasPrefix("workflow-call-selector-") }
        let newest = selectors.filter { $0.title.hasPrefix("Call 2 ") }
        let oldest = selectors.filter { $0.title.hasPrefix("Call 1 ") }
        #expect(newest.count == 1 && oldest.count == 1, "one selector each: \(selectors.map(\.title))")
        let call2 = try #require(newest.first)
        let call1 = try #require(oldest.first)
        let scroll = try #require(call2.enclosingScrollView, "inspector document scroll view")
        #expect(call1.enclosingScrollView === scroll)
        #expect(scroll !== fixture.canvasScroll)
        #expect(call2.convert(call2.bounds, to: nil).minY > call1.convert(call1.bounds, to: nil).minY, "The newest call is listed first")
        var seen = Set<String>()
        // The same traversal and matching as `fixture.element(_:)`, which reaches the SwiftUI nodes.
        let headings = fixture.descendants.flatMap { fixture.elements(in: $0) }.filter { element in
            guard fixture.matches(element, "CALLS"), let frame = fixture.frame(element) else { return false }
            return seen.insert("CALLS\(frame)").inserted
        }
        #expect(headings.count == 1)
        let heading = try #require(headings.first.flatMap { fixture.frame($0) })
        let centre = CGPoint(x: heading.midX, y: heading.midY)
        #expect(scroll.convert(scroll.bounds, to: nil).contains(centre))
        // The heading sits directly in the shared document: no scroll view nested inside it holds the heading. The search
        // stays inside `scroll`, because the default run sidebar stays mounted at opacity 0 under the selected pane and its
        // own scroll views overlap this position.
        let nested = fixture.descendants
.compactMap { $0 as? NSScrollView }
            .filter { $0 !== scroll && $0.isDescendant(of: scroll) && $0.convert($0.bounds, to: nil).contains(centre) }
        #expect(nested.isEmpty, "nested scroll views over CALLS: \(nested)")
        #expect(fixture.element("Open task") != nil)
        let first = try #require(callRow("Call 2 · Done", in: fixture))
        let second = try #require(callRow("Call 1 · Done", in: fixture))
        let firstFrame = try #require(fixture.frame(first))
        let secondFrame = try #require(fixture.frame(second))
        #expect(firstFrame.minY > secondFrame.minY, "The newest call is listed first")
    }

    /// The call rows of the on-demand pane: the row text carries the status and a duration that varies, so match by containment.
    private func callRow(_ text: String, in fixture: RedesignHost) -> NSObject? {
        fixture.descendants.flatMap { fixture.elements(in: $0) }.first { element in
            ["accessibilityLabel", "accessibilityTitle", "accessibilityValue"].contains {
                fixture.string(element, $0)?.contains(text) == true
            }
        }
    }

    private func waitForCallRows(in fixture: RedesignHost) async {
        await fixture.settle {
            fixture.element("CALLS") != nil && callRow("Call 2", in: fixture) != nil && callRow("Call 1", in: fixture) != nil
        }
    }

    @Test
    func givenOnDemandPreviewCaptureDirectory_whenHosted_thenCapturesLightAndDarkEditorAndRunViews() async throws {
        // given
        guard let directory = ProcessInfo.processInfo.environment["HARFLOW_ON_DEMAND_CAPTURE_DIR"], !directory.isEmpty else { return }
        let url = URL(fileURLWithPath: directory, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)

        // when / then
        for (appearance, suffix, run, orchestrator) in [
            (ColorScheme.light, "editor-orchestrator-light", false, true),
            (.dark, "editor-orchestrator-dark", false, true),
            (.light, "editor-node-light", false, false),
            (.dark, "editor-node-dark", false, false),
            (.light, "run-calls-light", true, false),
            (.dark, "run-calls-dark", true, false)
        ] {
            let vm = WorkflowOnDemandPreview.make(run: run, orchestrator: orchestrator, status: run ? "running" : "succeeded")
            if !run { vm.isEditing = true }
            let fixture = RedesignHost(WorkflowView(vm).preferredColorScheme(appearance), size: CGSize(width: 1440, height: 900), appearance: appearance)
            defer { vm.didDisappear(); fixture.close() }
            await fixture.settle { fixture.element("Standalone nodes, outside the workflow path") != nil }
            if run {
                vm.selectStandalone("preview-run:research")
                await vm.sidebarTask?.value
                await waitForCallRows(in: fixture)
            }
            await fixture.settle { fixture.hasStableRenderedFrame }
            try fixture.capturePNG(to: url.appendingPathComponent(suffix + ".png"))
        }

        // Start and End have empty inspectors; retain dark evidence that the panel still fills its column.
        let boundaryVM = WorkflowOnDemandPreview.make(run: false, orchestrator: true, status: "succeeded")
        boundaryVM.isEditing = true
        let boundaryFixture = RedesignHost(
            WorkflowView(boundaryVM).preferredColorScheme(.dark),
            size: CGSize(width: 1440, height: 900), appearance: .dark
        )
        defer { boundaryVM.didDisappear(); boundaryFixture.close() }
        await boundaryFixture.settle { boundaryFixture.element("Standalone nodes, outside the workflow path") != nil }
        for (id, suffix) in [("start", "editor-start-dark"), ("end", "editor-end-dark")] {
            boundaryVM.selectNode(id)
            await boundaryFixture.settle { boundaryFixture.hasStableRenderedFrame }
            try boundaryFixture.capturePNG(to: url.appendingPathComponent(suffix + ".png"))
        }

        // Builder previews use the generated draft as the canvas source while retaining
        // the source graph for context. Capture the populated canvas and read-only inspector.
        for (appearance, suffix) in [(ColorScheme.light, "builder-light"), (.dark, "builder-dark")] {
            let builderVM = WorkflowOnDemandPreview.make()
            let sourceDefinition = builderVM.definition
            builderVM.selectedRun = WorkflowRunModel(raw: [
                "workflow_run_id": .string("preview-builder"), "name": .string("code-review"),
                "kind": .string("builder"), "status": .string("completed"),
                "editing_definition": .object(sourceDefinition),
                "builder_draft": .object(sourceDefinition)
            ])
            WorkflowPreview.synchronizeRun(builderVM)
            builderVM.selectStandalone("research")
            let builderFixture = RedesignHost(
                WorkflowView(builderVM).preferredColorScheme(appearance),
                size: CGSize(width: 1440, height: 900), appearance: appearance
            )
            defer { builderVM.didDisappear(); builderFixture.close() }
            await builderFixture.settle {
                builderFixture.element("Standalone nodes, outside the workflow path") != nil
                    && builderFixture.element("When to call") != nil
            }
            await builderFixture.settle { builderFixture.hasStableRenderedFrame }
            try builderFixture.capturePNG(to: url.appendingPathComponent(suffix + ".png"))
        }
    }

    @Test(arguments: ["", "Keep the existing changes."], [ColorScheme.light, .dark])
    func givenCompactRecovery_whenLaidOutAtRest_thenResumeAndInstructionsFitInsideExistingCap(answer: String, appearance: ColorScheme) async throws {
        // given
        let vm = WorkflowPreview.make(run: true)
        let question = "Scheduling is paused."
        vm.selectedRun = WorkflowRunModel(raw: ["workflow_run_id": .string("compact-recovery"),
                                               "status": .string("needs_attention"), "interaction_owner": .string("monitor"),
                                               "attention_reason": .string(question), "input_question": .string(question)])
        vm.instructions = answer
        let fixture = RedesignHost(
            RecoveryOverlayTestHarness(viewModel: vm)
                .preferredColorScheme(appearance), size: CGSize(width: 900, height: 700)
        )
        defer { vm.didDisappear(); fixture.close() }
        await fixture.settle { fixture.element("Resume") != nil && fixture.recoveryTextView != nil }

        // when: inspect the initial viewport without issuing any scroll action.
        let editor = try #require(fixture.recoveryTextView)
        let editorScroll = try #require(editor.enclosingScrollView)
        let outer = fixture.descendants.compactMap { $0 as? NSScrollView }.first { $0 !== editorScroll }
        let viewport = outer.map { $0.contentView.convert($0.contentView.bounds, to: nil) }
            ?? fixture.host.convert(fixture.host.bounds, to: nil)

        // then
        if let outer { #expect(abs(outer.contentView.bounds.origin.y) < 1) }
        for label in ["Extra attempts: 0", "Resume"] {
            let control = try #require(fixture.element(label))
            let frame = try #require(fixture.frame(control))
            #expect(viewport.insetBy(dx: -1, dy: -1).contains(frame), "Compact recovery action must be visible at rest: \(label)")
        }
        #expect(viewport.insetBy(dx: -1, dy: -1).contains(editorScroll.convert(editorScroll.bounds, to: nil)))
        #expect(editor.string == answer)
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func givenNativeRecoveryEditor_whenAnswerGrowsAndClears_thenHeightGrowsWithinExistingLimits(appearance: ColorScheme) async throws {
        // given
        let vm = WorkflowPreview.make(run: true)
        vm.instructions = ""
        let fixture = RedesignHost(
            VStack {
                WorkflowRecoveryEditor(text: Binding(get: { vm.instructions }, set: { vm.instructions = $0 }))
                Spacer()
            }.preferredColorScheme(appearance), size: CGSize(width: 400, height: 300)
        )
        defer { vm.didDisappear(); fixture.close() }
        await fixture.settle { fixture.descendants.contains { ($0 as? NSTextView)?.isEditable == true } }
        await fixture.settle {
            abs((fixture.recoveryTextView?.enclosingScrollView?.bounds.height ?? 0)
                - HfRadius.Metrics.recoveryEditorMinimumHeight) < 1
        }
        let emptyHeight = try #require(fixture.recoveryTextView?.enclosingScrollView?.bounds.height)
        #expect(abs(emptyHeight - HfRadius.Metrics.recoveryEditorMinimumHeight) < 1)

        // when
        vm.instructions = "First instruction.\nSecond instruction.\nThird instruction.\nFourth instruction."
        await fixture.settle {
            (fixture.recoveryTextView?.enclosingScrollView?.bounds.height ?? 0) > emptyHeight + 1
        }
        let wrappedHeight = try #require(fixture.recoveryTextView?.enclosingScrollView?.bounds.height)
        #expect(fixture.recoveryTextView?.string == vm.instructions)
        vm.instructions = String(repeating: "Preserve the existing public interface and inspect the resulting behavior.\n", count: 20)
        await fixture.settle {
            abs((fixture.recoveryTextView?.enclosingScrollView?.bounds.height ?? 0)
                - HfRadius.Metrics.recoveryEditorMaximumHeight) < 1
        }

        // then
        #expect(wrappedHeight > emptyHeight)
        #expect(wrappedHeight <= HfRadius.Metrics.recoveryEditorMaximumHeight)
        let editor = try #require(fixture.recoveryTextView)
        let scroll = try #require(editor.enclosingScrollView)
        #expect(abs(scroll.bounds.height - HfRadius.Metrics.recoveryEditorMaximumHeight) < 1)
        #expect(editor.string == vm.instructions)
        #expect(editor.bounds.height > scroll.contentView.bounds.height)

        // when / then: shrinking the same bound editor releases the added height.
        vm.instructions = ""
        await fixture.settle {
            abs((fixture.recoveryTextView?.enclosingScrollView?.bounds.height ?? 0) - emptyHeight) < 1
                && fixture.recoveryTextView?.string.isEmpty == true
        }
        #expect(abs((fixture.recoveryTextView?.enclosingScrollView?.bounds.height ?? 0) - emptyHeight) < 1)
        #expect(fixture.recoveryTextView?.string.isEmpty == true)
    }

    @Test(arguments: [700.0, 1200.0], [ColorScheme.light, .dark])
    func givenEditor_whenTrayRendersAtEditorWidths_thenRolesStayOnOneScrollableRowOutsideCanvas(width: Double, appearance: ColorScheme) async throws {
        // given
        let vm = WorkflowPreview.make()
        vm.connectionSourceID = "start"
        let fixture = RedesignHost(WorkflowView(vm).preferredColorScheme(appearance), size: CGSize(width: width, height: 700))
        defer { vm.didDisappear(); fixture.close() }
        await fixture.settle { fixture.element("Workflow nodes") != nil && fixture.canvasScroll != nil }
        vm.didDisappear()
        vm.connectionSourceID = "start"
        await fixture.settle { fixture.element("Cancel connection") != nil && !fixture.trayRowScrolls().isEmpty }

        // when
        let scroll = try #require(fixture.canvasScroll)
        let viewport = scroll.contentView.convert(scroll.contentView.bounds, to: nil)
        let tray = try #require(fixture.element("Workflow nodes"))
        let trayFrame = try #require(fixture.frame(tray))
        let chips = try WorkflowRole.palette.map { role in
            let title = WorkflowRole.title(role)
            return try #require(fixture.elements(in: tray).first { fixture.matches($0, title) })
        }
        let frames = try chips.map { try #require(fixture.frame($0)) }

        // then
        #expect(chips.count == 8)
        let nativeScrollInsets = scroll.bounds.width - scroll.contentView.bounds.width
        let minimumViewport = WorkflowInspectorWidth.canvasMinimumWidth - nativeScrollInsets
        #expect(viewport.width >= minimumViewport,
                "The canvas retains its 400-point pane minus its tokenized padding and measured native scroll border")
        #expect(trayFrame.maxY <= viewport.minY + 1, "Tray chrome must reserve real height below the native scroll region")
        let candidates = fixture.trayRowScrolls()
        try #require(candidates.count == 1, "Exactly one scroll view hosts the tray row")
        let rowScroll = candidates[0]
        let documentView = try #require(rowScroll.documentView)
        let documentFrame = documentView.convert(documentView.bounds, to: nil)
        for (chip, frame) in zip(chips, frames) {
            #expect(frame.width > 0 && frame.height > 0)
            #expect(frame.minY >= trayFrame.minY - 1 && frame.maxY <= trayFrame.maxY + 1)
            #expect(documentFrame.insetBy(dx: -1, dy: -1).contains(frame), "Every role is reachable by scrolling the row")
            #expect(!viewport.intersects(frame))
            #expect(fixture.string(chip, "accessibilityRole") != NSAccessibility.Role.button.rawValue,
                    "A drag-only role must not acquire an insertion button")
        }
        #expect((frames.map(\.midY).max() ?? 0) - (frames.map(\.midY).min() ?? 0) < 1, "All eight roles share one row")
        if width == 700 {
            #expect(frames.contains { $0.maxX > trayFrame.maxX + 1 }, "At the narrow width the row overflows and scrolls")
            #expect(rowScroll.hasHorizontalScroller)
            #expect(documentView.frame.width > rowScroll.contentView.bounds.width)
            let clip = rowScroll.contentView
            let trailing = try #require(frames.indices.max { frames[$0].maxX < frames[$1].maxX })
            clip.scroll(to: NSPoint(x: documentView.frame.maxX - clip.bounds.width, y: 0))
            rowScroll.reflectScrolledClipView(clip)
            await fixture.settle { fixture.frame(chips[trailing]).map { $0.maxX <= trayFrame.maxX + 1 } ?? false }
            let lastFrame = try #require(fixture.frame(chips[trailing]))
            let visible = clip.convert(clip.bounds, to: nil)
            #expect(visible.insetBy(dx: -1, dy: -1).contains(lastFrame), "The last role is reachable by scrolling to the trailing end")
        }
        for label in ["Zoom out", "Reset zoom, currently 100 percent", "Zoom in"] {
            let control = try #require(fixture.element(label))
            let frame = try #require(fixture.frame(control))
            #expect(viewport.insetBy(dx: -1, dy: -1).contains(frame))
            #expect(!trayFrame.intersects(frame))
        }
        #expect(fixture.element("Workflow is valid") == nil)
        let cancel = try #require(fixture.element("Cancel connection"))
        #expect(fixture.press(cancel))
        await waitUntil { vm.connectionSourceID == nil }
    }

    @Test(arguments: [CGSize(width: 400, height: 300), CGSize(width: 900, height: 700)], [ColorScheme.light, .dark])
    func givenLongRecovery_whenViewportIsCapped_thenEveryExistingControlCanBeReached(size: CGSize, appearance: ColorScheme) async throws {
        // given: only test-local input fields already defined by the real run contract.
        let vm = WorkflowPreview.make(run: true)
        var raw = try #require(vm.selectedRun?.raw)
        raw["status"] = .string("needs_input")
        raw["execution_contract"] = .string("delegation")
        raw["interaction_owner"] = .string("monitor")
        raw["input_decision_id"] = .string("review-consent")
        raw["optional_review_skip_available"] = .bool(true)
        raw["exhausted_retry_edges"] = .array([.object(["edge_id": .string("retry")])])
        raw["input_question"] = .string(String(repeating: "Choose whether to restore the original public interface before continuing. ", count: 16))
        vm.selectedRun = WorkflowRunModel(raw: raw)
        vm.instructions = String(repeating: "Restore the original interface.\nKeep existing callers compatible.\n", count: 12)
        vm.additionalAttempts = 3
        let fixture = RedesignHost(
            RecoveryOverlayTestHarness(viewModel: vm).preferredColorScheme(appearance), size: size
        )
        defer { vm.didDisappear(); fixture.close() }
        await fixture.settle { fixture.element("Resume") != nil }

        // when
        let editor = try #require(fixture.descendants.compactMap { $0 as? NSTextView }.first { $0.isEditable })
        let panel = try #require(fixture.descendants.compactMap { $0 as? WorkflowRecoveryPanelRootView }.first)
        let outer = try #require(fixture.descendants.compactMap { $0 as? NSScrollView }.first {
            $0 !== editor.enclosingScrollView && $0.isDescendant(of: panel)
        })
        let document = try #require(outer.documentView)
        let viewport = outer.contentView.convert(outer.contentView.bounds, to: nil)

        // then
        let panelMaximumHeight = size.height - 2 * HfRadius.Metrics.recoveryPanelInset
        #expect(outer.bounds.height <= panelMaximumHeight + 1)
        #expect(editor.string == vm.instructions, "Long multiline answers retain their complete content")
        let editorScroll = try #require(editor.enclosingScrollView)
        #expect(editorScroll.bounds.height >= HfRadius.Metrics.recoveryEditorMinimumHeight - 1)
        #expect(editorScroll.bounds.height <= HfRadius.Metrics.recoveryEditorMaximumHeight + 1)
        #expect(editor.bounds.height > editorScroll.contentView.bounds.height, "A long answer remains internally scrollable")
        for label in ["Extra attempts: 3", "Continue with one more retry", "Proceed without optional reviewer", "Resume"] {
            let control = try #require(fixture.element(label), "Missing real recovery control: \(label)")
            let frame = try #require(fixture.frame(control))
            #expect(frame.width > 0 && frame.height > 0)
            #expect(frame.minX >= viewport.minX - 1 && frame.maxX <= viewport.maxX + 1,
                    "Narrow recovery controls must wrap without horizontal clipping")
            let contentFrame = document.convert(frame, from: nil)
            document.scrollToVisible(contentFrame)
            outer.reflectScrolledClipView(outer.contentView)
            fixture.host.layoutSubtreeIfNeeded()
            let visible = outer.contentView.convert(outer.contentView.bounds, to: nil)
            let reached = try #require(fixture.frame(control))
            #expect(visible.insetBy(dx: -1, dy: -1).contains(reached), "Recovery control must be reachable by native scrolling: \(label)")
        }
        #expect(fixture.element("Waiting for the first node") == nil)
    }
}

private struct RecoveryOverlayTestHarness<VM: WorkflowViewModel>: View {
    let viewModel: VM
    @State private var presentation = WorkflowRecoveryOverlayPresentation()
    @State private var focusRequest = WorkflowRecoveryFocusRequest()

    var body: some View {
        WorkflowRecoveryOverlayHost(viewModel: viewModel, presentation: $presentation,
                                    focusRequest: $focusRequest, onExplicitClose: {})
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - RedesignHost

@MainActor final class RedesignHost {
    let host: NSHostingView<AnyView>
    let window: NSWindow
    /// The scratch store behind `.defaultAppStorage` for everything mounted here, so a production view's
    /// `@AppStorage` (the Graph/List mode) never writes the host's standard domain. A test that injects its
    /// own `.defaultAppStorage` on the mounted view overrides it, because the innermost value wins.
    let scratch = ScratchDefaults(label: "RedesignHost")
    private let previousEnhancedInterface: Any?
    private var previousCaptureSignature: [UInt8]?

    init(_ view: some View, size: CGSize, appearance: ColorScheme? = nil) {
        _ = NSApplication.shared
        self.previousEnhancedInterface = NSApplication.shared.accessibilityAttributeValue(
            NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        )
        NSApplication.shared.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
        self.host = NSHostingView(rootView: AnyView(view.withPresentationContext().defaultAppStorage(scratch.defaults)))
        self.window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        if let appearance {
            window.appearance = NSAppearance(named: appearance == .dark ? .darkAqua : .aqua)
        }
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.frame = CGRect(origin: .zero, size: size)
        window.orderFront(nil)
    }

    var descendants: [NSView] { views(host) }
    var recoveryTextView: NSTextView? { descendants.compactMap { $0 as? NSTextView }.first { $0.isEditable } }
    var canvasScroll: NSScrollView? { descendants.compactMap { $0 as? WorkflowCanvasScrollProbe }.first?.enclosingScrollView }
    func trayRowScrolls() -> [NSScrollView] {
        guard let tray = element("Workflow nodes"), let trayFrame = frame(tray) else { return [] }
        return descendants.compactMap { $0 as? NSScrollView }.filter {
            $0 !== canvasScroll && ($0.documentView?.frame.width ?? 0) > 0
                && $0.convert($0.bounds, to: nil).intersects(trayFrame)
        }
    }

    private func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }

    func settle(_ predicate: () -> Bool) async {
        await waitUntil {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005))
            self.host.layoutSubtreeIfNeeded()
            self.host.displayIfNeeded()
            return predicate()
        }
    }

    func elements(in object: NSObject) -> [NSObject] {
        let selector = NSSelectorFromString("accessibilityChildren")
        guard object.responds(to: selector), let children = object.perform(selector)?.takeUnretainedValue() as? [NSObject] else { return [object] }
        return [object] + children.flatMap { elements(in: $0) }
    }

    func string(_ object: NSObject, _ property: String) -> String? {
        let selector = NSSelectorFromString(property)
        guard object.responds(to: selector) else { return nil }
        return object.perform(selector)?.takeUnretainedValue() as? String
    }

    func matches(_ object: NSObject, _ label: String) -> Bool {
        ["accessibilityLabel", "accessibilityTitle", "accessibilityValue", "accessibilityIdentifier"]
            .contains { string(object, $0) == label }
    }

    func element(_ label: String) -> NSObject? {
        descendants.flatMap { elements(in: $0) }.first { matches($0, label) }
    }

    func frame(_ object: NSObject) -> CGRect? {
        if let accessible = object as? any NSAccessibilityProtocol { return window.convertFromScreen(accessible.accessibilityFrame()) }
        guard object.responds(to: NSSelectorFromString("accessibilityFrame")),
              let value = object.value(forKey: "accessibilityFrame") as? NSValue
        else { return nil }
        return window.convertFromScreen(value.rectValue)
    }

    func press(_ object: NSObject) -> Bool {
        if let accessible = object as? any NSAccessibilityProtocol { return accessible.accessibilityPerformPress() }
        let selector = NSSelectorFromString("accessibilityPerformPress")
        guard object.responds(to: selector) else { return false }
        typealias Press = @convention(c) (AnyObject, Selector) -> Bool
        let implementation = unsafeBitCast(object.method(for: selector), to: Press.self)
        return implementation(object, selector)
    }

    func close() {
        window.contentView = nil
        window.close()
        scratch.remove()
        NSApplication.shared.accessibilitySetValue(previousEnhancedInterface,
                                                  forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
    }

    func capturePNG(to url: URL) throws {
        host.layoutSubtreeIfNeeded()
        let bitmap = renderedBitmap()
        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "WorkflowRedesignLayoutTests", code: 2)
        }
        try data.write(to: url)
        #expect(bitmap.pixelsWide >= 2800 && bitmap.pixelsHigh >= 1800, "Reference captures must be 2x 1440×900 points")
    }

    var hasRenderedInk: Bool {
        let bitmap = renderedBitmap()
        guard let first = bitmap.colorAt(x: 0, y: 0) else { return false }
        var differences = 0
        for y in stride(from: 0, to: bitmap.pixelsHigh, by: 12) {
            for x in stride(from: 0, to: bitmap.pixelsWide, by: 12) {
                guard let color = bitmap.colorAt(x: x, y: y),
                      let lhs = color.usingColorSpace(.sRGB), let rhs = first.usingColorSpace(.sRGB) else { continue }
                let distance = abs(lhs.redComponent - rhs.redComponent)
                    + abs(lhs.greenComponent - rhs.greenComponent)
                    + abs(lhs.blueComponent - rhs.blueComponent)
                guard distance > 0.75 else { continue }
                differences += 1
                if differences >= 20 { return true }
            }
        }
        return false
    }

    var hasStableRenderedFrame: Bool {
        guard hasRenderedInk else { return false }
        let bitmap = renderedBitmap()
        var signature: [UInt8] = []
        for y in stride(from: 0, to: bitmap.pixelsHigh, by: 32) {
            for x in stride(from: 0, to: bitmap.pixelsWide, by: 32) {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                signature.append(UInt8(max(0, min(255, Int(color.redComponent * 255)))))
                signature.append(UInt8(max(0, min(255, Int(color.greenComponent * 255)))))
                signature.append(UInt8(max(0, min(255, Int(color.blueComponent * 255)))))
            }
        }
        defer { previousCaptureSignature = signature }
        guard let previous = previousCaptureSignature, previous.count == signature.count else { return false }
        return zip(previous, signature).allSatisfy { abs(Int($0) - Int($1)) <= 2 }
    }

    private func renderedBitmap() -> NSBitmapImageRep {
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        host.wantsLayer = true
        let width = Int(host.bounds.width * 2)
        let height = Int(host.bounds.height * 2)
        guard let context = CGContext(data: nil,
                                      width: width,
                                      height: height,
                                      bitsPerComponent: 8,
                                      bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { preconditionFailure("The window-backed workflow capture could not be rendered") }
        context.setFillColor(NSColor.windowBackgroundColor.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 2, y: -2)
        host.layer?.render(in: context)
        guard let image = context.makeImage() else { preconditionFailure("The window-backed workflow capture could not be rendered") }
        let bitmap = NSBitmapImageRep(cgImage: image)
        bitmap.size = host.bounds.size
        return bitmap
    }
}
