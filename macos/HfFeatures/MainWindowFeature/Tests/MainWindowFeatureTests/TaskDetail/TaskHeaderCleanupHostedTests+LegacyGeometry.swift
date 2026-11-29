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
///
/// The reference is HarflowDesign 7150aa7, `features/work-interaction.html` ("Header rows = Notices + continuity"). It is exploratory
/// and not a v2-approved state. The owner accepted the alignment on 2026-11-29: the two rows must line up with each other, icon
/// and text column within 1 point, measured on rendered ink. The notice is one plain `Button` whose accessibility frame starts at its
/// symbol, which is not the bare inset, so that frame is never compared to the inset.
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

        // then: the continuity row starts at the header's shared leading inset (its text sits one symbol column and gap in).
        let symbolColumn = HfRadius.Metrics.spacing16
        let textGap = HfRadius.Metrics.spacing8
        let rowGap = HfRadius.Metrics.spacing12
        let inset = chrome == .embedded ? HfRadius.Metrics.spacing16 : HfRadius.Metrics.spacing24
        let hostLeading = host.page.host.convert(host.page.host.bounds, to: nil).minX
        let continuity = try #require(legacyFrames(continuityText, in: host).first)
        let noticeFrames = legacyFrames(noticeText, in: host)
        // The notice row is one plain button whose label is the symbol column, the gap and the text.
        let noticeRow = try #require(noticeFrames.min { $0.minX < $1.minX })
        let continuityLeading = continuity.minX - textGap - symbolColumn
        #expect(abs(continuityLeading - (hostLeading + inset)) <= 1, "continuity row leading \(continuityLeading), expected inset \(inset)")

        // then: the metadata row above (the backend label starts it) and the title share that inset.
        let metadata = try #require(legacyFrames(BackendStyle.displayName("claude"), in: host)
            .filter { $0.minY > noticeRow.maxY }
.min { $0.minX < $1.minX }, "the metadata row sits above the notice row")
        #expect(abs(metadata.minX - (hostLeading + inset)) <= 1, "metadata leading \(metadata.minX), expected inset \(inset)")
        if let title = legacyFrames(mock.title, in: host).first {
            #expect(abs(title.minX - (hostLeading + inset)) <= 1, "title leading \(title.minX), expected inset \(inset)")
        }

        // then: the two rows align with each other on rendered ink: the symbol's leading edge and the text column, within 1 point.
        let details = try #require(legacyFrames("Show supervision details", in: host).first)
        let shot = Shot(host.page.host)
        let hostRect = host.page.host.convert(host.page.host.bounds, to: nil)
        func ink(of row: CGRect, from start: CGFloat, to end: CGFloat) -> CGFloat? {
            // The band is in host-local x (the raster's own space); the AX row frames are window space.
            let band = CGRect(x: start, y: hostRect.maxY - row.maxY, width: end - start, height: row.height)
            return shot.inkBounds(inBand: band)?.minX
        }
        let symbolStart = inset - 4, textStart = inset + symbolColumn + 2, textEnd = inset + symbolColumn + textGap + 36
        let continuityRow = continuity.union(details)
        let noticeSymbol = try #require(ink(of: noticeRow, from: symbolStart, to: textStart), "no notice symbol ink")
        let continuitySymbol = try #require(ink(of: continuityRow, from: symbolStart, to: textStart),
                                            "no continuity symbol ink")
        let noticeTextInk = try #require(ink(of: noticeRow, from: textStart, to: textEnd), "no notice text ink")
        let continuityTextInk = try #require(ink(of: continuityRow, from: textStart, to: textEnd),
                                             "no continuity text ink")
        let measured = "ink x (host-local): symbol notice \(noticeSymbol), continuity \(continuitySymbol); text notice \(noticeTextInk), "
            + "continuity \(continuityTextInk); inset \(inset)"
        #expect(abs(noticeSymbol - continuitySymbol) <= 1, "symbol edges differ by more than 1 point, \(measured)")
        #expect(abs(noticeTextInk - continuityTextInk) <= 1, "text columns differ by more than 1 point, \(measured)")

        // then: the gap between the rows is the stack's row spacing (the rows are top aligned, so the continuity row's top
        // is the top of its tallest child).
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
