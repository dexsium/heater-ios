import Foundation

struct SensorReading: Codable, Equatable {
    let time: Date
    let temperature, humidity: Double?
    var ageMs: UInt32 = 0

    var sampleTime: Date { time.addingTimeInterval(-Double(ageMs) / 1000) }
}

/// The saved device UUID is the same one used by HeaterStore. Indexed by UTC
/// slices so that a local day can change length or move to another time zone.
actor MeasurementStore {
    private let root: URL
    private static let slice = 600
    private var cache: [URL: [SensorReading]] = [:]
    private var failed: Set<UUID> = []

    init(root: URL = URL.applicationSupportDirectory.appendingPathComponent("SHT31-v1", isDirectory: true)) {
        self.root = root
    }

    private func index(_ time: Date) -> Int { Int(floor(time.timeIntervalSince1970 / Double(Self.slice))) }
    private func file(_ device: UUID, _ index: Int) -> URL {
        root.appendingPathComponent(device.uuidString, isDirectory: true).appendingPathComponent("\(index).plist")
    }
    private func read(_ url: URL) throws -> [SensorReading] {
        if let saved = cache[url] { return saved }
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let saved = try PropertyListDecoder().decode([SensorReading].self, from: Data(contentsOf: url))
        if cache.count >= 320 { cache.removeAll(keepingCapacity: true) }
        cache[url] = saved
        return saved
    }

    func record(_ sample: SHT31Sample, device: UUID, received: Date) {
        guard sample.ageMs < 15_000 else { return }
        let t = sample.temperature.flatMap { (-40...125).contains($0) ? $0 : nil }
        let h = sample.humidity.flatMap { (0...100).contains($0) ? $0 : nil }
        guard t != nil || h != nil else { return }
        let item = SensorReading(time: received, temperature: t, humidity: h, ageMs: sample.ageMs)
        let key = index(received)
        let url = file(device, key)
        do {
            // Age advances for a repeated cloud report. Allow for network jitter,
            // including a second receipt across a slice or midnight boundary.
            for i in index(received.addingTimeInterval(-16))...index(received.addingTimeInterval(16)) {
                let fileURL = file(device, i)
                var rows = try read(fileURL)
                if let j = rows.lastIndex(where: {
                    abs($0.sampleTime.timeIntervalSince(item.sampleTime)) < 1.2
                        && ($0.temperature == t || t == nil || $0.temperature == nil)
                        && ($0.humidity == h || h == nil || $0.humidity == nil)
                }) {
                    let old = rows[j]
                    let merged = SensorReading(time: old.time, temperature: old.temperature ?? t,
                                               humidity: old.humidity ?? h, ageMs: old.ageMs)
                    if merged != old {
                        rows[j] = merged
                        try save(rows, to: fileURL)
                        failed.remove(device)
                    }
                    return
                }
            }
            var rows = try read(url)
            rows.append(item)
            if rows.count > 1 && rows[rows.count - 2].time > received { rows.sort { $0.time < $1.time } }
            try save(rows, to: url)
            failed.remove(device)
        } catch { failed.insert(device) }
    }

    private func save(_ rows: [SensorReading], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try encoder.encode(rows).write(to: url, options: .atomic)
        if cache.count >= 320 { cache.removeAll(keepingCapacity: true) }
        cache[url] = rows
    }

    func load(_ device: UUID, day: DateInterval) throws -> [SensorReading] {
        var result = [SensorReading]()
        for i in index(day.start)...index(day.end) {
            let rows = try read(file(device, i))
            result.append(contentsOf: rows.filter { day.start <= $0.time && $0.time < day.end })
        }
        return result
    }
    func writeFailed(_ device: UUID) -> Bool { failed.contains(device) }
}

enum SensorMetric: String {
    case temperature, humidity
    func value(_ reading: SensorReading) -> Double? {
        self == .temperature ? reading.temperature : reading.humidity
    }
}

struct SensorSeries {
    struct Point: Identifiable {
        let id: Int
        let x, y: Double
        let segment: Int
        let isolated: Bool
    }
    let points: [Point]
    let limits: ClosedRange<Double>?
    let ticks: [Double]

    init(_ readings: [SensorReading], day: DateInterval, metric: SensorMetric, gap: TimeInterval) {
        var low = Double.infinity, high = -Double.infinity
        var segment = 0
        var output = [Point]()
        var previous: Date?
        var bucket = -1
        var pending = [Point]()
        // Keep the envelope and ends of each pixel column. Selection and daily
        // extrema still use the original, full-resolution measurements.
        func flush() {
            if pending.count <= 4 { output.append(contentsOf: pending) }
            else if let first = pending.first, let last = pending.last,
                    let minY = pending.min(by: { $0.y < $1.y }),
                    let maxY = pending.max(by: { $0.y < $1.y }) {
                for p in [first, minY, maxY, last].sorted(by: { $0.id < $1.id }) where p.id != output.last?.id {
                    output.append(p)
                }
            }
            pending.removeAll(keepingCapacity: true)
        }
        for (i, row) in readings.enumerated() {
            guard let y = metric.value(row) else { previous = nil; continue }
            let starts = previous.map { row.time.timeIntervalSince($0) > gap } ?? true
            let x = row.time.timeIntervalSince(day.start) / day.duration
            let column = Int(x * 410)
            if starts || bucket != column { flush() }
            if starts { segment += 1 }
            let isolated = starts && (i + 1 == readings.count || metric.value(readings[i + 1]) == nil
                || readings[i + 1].time.timeIntervalSince(row.time) > gap)
            pending.append(Point(id: i, x: x, y: y, segment: segment, isolated: isolated))
            bucket = column
            previous = row.time
            low = min(low, y)
            high = max(high, y)
        }
        flush()
        points = output
        limits = low <= high ? low...high : nil
        let span = high - low
        let step = max(metric == .temperature ? 1.0 : 2.0, ceil(span * 0.4))
        // Four integral labels, including the extrema even when both samples
        // are fractional and straddle a tick.
        let centered = floor((low + high - 3 * step) / 2)
        let start = low.isFinite ? max(centered, ceil(high - 3 * step)) : 0
        ticks = (0...3).map { start + Double($0) * step }
    }
}

struct MeasurementDay {
    let interval: DateInterval
    let rows: [SensorReading]
    let temperature, humidity: SensorSeries
    init(_ rows: [SensorReading], day: DateInterval, gap: TimeInterval = 15) {
        interval = day
        self.rows = rows
        temperature = SensorSeries(rows, day: day, metric: .temperature, gap: gap)
        humidity = SensorSeries(rows, day: day, metric: .humidity, gap: gap)
    }
    func nearest(_ date: Date) -> Int? {
        guard !rows.isEmpty else { return nil }
        var lower = 0, upper = rows.count
        while lower < upper {
            let mid = lower + (upper - lower) / 2
            if rows[mid].time < date { lower = mid + 1 } else { upper = mid }
        }
        if lower == 0 { return 0 }
        if lower == rows.count || date.timeIntervalSince(rows[lower - 1].time) <= rows[lower].time.timeIntervalSince(date) {
            return lower - 1
        }
        return lower
    }
}

extension MeasurementStore {
    func snapshot(_ device: UUID, day: DateInterval) throws -> MeasurementDay {
        try MeasurementDay(load(device, day: day), day: day)
    }
}
