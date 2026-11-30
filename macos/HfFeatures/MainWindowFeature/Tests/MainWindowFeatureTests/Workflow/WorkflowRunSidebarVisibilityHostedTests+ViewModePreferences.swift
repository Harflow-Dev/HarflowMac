import AppKit
@testable import MainWindowFeature
import Testing

// MARK: - WorkflowRunSidebarVisibilityHostedTests + view mode preferences

extension WorkflowRunSidebarVisibilityHostedTests {
    /// Regression for the preferences leak: a production view mounted directly in a host, with no
    /// `.defaultAppStorage` of its own, must write its `@AppStorage` Graph/Parallel mode into the host's scratch
    /// store and never into the host's standard domain.
    @Test
    func givenAMountedRunWithoutItsOwnStorage_whenTheModeIsSwitched_thenOnlyTheScratchStoreChanges() async throws {
        // given
        let vm = WorkflowPreview.make(run: true)
        defer { vm.didDisappear() }
        // The persistent domain, not `.standard` itself: `.standard` also answers from the argument and registration domains.
        let domainName = try #require(Bundle.main.bundleIdentifier)
        let persistentBefore = UserDefaults.standard.persistentDomain(forName: domainName)?["workflowViewMode"] as? String
        #expect(persistentBefore == nil)
        let fixture = RedesignHost(WorkflowView(vm), size: CGSize(width: 1000, height: 620))
        defer { fixture.close() }
        fixture.window.makeKeyAndOrderFront(nil)
        await fixture.settle { fixture.canvasScroll != nil && fixture.element("Parallel") != nil }
        try #require(fixture.canvasScroll != nil, "Graph is visible before switching modes")
        #expect(fixture.scratch.defaults.string(forKey: "workflowViewMode") == nil)

        // when
        let segment = try #require(fixture.element("Parallel"))
        let frame = try #require(fixture.frame(segment))
        try clickSegment(frame, in: fixture.window)
        await fixture.settle {
            fixture.canvasScroll == nil && fixture.scratch.defaults.string(forKey: "workflowViewMode") == "Parallel"
        }

        // then
        #expect(fixture.canvasScroll == nil, "Switching to Parallel removes the Graph canvas")
        #expect(fixture.scratch.defaults.string(forKey: "workflowViewMode") == "Parallel")
        #expect(UserDefaults.standard.persistentDomain(forName: domainName)?["workflowViewMode"] == nil)
    }

    private func clickSegment(_ frame: CGRect, in window: NSWindow) throws {
        let point = CGPoint(x: frame.midX, y: frame.midY)
        try #require(!frame.isEmpty && window.contentView?.frame.contains(point) == true)
        let mouseDown = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
        ))
        let mouseUp = try #require(NSEvent.mouseEvent(
            with: .leftMouseUp, location: point, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 0
        ))
        // AppKit's control tracking may consume the release while handling mouse-down.
        NSApp.postEvent(mouseUp, atStart: false)
        window.sendEvent(mouseDown)
    }
}
