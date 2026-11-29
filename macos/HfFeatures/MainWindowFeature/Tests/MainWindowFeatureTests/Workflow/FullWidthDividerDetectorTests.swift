@testable import MainWindowFeature
import Testing

// MARK: - FullWidthDividerDetector

/// Finds a thin full-width line in sampled pixels: a run of one or two pixel rows that is uniform across every sampled column,
/// differs from the row three pixels above it and from the row three pixels below it, while those two rows match each other
/// (the background resumes on both sides). A filled band, a background step and a missing line are all rejected.
enum FullWidthDividerDetector {
    typealias Pixel = [Int]

    static func containsLine(columns: [Int], rows: ClosedRange<Int>, pixel: (_ column: Int, _ row: Int) -> Pixel) -> Bool {
        guard let first = columns.first else { return false }
        func close(_ lhs: Pixel, _ rhs: Pixel, _ tolerance: Int) -> Bool { zip(lhs, rhs).allSatisfy { abs($0 - $1) <= tolerance } }
        return rows.contains { row in
            guard row >= 3 else { return false }
            return (1 ... 2).contains { thickness in
                let lineRows = row ..< row + thickness
                let reference = pixel(first, row)
                let above = row - 3, below = row + thickness - 1 + 3
                return columns.allSatisfy { column in
                    lineRows.allSatisfy { close(pixel(column, $0), reference, 2) }
                        && !close(pixel(column, row), pixel(column, above), 5)
                        && !close(pixel(column, row), pixel(column, below), 5)
                        && close(pixel(column, above), pixel(column, below), 2)
                }
            }
        }
    }
}

// MARK: - FullWidthDividerDetectorTests

struct FullWidthDividerDetectorTests {
    private let background = [240, 240, 240], ink = [200, 200, 200]
    private let columns = [0, 8, 16, 24]

    private func detect(_ colorOf: @escaping (Int) -> [Int]) -> Bool {
        FullWidthDividerDetector.containsLine(columns: columns, rows: 0 ... 40) { _, row in colorOf(row) }
    }

    @Test func givenOnePixelLine_whenDetected_thenItIsFound() {
        #expect(detect { $0 == 20 ? ink : background })
    }

    @Test func givenTwoPixelLine_whenDetected_thenItIsFound() {
        #expect(detect { (20 ... 21).contains($0) ? ink : background })
    }

    @Test func givenFilledBand_whenDetected_thenItIsRejected() {
        #expect(!detect { (20 ... 30).contains($0) ? ink : background })
    }

    @Test func givenBackgroundStep_whenDetected_thenItIsRejected() {
        #expect(!detect { $0 >= 20 ? ink : background })
    }

    @Test func givenNoLine_whenDetected_thenItIsRejected() {
        #expect(!detect { _ in background })
    }

    @Test func givenLineMissingInOneColumn_whenDetected_thenItIsRejected() {
        let found = FullWidthDividerDetector.containsLine(columns: columns, rows: 0 ... 40) { column, row in
            row == 20 && column != 24 ? ink : background
        }
        #expect(!found)
    }
}
