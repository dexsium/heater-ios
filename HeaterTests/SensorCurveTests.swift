import Foundation
import XCTest
@testable import Heater

final class SensorCurveTests: XCTestCase {
    private let epoch = 1_800_000_000

    private func time(_ seconds: Double) -> Date {
        Date(timeIntervalSince1970: Double(epoch) + seconds)
    }

    private func sample(_ seconds: Int, _ t: Double?, _ h: Double?) -> SensorArchivePoint {
        SensorArchivePoint(at: epoch + seconds, temperature: t, humidity: h)
    }

    private func chart(_ points: [SensorArchivePoint], _ metric: SensorMetric = .temperature,
                       hours: Int = 24) -> SensorChartWindow {
        let interval = DateInterval(start: time(0), duration: Double(hours * 3600))
        return SensorChartWindow(points, window: interval, metric: metric)
    }

    func testEmptySingleAndMissingMetric() throws {
        for metric in [SensorMetric.temperature, .humidity] {
            let empty = chart([], metric)
            XCTAssertNil(empty.selection(at: nil))
            XCTAssertNil(empty.mean)
            XCTAssertNil(empty.series.limits)
            let one = chart([sample(180, -5, 0)], metric)
            XCTAssertTrue(try XCTUnwrap(one.series.points.first).isolated)
            XCTAssertEqual(one.selection(at: nil)?.time, time(180))
            XCTAssertEqual(one.selection(at: time(180))?.value, metric == .temperature ? -5.0 : 0.0)
            XCTAssertFalse(try XCTUnwrap(one.selection(at: time(180))).estimated)
            for x in [0.0, 179.0, 181.0, 86400.0] {
                let gap = try XCTUnwrap(one.selection(at: time(x)))
                XCTAssertEqual(gap.time, time(x))
                XCTAssertNil(gap.value)
                XCTAssertFalse(gap.estimated)
            }
        }
        XCTAssertNil(chart([sample(5, nil, 44)]).selection(at: nil))
    }

    func testTwoReadingsAndActualTimeInShortAndLongDays() throws {
        for hours in [23, 24, 25] {
            let model = chart([sample(380, 6.8, 41), sample(20, 7.7, 40)], hours: hours)
            let exact = try XCTUnwrap(model.selection(at: time(20)))
            XCTAssertEqual(exact.value, 7.7)
            XCTAssertFalse(exact.estimated)
            let mid = try XCTUnwrap(model.selection(at: time(200)))
            XCTAssertEqual(try XCTUnwrap(mid.value), 7.25, accuracy: 1e-10)
            XCTAssertEqual(mid.position, 200 / Double(3600 * hours), accuracy: 1e-12)
            XCTAssertEqual(model.time(at: mid.position), mid.time)
            XCTAssertTrue(mid.estimated)
            XCTAssertEqual(model.selection(at: nil)?.value, 6.8)
            XCTAssertNil(model.selection(at: time(400))?.value)
            XCTAssertEqual(model.time(at: -1), model.interval.start)
            XCTAssertEqual(model.time(at: 2), model.interval.end)
        }
    }

    func testEachMetricSplitsIndependentlyAndOnlyAfterTenMinutes() throws {
        let data = [sample(5, 2, 60), sample(15, nil, 61), sample(25, 4, 62),
                    sample(625, 5, 63), sample(1226, -2, 55), sample(1246, -3, nil)]
        let t = chart(data)
        let h = chart(data, .humidity)
        XCTAssertNil(t.selection(at: time(10))?.value)
        XCTAssertNil(t.selection(at: time(15))?.value)
        XCTAssertEqual(try XCTUnwrap(h.selection(at: time(10))?.value), 60.5, accuracy: 1e-8)
        XCTAssertNil(h.selection(at: time(1246))?.value)
        for model in [t, h] {
            XCTAssertTrue(try XCTUnwrap(model.selection(at: time(420))).estimated)
            XCTAssertNotNil(model.selection(at: time(625))?.value)
            let gap = try XCTUnwrap(model.selection(at: time(900)))
            XCTAssertNil(gap.value)
            XCTAssertEqual(gap.time, time(900))
            XCTAssertEqual(model.adjacentSample(to: gap.time, forward: false), time(625))
            XCTAssertEqual(model.adjacentSample(to: gap.time, forward: true), time(1226))
            XCTAssertEqual(model.adjacentSample(to: time(1226), forward: false), time(625))
            XCTAssertNotNil(model.selection(at: time(1226))?.value)
        }
    }

