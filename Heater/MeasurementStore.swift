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
    private var cloudHours: [URL: [[Int64]]] = [:]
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
        return try combined(result, device: device, day: day)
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

    init(_ readings: [SensorReading], day: DateInterval, metric: SensorMetric, gap: TimeInterval,
         reduceForDisplay: Bool = true) {
        var low = Double.infinity, high = -Double.infinity
        var segment = 0
        var output = [Point]()
        var previous: Date?
        var bucket = -1
        var pending = [Point]()
        // Keep the envelope and ends of each pixel column. Selection and daily
        // extrema still use the original, full-resolution measurements.
        func flush() {
            if !reduceForDisplay || pending.count <= 4 { output.append(contentsOf: pending) }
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

// Bound each download. A fresh installation gets the newest page first, then
// walks backwards. A returning phone extends the saved range before backfill.
enum MeasurementRequest: Equatable {
    case newest, after(Int), before(Int)

    var query: [URLQueryItem] {
        switch self {
        case .newest: return []
        case .after(let n): return [URLQueryItem(name: "after", value: String(n))]
        case .before(let n): return [URLQueryItem(name: "before", value: String(n))]
        }
    }
}

struct MeasurementPage: Decodable {
    let series: String?
    let first, latest: Int
    // UTC milliseconds, hundredths of a degree, hundredths of a percent.
    let rows: [[Int64]]
}

private struct DownloadedInterval: Codable {
    let series: String
    var first, last: Int
}

private enum HistoryError: Error { case invalidPage, changedArchive }

extension MeasurementStore {
    private static let hourMs: Int64 = 3_600_000

    private func archiveDirectory(_ device: UUID) -> URL {
        root.appendingPathComponent(device.uuidString, isDirectory: true)
            .appendingPathComponent("cloud", isDirectory: true)
    }

    private func validRow(_ r: [Int64]) -> Bool {
        r.count == 3 && (0...253402300799999).contains(r[0])
            && (-4000...12500).contains(r[1]) && (0...10000).contains(r[2])
    }

    private func hourlyRows(_ url: URL) throws -> [[Int64]] {
        if let rows = cloudHours[url] { return rows }
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let rows = try JSONDecoder().decode([[Int64]].self, from: Data(contentsOf: url))
        guard rows.allSatisfy(validRow) else { throw HistoryError.invalidPage }
        if cloudHours.count >= 60 { cloudHours.removeAll(keepingCapacity: true) }
        cloudHours[url] = rows
        return rows
    }

    // Each write is idempotent. An interruption between hours and the cursor
    // replays at most one page. Original local measurement files stay intact.
    private func persist(_ page: MeasurementPage, in folder: URL, range: DownloadedInterval) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        for (hour, incoming) in Dictionary(grouping: page.rows, by: { $0[0] / Self.hourMs }) {
            try Task.checkCancellation()
            let url = folder.appendingPathComponent("\(hour).json")
            var points = [Int64: [Int64]]()
            for row in try hourlyRows(url) { points[row[0]] = row }
            for row in incoming { points[row[0]] = row }
            let rows = points.values.sorted { $0[0] < $1[0] }
            try encoder.encode(rows).write(to: url, options: .atomic)
            cloudHours.removeValue(forKey: url)
        }
        try encoder.encode(range).write(to: folder.appendingPathComponent("cursor.json"), options: .atomic)
    }

    func synchronize(_ device: UUID,
                     advanced: (Int, Int) async -> Void = { _, _ in },
                     fetch: (MeasurementRequest) async throws -> MeasurementPage) async throws {
        let folder = archiveDirectory(device)
        let cursor = folder.appendingPathComponent("cursor.json")
        var range = try? JSONDecoder().decode(DownloadedInterval.self, from: Data(contentsOf: cursor))
        if let saved = range, saved.first < 1 || saved.last < saved.first || saved.last > 999_999_999_999_999 {
            range = nil
        }
        var request = range.map { MeasurementRequest.after($0.last) } ?? .newest
        var restarted = false
        while true {
            try Task.checkCancellation()
            let page = try await fetch(request)
            try Task.checkCancellation()
            guard (0...999_999_999_999_999).contains(page.latest),
                  (0...page.latest).contains(page.first), page.rows.count <= 8192,
                  page.rows.allSatisfy(validRow) else { throw HistoryError.invalidPage }
            if page.latest == 0 {
                guard page.series == nil, page.first == 0, page.rows.isEmpty else { throw HistoryError.invalidPage }
                return
            }
            guard let series = page.series, series.utf8.count == 32,
                  series.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
                throw HistoryError.invalidPage
            }
            if let old = range, old.series != series || page.latest < old.last {
                guard !restarted else { throw HistoryError.changedArchive }
                restarted = true
                range = nil
                request = .newest
                continue
            }
            if page.rows.isEmpty {
                guard page.first == 0, request == .after(page.latest), let old = range else {
                    throw HistoryError.invalidPage
                }
                if old.first == 1 { return }
                request = .before(old.first)
                continue
            }
            let end = page.first + page.rows.count - 1
            guard page.first > 0, end <= page.latest else { throw HistoryError.invalidPage }
            var next = DownloadedInterval(series: series, first: page.first, last: end)
            switch request {
            case .newest:
                guard end == page.latest else { throw HistoryError.invalidPage }
            case .after(let n):
                guard let old = range, page.first == n + 1 else { throw HistoryError.invalidPage }
                next.first = old.first
            case .before(let n):
                guard let old = range, end == n - 1 else { throw HistoryError.invalidPage }
                next.last = old.last
            }
            try persist(page, in: folder, range: next)
            range = next
            await advanced(next.last - next.first + 1, page.latest)
            if case .before = request, next.first > 1 { request = .before(next.first) }
            else if next.last < page.latest { request = .after(next.last) }
            else if next.first > 1 { request = .before(next.first) }
            else { return }
        }
    }

    private func combined(_ local: [SensorReading], device: UUID, day: DateInterval) throws -> [SensorReading] {
        let dir = archiveDirectory(device)
        guard FileManager.default.fileExists(atPath: dir.path) else { return local }
        // A report received just after midnight can describe yesterday's sample.
        let begin = Int64(floor((day.start.timeIntervalSince1970 - 17) / 3600))
        let end = Int64(floor((day.end.timeIntervalSince1970 + 2) / 3600))
        var cloud: [SensorReading] = []
        for hour in begin...end {
            let url = dir.appendingPathComponent("\(hour).json")
            for r in try hourlyRows(url) {
                let time = Date(timeIntervalSince1970: Double(r[0]) / 1000)
                cloud.append(SensorReading(time: time, temperature: Double(r[1]) / 100,
                                           humidity: Double(r[2]) / 100))
            }
        }
        guard !cloud.isEmpty else { return local }
        // Prefer server measurement times to local receipt times. Do not erase
        // LAN-only readings or confuse a subsequent sample with a stable value.
        var result = cloud.filter { $0.time >= day.start && $0.time < day.end }
        for row in local {
            let time = row.sampleTime
            var low = 0, high = cloud.count
            while low < high {
                let mid = (low + high) / 2
                if cloud[mid].time.timeIntervalSince(time) <= -1.2 { low = mid + 1 } else { high = mid }
            }
            let overlap = cloud[low...].prefix { $0.time.timeIntervalSince(time) < 1.2 }.contains {
                (row.temperature == nil || $0.temperature == row.temperature) &&
                (row.humidity == nil || $0.humidity == row.humidity)
            }
            if !overlap { result.append(row) }
        }
        if !local.isEmpty { result.sort { $0.time < $1.time } }
        return result
    }
}
