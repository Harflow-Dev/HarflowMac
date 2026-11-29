import AppKit
import HfTestUtilities
@testable import MainWindowFeature
import MonitorCore
import SwiftUI
import Testing

// MARK: - ParallelLaneRevealHostedTests resumed lane

/// Issue #23: resuming a finished lane moves it to the working position and the horizontal row could be left
/// scrolled past the content, showing empty space after the last lane. These tests resume a real lane of a mounted
/// Parallel view, alone, in the same publish as a newly inserted lane and in the same publish as a lane leaving the row
/// (the real `ParallelVM` shrinks the row when a task drops out of the published list), and check the row's visible area
/// against its document.
///
/// Commit 5ed64975 removed horizontal auto-follow, so the issue's original "scroll the resumed lane into view" behaviour
/// no longer exists. These tests pin what remains: the position is kept, and the row stays inside its document.
extension ParallelLaneRevealHostedTests {
    enum LaneResumeScenario: String, CaseIterable, CustomTestStringConvertible, Sendable {
        case resumeAtFarLeft, resumeAtFarRight, insertAndResumeAtFarLeft, insertAndResumeAtFarRight, removeAndResumeAtFarRight

        var testDescription: String { rawValue }
        var startsAtFarRight: Bool { [.resumeAtFarRight, .insertAndResumeAtFarRight, .removeAndResumeAtFarRight].contains(self) }
        var insertsLane: Bool { self == .insertAndResumeAtFarLeft || self == .insertAndResumeAtFarRight }
        var removesLane: Bool { self == .removeAndResumeAtFarRight }
    }

    /// The row's horizontal scroll view: the one whose document is `lanes` lane strides wide.
    private func resumeRowScroll(in fixture: RedesignHost, lanes: Int) -> NSScrollView? {
        fixture.descendants
.compactMap { $0 as? NSScrollView }
            .first { scroll in scroll.documentView.map { abs($0.frame.width - CGFloat(lanes) * ParallelTestGeometry.laneStride) < 3 } == true }
    }

    /// Waits for settled geometry: the document has `lanes` lanes' width and the visible rect is unchanged across two
    /// consecutive settles. `waitUntil` returns silently on timeout, so the result is required.
    private func settledRowScroll(in fixture: RedesignHost, lanes: Int) async throws -> NSScrollView {
        var previous: CGRect?
        var settled = false
        await fixture.settle {
            guard let current = resumeRowScroll(in: fixture, lanes: lanes) else { previous = nil; return false }
            let visible = current.documentVisibleRect
            defer { previous = visible }
            settled = previous == visible
            return settled
        }
        try #require(settled, "the row's geometry never settled at \(lanes) lanes")
        return try #require(resumeRowScroll(in: fixture, lanes: lanes))
    }

    /// Scrolls the row to its far right and requires both the live document width and the visible edge to settle at the design
    /// width. HarflowDesign 2153ab1, v2/styles/bundle.css:359-360 (`.hd-lanes{gap:1px}`, `.hd-lane{flex:1 0 360px}`): the lane row
    /// is `n * 360 + (n - 1)` wide, so the design width carries no trailing separator. The lazy stack can still estimate the
    /// unrealised last lane's separator (1 point wider) until the row scrolls there, so the live document width is read again
    /// after the scroll instead of being taken once at offset 0.
    private func scrollToFarRight(_ scroll: NSScrollView, lanes: Int, in fixture: RedesignHost) async throws {
        let document = try #require(scroll.documentView)
        let designWidth = CGFloat(lanes) * ParallelTestGeometry.laneStride - ParallelLayout.dividerWidth
        let viewport = scroll.contentView.bounds.width
        let widthBeforeScroll = document.frame.width
        scroll.contentView.scroll(to: CGPoint(x: designWidth - viewport, y: 0))
        scroll.reflectScrolledClipView(scroll.contentView)
        await fixture.settle { abs(document.frame.width - designWidth) < 0.5 && abs(scroll.documentVisibleRect.maxX - designWidth) < 1 }
        let diagnostics = "design width \(designWidth), document width before scroll \(widthBeforeScroll), after \(document.frame.width), "
            + "viewport \(viewport), visible \(scroll.documentVisibleRect)"
        try #require(abs(document.frame.width - designWidth) < 0.5, "document width never settled to the design width: \(diagnostics)")
        try #require(abs(scroll.documentVisibleRect.maxX - designWidth) < 1, "the row is not at its far right: \(diagnostics)")
    }

