import XCTest
@testable import StrandDesign

final class TrendPointSelectionTests: XCTestCase {
    private func date(_ seconds: Double) -> Date { Date(timeIntervalSince1970: seconds) }

    private func readings(_ seconds: [Double]) -> [TrendPoint] {
        seconds.enumerated().map { TrendPoint(date: date($0.element), value: Double($0.offset)) }
    }

    func testEmptySingletonBoundariesAndMidpointTie() {
        XCTAssertNil(nearestTrendPoint(to: date(0), in: []))
        let single = readings([10])
        for query in [-100.0, 10, 200] {
            XCTAssertEqual(nearestTrendPoint(to: date(query), in: single)?.value, 0)
        }
        let points = readings([0, 10, 20])
        for (query, expected) in [(-1.0, 0.0), (5, 0), (10, 1), (16, 2), (30, 2)] {
            XCTAssertEqual(nearestTrendPoint(to: date(query), in: points)?.value, expected)
        }
    }

    func testLookupMatchesLinearSelectionAcrossGapsAndDuplicateDates() {
        let points = readings([0, 0, 2, 10, 10, 10, 18, 100, 102, 102])
        for tick in -4...212 {
            let query = date(Double(tick) / 2)
            let expected = points.min {
                abs($0.date.timeIntervalSince(query)) < abs($1.date.timeIntervalSince(query))
            }
            let selected = nearestTrendPoint(to: query, in: points)
            XCTAssertEqual(selected?.date, expected?.date, "query \(tick)")
            XCTAssertEqual(selected?.value, expected?.value, "query \(tick)")
        }
    }

    func testSelectionRetainsReadingsOmittedFromDrawing() {
        let points = readings((0..<5_000).map(Double.init))
        let chart = TrendChart(points: Array(points.reversed()))
        let overview = OverviewHRChart(points: Array(points.reversed()))
        // Both initializers sort and retain the full input. Scrubbing searches that input, so a point
        // remains selectable even when the drawing's min/max buckets omit it.
        XCTAssertEqual(chart.points.count, 5_000)
        XCTAssertEqual(overview.points.count, 5_000)
        for query in [1.0, 63, 1_179, 4_998] {
            XCTAssertEqual(nearestTrendPoint(to: date(query), in: chart.points)?.value, query)
            XCTAssertEqual(nearestTrendPoint(to: date(query), in: overview.points)?.value, query)
        }
    }
}
