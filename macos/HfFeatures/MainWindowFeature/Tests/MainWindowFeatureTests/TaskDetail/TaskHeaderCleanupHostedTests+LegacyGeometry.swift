import AppKit
import HfTestUtilities
import HfUI
@testable import MainWindowFeature
import MonitorCore
import SwiftUI
import Testing

// MARK: - TaskHeaderCleanupHostedTests legacy header geometry

/// Issue #38: the notice row and the continuity row of the group and embedded headers shared no leading column and
/// no deliberate gap. Both rows are `HStack(spacing: spacing8)` of a 16 point symbol column and text, stacked in a
/// `VStack(spacing: spacing12)`, inside the header's horizontal padding (24 for group, 16 for embedded), under the
/// title block whose metadata row starts at the same padding.
extension TaskHeaderCleanupHostedTests {
    /// A wide window, in both appearances, and a narrow one at which the continuity text wraps.
    enum LegacyHeaderLayout: String, CaseIterable, CustomTestStringConvertible, Sendable {
        case wideLight, wideDark, narrowLight

        var testDescription: String { rawValue }
        var width: CGFloat { self == .narrowLight ? 520 : 1280 }
        var dark: Bool { self == .wideDark }
        var wraps: Bool { self == .narrowLight }
    }

    @Test(arguments: [TaskDetailChrome.group, .embedded], LegacyHeaderLayout.allCases)
    func givenNoticeAndContinuityRows_whenLegacyMountLaidOut_thenRowsShareInsetAndTextColumnAndRowGap(
        chrome: TaskDetailChrome, layout: LegacyHeaderLayout
    ) async throws {
        // given
        let mock = PaneMocks.continuity(notices: ["A recorded notice", "Another recorded notice"])
        let noticeText = try #require(NoticeSummary.text(count: 2))
        let continuityText = "Server restarted · Task still running"

        // when
        let host = PaneHost(TaskDetailView(mock, chrome: chrome, transcriptStyle: .standard)
            .environment(\.hfReduceMotionOverride, true), size: CGSize(width: layout.width, height: 1000), dark: layout.dark)
        defer { host.close() }
        await host.page.settle {
            !legacyFrames(noticeText, in: host).isEmpty && !legacyFrames(continuityText, in: host).isEmpty
                && !legacyFrames("Show supervision details", in: host).isEmpty
                && !legacyFrames(BackendStyle.displayName("claude"), in: host).isEmpty
        }

        // then: the two rows start at the header's shared leading inset.
        let symbolColumn = HfRadius.Metrics.spacing16
        let textGap = HfRadius.Metrics.spacing8
        let rowGap = HfRadius.Metrics.spacing12
        let inset = chrome == .embedded ? HfRadius.Metrics.spacing16 : HfRadius.Metrics.spacing24
        let hostLeading = host.page.host.convert(host.page.host.bounds, to: nil).minX
        let noticeFrames = legacyFrames(noticeText, in: host)
        // The notice row is one plain button whose label is the symbol column, the gap and the text.
        let noticeRow = try #require(noticeFrames.min { $0.minX < $1.minX })
        let continuity = try #require(legacyFrames(continuityText, in: host).first)
        let continuityLeading = continuity.minX - textGap - symbolColumn
        #expect(abs(noticeRow.minX - (hostLeading + inset)) <= 1, "notice row leading \(noticeRow.minX), expected inset \(inset)")
        #expect(abs(continuityLeading - (hostLeading + inset)) <= 1, "continuity row leading \(continuityLeading), expected inset \(inset)")

        // then: the metadata row above (the backend label starts it) and the title share that inset.
        let metadata = try #require(legacyFrames(BackendStyle.displayName("claude"), in: host)
            .filter { $0.minY > noticeRow.maxY }
.min { $0.minX < $1.minX }, "the metadata row sits above the notice row")
        #expect(abs(metadata.minX - (hostLeading + inset)) <= 1, "metadata leading \(metadata.minX), expected inset \(inset)")
        if let title = legacyFrames(mock.title, in: host).first {
            #expect(abs(title.minX - (hostLeading + inset)) <= 1, "title leading \(title.minX), expected inset \(inset)")
        }

        // then: the text starts one symbol column and one gap after the row's leading edge in both rows. The notice text's own
        // frame comes from the button's accessibility children; it is required, never derived from the continuity text.
        let noticeTextFrame = try #require(noticeFrames.max { $0.minX < $1.minX }.flatMap { $0.minX > noticeRow.minX + 1 ? $0 : nil },
                                           "notice text frame not separable from its button: \(noticeFrames)")
        #expect(abs(noticeTextFrame.minX - (noticeRow.minX + symbolColumn + textGap)) <= 1,
                "notice text \(noticeTextFrame.minX), notice row \(noticeRow.minX)")
        #expect(abs(noticeTextFrame.minX - continuity.minX) <= 1, "notice text \(noticeTextFrame.minX), continuity text \(continuity.minX)")

        // then: the gap between the rows is the stack's row spacing (the rows are top aligned, so the continuity row's top
        // is the top of its tallest child).
        let details = try #require(legacyFrames("Show supervision details", in: host).first)
        let continuityTop = max(continuity.maxY, details.maxY)
        let gap = noticeRow.minY - continuityTop
        #expect(abs(gap - rowGap) <= 1, "notice-to-continuity gap \(gap), expected \(rowGap)")

        // then: at the narrow width the continuity text wraps onto a second line (the column's room beside the 24 point
        // symbol column and gap and the Details button is under the text's single-line width) and keeps the text column.
        if layout.wraps {
            #expect(continuity.height > details.height + 1, "the continuity text wrapped: text \(continuity.height), button \(details.height)")
        }
    }

    /// Every accessibility frame, in window coordinates, of the elements carrying `label`.
    private func legacyFrames(_ label: String, in host: PaneHost) -> [CGRect] {
        host.page
.descendants
.flatMap { host.page.elements(in: $0) }
            .filter { host.page.matches($0, label) }
            .compactMap { host.page.frame($0) }
    }
}
