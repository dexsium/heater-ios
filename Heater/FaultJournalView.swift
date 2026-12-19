import SwiftUI

/// No device commands. The only writes are an owner label on one observation
/// or a preference for voltage warnings.
struct FaultJournalView: View {
    let device: SavedDevice?
    let demo: Bool
    @EnvironmentObject private var store: HeaterStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @State private var report: FaultJournal?
    @State private var expanded: Int?
    @State private var loading = false
    @State private var saving = false
    @State private var message: String?
    @State private var requestID = UUID()

    private var nominal: Int { report?.nominal ?? 0 }
    private var thresholds: String {
        switch nominal {
        case 12: return "Предупреждение при напряжении ниже 11,5 В или выше 17 В."
        case 24: return "Предупреждение при напряжении ниже 18 В или выше 32 В."
        default: return "Без выбора номинала действует только предупреждение ниже 11,5 В."
        }
    }

    var body: some View {
        GeometryReader { proxy in
            let layout = DashboardLayout(size: proxy.size)
            VStack(spacing: 0) {
                HStack {
                    Button { dismiss() } label: {
                        Image(systemName: "chevron.left").font(.title3)
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }.accessibilityLabel("Назад к ошибкам")
                    Text("Журнал и питание").font(.title3.bold()).frame(maxWidth: .infinity)
                        .multilineTextAlignment(.center)
                    Button { Task { await fetch() } } label: {
                        Image(systemName: "arrow.clockwise")
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }.accessibilityLabel("Обновить журнал").disabled(loading || saving || demo)
                }.padding(9).buttonStyle(.plain)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        if demo {
                            Text("ДЕМО · Пример журнала").font(.footnote.bold()).foregroundStyle(DashboardLayout.orange)
                        }
                        if let message {
                            Text(message).foregroundStyle(DashboardLayout.hint).font(.subheadline)
                        }
                        if let report {
                            profile(layout)
                            Text("События").font(.title2.bold()).padding(.leading, 5)
                            if report.entries.isEmpty {
                                Text("Событий пока нет. Для записи ответов V1 нужна прошивка 29 или новее.")
                                    .font(.subheadline).foregroundStyle(DashboardLayout.hint)
                            } else {
                                Text("Время телефона. До 250 последних событий. Незнакомый ответ сам по себе не подтверждает неисправность.")
                                    .font(.footnote).foregroundStyle(DashboardLayout.hint)
                                ForEach(report.entries) { item in
                                    row(item, layout)
                                }
                            }
                        } else if loading {
                            ProgressView("Загрузка журнала").frame(maxWidth: .infinity).padding()
                        }
                    }
                    .frame(maxWidth: 560).padding(.horizontal, 14).padding(.bottom, 32)
                    .frame(maxWidth: .infinity)
                }.refreshable { await fetch() }
            }.foregroundStyle(.white)
                .background { DashboardBackdrop().ignoresSafeArea() }
        }
        .preferredColorScheme(.dark)
        .task(id: scene) {
            guard scene == .active else { return }
            if demo {
                let time = Int(Date().timeIntervalSince1970)
                report = FaultJournal(nominal: 12, entries: [
                    .init(id: 1, at: time-65, last: time-55, kind: "unknown", version: "V1", build: 29,
                          name: nil, voltage: nil, hits: 4, raw: "3100658E0F", prior: "3100068E0F",
                          following: "3100068E0F", panel: nil),
                    .init(id: 2, at: time-240, last: time-240, kind: "low", version: "V1", build: 29,
                          name: nil, voltage: 11, hits: 1, raw: nil, prior: nil, following: nil, panel: nil)
                ])
                return
            }
            while !Task.isCancelled {
                await fetch()
                guard device?.cloudDeviceID != nil else { return }
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
            }
        }
    }

    private func profile(_ layout: DashboardLayout) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Питание отопителя").font(.headline)
            Picker("Номинал питания", selection: Binding(get: { nominal }, set: { value in
                Task { await fetch(["nominal": value]) }
            })) {
                Text("Не задан").tag(0)
                Text("12 В").tag(12)
                Text("24 В").tag(24)
            }
            .pickerStyle(.segmented).disabled(saving || demo)
            Text(thresholds).font(.subheadline)
            Text("Выберите напряжение по маркировке. Настройка влияет только на предупреждения. Коды E-01 и E-02 по измерениям не присваиваются.")
                .font(.footnote).foregroundStyle(DashboardLayout.hint)
        }.padding(16).background { DashboardGlass(layout: layout) }
    }

    private func row(_ item: FaultJournal.Entry, _ layout: DashboardLayout) -> some View {
        let open = item.id == expanded
        return VStack(alignment: .leading, spacing: 10) {
            Button { expanded = open ? nil : item.id } label: {
                HStack(spacing: 12) {
                    Image(systemName: item.isVoltage ? "bolt" : (item.kind == "fault" ? "exclamationmark.triangle" : "questionmark.circle"))
                        .font(.title2).foregroundStyle(item.kind == "fault" ? Color.red : DashboardLayout.orange)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.title).font(.headline)
                        Text(item.date.formatted(date: .abbreviated, time: .standard))
                            .font(.footnote).foregroundStyle(DashboardLayout.hint)
                        if let voltage = item.voltageText { Text(voltage).font(.body.bold()) }
                        if let code = item.panelCode { Text("На панели · \(code)").font(.subheadline) }
                    }
                    Spacer(minLength: 2)
                    Image(systemName: open ? "chevron.up" : "chevron.down").font(.footnote.bold())
                }.frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("faultRecord-\(item.id)")
            if open {
                let comparison = report?.comparison(for: item)
                Divider()
                Text(item.version + (item.build.map { " · Сборка \($0)" } ?? ""))
                    .font(.footnote).foregroundStyle(DashboardLayout.hint)
                if let raw = FaultJournal.Entry.bytes(item.raw) {
                    if let prior = FaultJournal.Entry.bytes(item.prior) { packet("До", prior) }
                    packet("Ответ", raw)
                    if let after = FaultJournal.Entry.bytes(item.following) { packet("После", after) }
                    Text("Получено \(item.hits) · Последний ответ \(item.end.formatted(date: .abbreviated, time: .standard))")
                        .font(.footnote).foregroundStyle(DashboardLayout.hint)
                    if let comparison {
                        Text(comparison).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                    }
                    labelMenu(item)
                }
                if !demo {
                    ShareLink(item: item.export + (comparison.map { "\n" + $0 } ?? "")) {
                        Label("Поделиться записью", systemImage: "square.and.arrow.up")
                            .frame(minHeight: 44)
                    }.foregroundStyle(DashboardLayout.orange)
                }
            }
        }.padding(16).background { DashboardGlass(layout: layout) }
    }

    private func packet(_ name: String, _ value: String) -> some View {
        HStack {
            Text(name).foregroundStyle(DashboardLayout.hint)
            Spacer(minLength: 4)
            Text(value).font(.system(.subheadline, design: .monospaced)).textSelection(.enabled)
        }
    }

    private func labelMenu(_ item: FaultJournal.Entry) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Menu {
                ForEach(HeaterFault.allCases) { fault in
                    Button(fault.code) { Task { await fetch(["id": item.id, "panel": fault.id]) } }
                }
                if item.panel != nil {
                    Button("Снять отметку") { Task { await fetch(["id": item.id, "panel": 0]) } }
                }
            } label: {
                Label(item.panelCode.map { "Код на панели · \($0)" } ?? "Указать код на панели",
                      systemImage: "tag").frame(minHeight: 44)
            }.disabled(saving || demo).foregroundStyle(DashboardLayout.orange)
            Text("Отметьте только код, который видели в этот момент. Отметка не меняет расшифровку пульта.")
                .font(.footnote).foregroundStyle(DashboardLayout.hint)
        }
    }

    @MainActor private func fetch(_ change: [String: Int]? = nil) async {
        guard !demo, !saving, !loading || change != nil else { return }
        guard let device, device.cloudDeviceID != nil else {
            message = "Для удалённого журнала подключите пульт к серверу."
            return
        }
        // A successful save must always win over a slower background refresh.
        let token = UUID()
        requestID = token
        loading = true
        saving = change != nil
        defer {
            if requestID == token { loading = false; saving = false }
        }
        do {
            guard let (client, id) = try store.cloudClient(for: device) else { throw URLError(.cannotConnectToHost) }
            let next = try await client.diagnostics(deviceID: id, update: change)
            guard requestID == token, !Task.isCancelled else { return }
            report = next
            SupplyWarning.remember(next.nominal, for: device.id)
            message = nil
        } catch {
            guard requestID == token, !Task.isCancelled else { return }
            message = change == nil ? "Сервер не вернул журнал. Потяните вниз для повтора."
                : "Сохранение не подтверждено. Обновите журнал и проверьте запись."
        }
    }
}