    @Test(arguments: LaneResumeScenario.allCases)
    func givenFinishedLanes_whenALaneIsResumed_thenTheRowStaysInsideItsDocumentWithNoEmptySpace(scenario: LaneResumeScenario) async throws {
        // given: five finished lanes in the minimum 736 point viewport, the row at one of its two ends.
        let initialLanes = 5
        let finalLanes = initialLanes + (scenario.insertsLane ? 1 : 0) - (scenario.removesLane ? 1 : 0)
        let stride = ParallelTestGeometry.laneStride
        let tests = ParallelVMTests()
        let harness = tests.makeSUT()
        let tasks = (0 ..< initialLanes).map {
            tests.task(id: "task-\($0)", status: "completed", startedAt: Date(timeIntervalSince1970: Double($0)))
        }
        harness.tasksBox.value = Dictionary(uniqueKeysWithValues: tasks.map { ($0.taskID, $0) })
        let fixture = RedesignHost(ParallelView(harness.sut, initiallyPrepared: true), size: CGSize(width: 736, height: 620))
        defer { harness.sut.didDisappear(); fixture.close() }
        func rowScroll(lanes: Int) -> NSScrollView? { resumeRowScroll(in: fixture, lanes: lanes) }
        harness.tasksSubject.send(tasks)
        await fixture.settle { harness.sut.columns.count == initialLanes && harness.sut.isPresentationSettled && rowScroll(lanes: initialLanes) != nil }
        let initialScroll = try #require(rowScroll(lanes: initialLanes))
        if scenario.startsAtFarRight {
            try await scrollToFarRight(initialScroll, lanes: initialLanes, in: fixture)
        } else {
            try #require(initialScroll.documentVisibleRect.minX == 0)
        }
        let resumedLane = try #require(harness.sut.columns.last)

        // when: the last lane's conversation is resumed (a new running member is appended), and for the insert scenarios
        // a brand new lane arrives in the same publish, so the document width changes during the resume.
        let resumed = tests.task(id: "task-resumed", status: "running", startedAt: Date(timeIntervalSince1970: 100),
                                 parentTaskID: resumedLane.task.taskID)
        let inserted = tests.task(id: "task-inserted", status: "running", startedAt: Date(timeIntervalSince1970: 101))
        // The removed lane is the first column, never the resumed (last) one.
        let removedID = scenario.removesLane ? harness.sut.columns.first?.task.taskID : nil
        let published = tasks.filter { $0.taskID != removedID } + [resumed] + (scenario.insertsLane ? [inserted] : [])
        if let removedID { harness.tasksBox.value[removedID] = nil }
        if scenario.removesLane {
            // The retained pixel offset must sit past the shrunken row's end, or the clamp is not exercised.
            let viewport = initialScroll.contentView.bounds.width
            let newMaximum = CGFloat(finalLanes) * stride - viewport
            try #require(initialScroll.documentVisibleRect.minX > newMaximum + 1,
                         "offset \(initialScroll.documentVisibleRect.minX) must exceed the new maximum \(newMaximum)")
        }
        for task in [resumed] + (scenario.insertsLane ? [inserted] : []) { harness.tasksBox.value[task.taskID] = task }
        harness.tasksSubject.send(published)
        await fixture.settle {
            let ids = harness.sut.columns.map(\.task.taskID)
            return ids.count == finalLanes && ids.contains(resumed.taskID)
                && (!scenario.insertsLane || ids.contains(inserted.taskID)) && harness.sut.isPresentationSettled
        }
        let scroll = try await settledRowScroll(in: fixture, lanes: finalLanes)

        // then: the lanes are all there and the row's visible area ends inside the new document and its last lane.
        let ids = harness.sut.columns.map(\.task.taskID)
        #expect(ids.count == finalLanes)
        if !scenario.insertsLane { #expect(ids.first == resumed.taskID, "the resumed lane takes the working position: \(ids)") }
        let document = try #require(scroll.documentView)
        let visible = scroll.documentVisibleRect
        #expect(abs(document.frame.width - CGFloat(finalLanes) * stride) < 3, "the document width follows the lane count: \(document.frame.width)")
        #expect(visible.maxX.rounded() <= document.frame.width.rounded(), "visible \(visible), document \(document.frame.width)")
        #expect(visible.minX >= -0.5, "the row is not scrolled before the first lane: \(visible)")
        if scenario.removesLane {
            #expect(visible.maxX >= document.frame.width - 1, "the offset clamps to the shrunken row's end: \(visible), document \(document.frame.width)")
        }
        if !scenario.startsAtFarRight {
            #expect(visible.minX.rounded() == 0, "a row at the leading edge stays there and shows the working lane: \(visible)")
        }
    }
}