    func testDenseIrregularSamplesKeepAllKnotsAndDoNotChangeStatistics() throws {
        let data = [sample(-1, -30, 2), sample(0, -4, 0), sample(1, -3, 25),
                    sample(3, -1, 25), sample(23, 4, 100), sample(24, 4, 80),
                    sample(42, -2, 70), sample(137, -3, 70), sample(86_401, 90, 8)]
        for metric in [SensorMetric.temperature, .humidity] {
            let model = chart(data, metric)
            XCTAssertEqual(model.series.points.count, 7)
            for point in model.series.points {
                let result = try XCTUnwrap(model.selection(at: model.time(at: point.x)))
                XCTAssertEqual(result.value, point.y)
                XCTAssertFalse(result.estimated)
            }
            for span in model.spans.compactMap({ $0 }) {
                let a = span.left.y, b = span.right.y
                var previous = a
                for i in 1..<100 {
                    let t = Double(i) / 100, u = 1 - t
                    let instant = model.time(at: span.left.x + t * (span.right.x - span.left.x))
                    let mark = try XCTUnwrap(model.selection(at: instant))
                    let value = try XCTUnwrap(mark.value)
                    XCTAssertTrue(mark.estimated)
                    XCTAssertTrue((min(a,b)...max(a,b)).contains(value))
                    XCTAssertTrue(a <= b ? value >= previous : value <= previous)
                    if a == b { XCTAssertEqual(value, a) }
                    // Compare the cursor with the actual Bernstein form drawn by Path.addCurve.
                    let first = u*u*u*a + 3*u*u*t*span.control1
                    let second = 3*u*t*t*span.control2 + t*t*t*b
                    XCTAssertEqual(value, first + second, accuracy: 0.00001)
                    previous = value
                }
            }
            let values = metric == .temperature ? [-4.0, -3, -1, 4, 4, -2, -3] : [0.0, 25, 25, 100, 80, 70, 70]
            XCTAssertEqual(model.series.limits?.lowerBound, values.min())
            XCTAssertEqual(model.series.limits?.upperBound, values.max())
            XCTAssertEqual(try XCTUnwrap(model.mean), values.reduce(0, +) / 7, accuracy: 1e-10)
        }
    }

    func testFlatRunAndSharedSlopesAtKnots() throws {
        let flat = chart([sample(15, 2, 100), sample(30, 2, 100), sample(600, 2, 100)], .humidity)
        XCTAssertEqual(flat.selection(at: time(300))?.value, 100)
        XCTAssertTrue(try XCTUnwrap(flat.selection(at: time(300))).estimated)
        XCTAssertEqual(flat.ticks.last, 100)
        let shaped = chart([sample(0, 0, nil), sample(10, 4, nil), sample(110, 8, nil),
                            sample(112, 6, nil), sample(120, 7, nil)])
        let spans = shaped.spans.compactMap { $0 }
        XCTAssertEqual(spans.count, 4)
        for (lhs, rhs) in zip(spans, spans.dropFirst()) {
            let a = (lhs.right.y - lhs.control2) / (lhs.right.x - lhs.left.x)
            let b = (rhs.control1 - rhs.left.y) / (rhs.right.x - rhs.left.x)
            XCTAssertEqual(a, b, accuracy: 1e-8)
        }
        XCTAssertEqual(spans[1].control2, 8)
        XCTAssertEqual(spans[2].control1, 8)
        XCTAssertEqual(spans[2].control2, 6)
        XCTAssertEqual(spans[3].control1, 6)
    }
}
