import Foundation

/// Shared time scale, statistics and cubic pieces for both Smart Life sensor charts.
struct SensorChartWindow {
    struct Selection {
        let time: Date
        let position: Double
        let value: Double?
        let estimated: Bool
    }

    /// The control points are at one and two thirds of the time interval.
    /// Consequently x(t) is linear, even when adjacent intervals differ in length.
    struct Span {
        let left, right: SensorSeries.Point
        let control1, control2: Double

        func value(at x: Double) -> Double {
            if left.y == right.y { return left.y }
            let t = (x - left.x) / (right.x - left.x)
            let u = 1 - t
            let a = u * left.y + t * control1
            let b = u * control1 + t * control2
            let c = u * control2 + t * right.y
            let y = u * (u * a + t * b) + t * (u * b + t * c)
            return min(max(left.y, right.y), max(min(left.y, right.y), y))
        }
    }

    let interval: DateInterval
    let series: SensorSeries
    let ticks: [Double]
    let mean: Double?
    // spans[i] connects points i and i+1. A nil entry is a real break.
    let spans: [Span?]

    init(_ points: [SensorArchivePoint], window: DateInterval, metric: SensorMetric) {
        let rows = points.compactMap { point -> SensorReading? in
            let time = Date(timeIntervalSince1970: TimeInterval(point.at))
            guard window.start <= time, time <= window.end else { return nil }
            return SensorReading(time: time,
                                 temperature: point.temperature?.isFinite == true ? point.temperature : nil,
                                 humidity: point.humidity?.isFinite == true ? point.humidity : nil)
        }.sorted { $0.time < $1.time }
        interval = window
        let plot = SensorSeries(rows, day: window, metric: metric, gap: 10 * 60, reduceForDisplay: false)
        series = plot
        if metric == .humidity {
            let step = plot.ticks[1] - plot.ticks[0]
            let lower = max(0, min(plot.ticks[0], 100 - 3 * step))
            ticks = step > 33 ? [0, 25, 50, 75, 100] : (0...3).map { lower + Double($0) * step }
        } else {
            ticks = plot.ticks
        }
        let samples = plot.points
        mean = samples.isEmpty ? nil : samples.reduce(0.0) { $0 + $1.y } / Double(samples.count)
        spans = Self.interpolate(samples)
    }

    private static func interpolate(_ points: [SensorSeries.Point]) -> [Span?] {
        // PCHIP weighted harmonic slopes. A missing neighbour is a one-sided
        // endpoint, so measurements across a gap cannot influence this run.
        func tangent(_ i: Int) -> Double {
            let current = points[i]
            let before = i > 0 ? points[i - 1] : current
            let after = i + 1 < points.count ? points[i + 1] : current
            let h0 = before.segment == current.segment ? current.x - before.x : 0
            let h1 = after.segment == current.segment ? after.x - current.x : 0
            if h0 <= 0 { return h1 > 0 ? (after.y - current.y) / h1 : 0 }
            if h1 <= 0 { return (current.y - before.y) / h0 }
            let d0 = (current.y - before.y) / h0
            let d1 = (after.y - current.y) / h1
            guard d0 != 0, d1 != 0, d0.sign == d1.sign else { return 0 }
            let w0 = 2 * h1 + h0
            let w1 = h1 + 2 * h0
            return (w0 + w1) / (w0 / d0 + w1 / d1)
        }
        let slopes = points.indices.map(tangent)
        return points.indices.dropLast().map { i -> Span? in
            let a = points[i], b = points[i + 1]
            guard a.segment == b.segment, b.x > a.x else { return nil }
            let third = (b.x - a.x) / 3
            return Span(left: a, right: b,
                        control1: a.y + third * slopes[i],
                        control2: b.y - third * slopes[i + 1])
        }
    }

    func time(at position: Double) -> Date {
        interval.start.addingTimeInterval(min(1, max(0, position)) * interval.duration)
    }

    // Search in elapsed time, not sample indices. Compare dates so that the
    // conversion through chart coordinates preserves exact archive seconds.
    private func insertionIndex(_ time: Date) -> Int {
        var low = 0, high = series.points.count
        while low < high {
            let mid = low + (high - low) / 2
            if self.time(at: series.points[mid].x) < time { low = mid + 1 }
            else { high = mid }
        }
        return low
    }

    func selection(at requested: Date?) -> Selection? {
        let points = series.points
        guard let last = points.last else { return nil }
        let instant = requested ?? time(at: last.x)
        let index = insertionIndex(instant)
        if index < points.count, time(at: points[index].x) == instant {
            let point = points[index]
            return Selection(time: instant, position: point.x, value: point.y, estimated: false)
        }
        let x = instant.timeIntervalSince(interval.start) / interval.duration
        let span = index > 0 && index < points.count ? spans[index - 1] : nil
        return Selection(time: instant, position: x, value: span?.value(at: x), estimated: span != nil)
    }

    /// VoiceOver steps through real readings, including after a touch in a gap.
    func adjacentSample(to instant: Date, forward: Bool) -> Date? {
        let points = series.points
        var index = insertionIndex(instant)
        if !forward { index -= 1 }
        else if index < points.count, time(at: points[index].x) == instant { index += 1 }
        guard points.indices.contains(index) else { return nil }
        return time(at: points[index].x)
    }
}
