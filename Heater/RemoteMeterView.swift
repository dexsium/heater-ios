import SwiftUI

struct RemoteMeterReading: Decodable {
    let phase: String
    let seconds: Int?
    let khz: Int?
    let peak: Int?
    let floor: Int?
    let bursts: Int?

    var active: Bool { phase == "quiet" || phase == "listen" }

    var frequency: String? {
        guard phase == "done", let khz, (433070...434770).contains(khz), (khz - 433070) % 50 == 0,
              let bursts, bursts >= 3, let peak, let floor, (-90 ... -10).contains(peak),
              (-138 ... -24).contains(floor), peak - floor >= 14 else { return nil }
        return String(format: "≈ %.3f МГц", locale: Locale(identifier: "ru_RU"), Double(khz) / 1000)
    }

    var hint: String {
        switch phase {
        case "quiet": return "Измеряем фон. Пока не нажимайте кнопки."
        case "listen": return "По очереди коротко нажимайте «+» и «−» каждые 1–2 секунды."
        case "done" where frequency != nil: return "Обнаружен повторяющийся сигнал. Для сравнения повторите замер без нажатий."
        case "no_signal": return "Сигнал не обнаружен. Поднесите брелок ближе и повторите замер."
        case "weak": return "Мало повторов. Попробуйте ещё раз, делая паузы между нажатиями."
        case "ambiguous": return "Обнаружено несколько сильных сигналов. Смените место и повторите замер."
        case "overload": return "Сигнал слишком сильный. Отодвиньте брелок от пульта."
        case "edge": return "Сигнал у границы диапазона. Определить частоту не удалось."
        case "paired": return "Отопитель уже привязан. Проверка прервала бы радиосвязь с ним."
        case "busy": return "Пульт занят другой операцией. Повторите позже."
        case "chip": return "Пульт не видит радиомодуль CC1101."
        case "different_module": return "По этому адресу отвечает другой пульт."
        case "cancelled": return "Замер остановлен."
        default: return "Недостаточно данных. Проверьте подключение и повторите замер."
        }
    }
}

struct RemoteMeterView: View {
    @EnvironmentObject private var store: HeaterStore
    let deviceID: UUID
    @State private var task: Task<Void, Never>?
    @State private var result: RemoteMeterReading?
    @State private var note: String?
    private let path = "/api/v1/radio/meter"
    private let accent = Color(red: 1, green: 0.70, blue: 0.41)

    var body: some View {
        List {
            Section {
                VStack(spacing: 16) {
                    Image(systemName: "waveform")
                        .font(.largeTitle).foregroundStyle(accent)
                        .symbolEffect(.variableColor.iterative, isActive: result?.phase == "listen")
                    if let frequency = result?.frequency {
                        Text(frequency).font(.largeTitle.bold()).foregroundStyle(accent)
                            .minimumScaleFactor(0.65).lineLimit(1)
                    }
                    if let result, result.active, let seconds = result.seconds {
                        Text("\(seconds) с").font(.title.bold().monospacedDigit())
                            .contentTransition(.numericText())
                        let duration = result.phase == "quiet" ? 6 : 36
                        ProgressView(value: Double(duration - min(duration, max(0, seconds))), total: Double(duration))
                            .tint(accent)
                    } else if task != nil && result == nil { ProgressView() }
                    Text(note ?? result?.hint ?? "Узнайте примерную частоту штатного брелока до привязки отопителя.")
                        .multilineTextAlignment(.center)
                }.padding(.vertical).frame(maxWidth: .infinity)
                if let result, result.frequency != nil, let peak = result.peak, let floor = result.floor, let bursts = result.bursts {
                    LabeledContent("Пик сигнала", value: "\(peak) дБм")
                    LabeledContent("Фон", value: "\(floor) дБм")
                    LabeledContent("Всплески", value: "\(bursts)")
                }
                if let task {
                    Button("Остановить замер", role: .cancel) { task.cancel() }
                } else {
                    Button { task = Task { await run() } } label: {
                        Text(result == nil ? "Начать замер" : "Повторить замер")
                            .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                    }.buttonStyle(.borderedProminent).tint(accent).foregroundStyle(.black)
                }
            }
            Section("Как проверить") {
                Text("Подключите iPhone и пульт к одной сети Wi-Fi. Положите брелок в 1–2 метрах от пульта.")
                Text("Первые 6 секунд не нажимайте кнопки. Затем 36 секунд меняйте температуру по подсказке. Не нажимайте питание и прокачку.")
                Text("Пульт только слушает диапазон 433,070–434,770 МГц. Ответ отопителя не нужен. По одной частоте нельзя определить протокол.")
                    .foregroundStyle(.secondary)
            }
        }
        .heaterPageBackground()
        .navigationTitle("Проверить брелок")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { task?.cancel() }
    }

    @MainActor private func run() async {
        defer { task = nil }
        guard let device = store.devices.first(where: { $0.id == deviceID }) else { return }
        result = nil
        note = "Подключаемся к пульту…"
        let api = store.api
        let attempt = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        var host: String?
        do {
            let target = try await ModuleWiFi.resolve(api: api, host: device.host, expectedID: device.moduleID)
            try Task.checkCancellation()
            guard target.info.meterApi == 1, let id = target.info.moduleID, ModuleWiFi.bonjourName(id) != nil else {
                note = "Обновите прошивку пульта до сборки 21 или новее."
                return
            }
            host = target.host
            // Recover a lost POST response by checking the same attempt, never by starting a new one.
            var data = try? await api.radioPost(host: target.host, path: path, fields: ["module": id, "attempt": attempt])
            let until = ContinuousClock.now.advanced(by: .seconds(65))
            while ContinuousClock.now < until {
                try Task.checkCancellation()
                if let data {
                    let reading = try JSONDecoder().decode(RemoteMeterReading.self, from: data)
                    result = reading
                    note = nil
                    if !reading.active { return }
                } else {
                    result = nil
                    note = "Уточняем результат замера…"
                }
                try await Task.sleep(for: .seconds(1))
                data = try? await api.request(host: target.host, path: path,
                    query: [URLQueryItem(name: "attempt", value: attempt)], timeout: 3)
            }
            throw URLError(.timedOut)
        } catch {
            result = nil
            note = Task.isCancelled ? "Замер отменён." : "Проверьте, что iPhone и пульт в одной сети Wi-Fi."
            if let host {
                let stopPath = path + "/stop"
                Task { @MainActor in
                    _ = try? await api.radioPost(host: host, path: stopPath, fields: ["attempt": attempt])
                }
            }
        }
    }
}
