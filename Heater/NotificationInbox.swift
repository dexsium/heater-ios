import SwiftUI
import Combine

extension NoticeKind {
    func inboxKey(_ deviceID: UUID) -> String { "inbox.\(deviceID).\(rawValue)" }
    func enabled(_ deviceID: UUID, defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: inboxKey(deviceID)) as? Bool ?? true
    }
    static func classify(_ text: String) -> Self? {
        // Compatibility with the activity API of relay 1.9.0.
        if text.hasPrefix("Запуск подтверждён") { return .started }
        if text.hasPrefix("Идёт остановка") { return .stopping }
        if text.hasPrefix("Продувка завершена") || text == "Отопитель выключен" { return .stopped }
        if text.hasPrefix("Ошибка отопителя") { return .error }
        if text.hasPrefix("Нет свежего ответа") { return .lost }
        if text == "Связь восстановлена" { return .restored }
        if text.hasPrefix("Мало топлива") { return .lowFuel }
        if text.hasPrefix("Питание ниже") || text.hasPrefix("Питание выше") ||
           text.hasPrefix("Низкое напряжение питания") || text.hasPrefix("Высокое напряжение питания") { return .lowVoltage }
        if text.contains(" · ") || text.hasPrefix("Задание") || text.hasPrefix("Запланирован") || text.hasPrefix("Таймер") { return .schedule }
        return nil
    }
    var symbol: String {
        switch self {
        case .error: return "exclamationmark.triangle.fill"
        case .started: return "flame.fill"
        case .stopping: return "fanblades"
        case .stopped: return "power"
        case .lost: return "wifi.slash"
        case .restored: return "wifi"
        case .lowVoltage: return "battery.25"
        case .lowFuel: return "fuelpump.fill"
        case .schedule: return "clock"
        }
    }
}

@MainActor final class NotificationInbox: ObservableObject {
    static let shared = NotificationInbox()
    struct Item: Identifiable, Codable {
        let id: UUID
        let device: UUID
        let kind: NoticeKind
        let time: Date
        let text: String
        var read: Bool
        let remote: Int?
    }
    struct Banner: Identifiable {
        let id = UUID()
        let title: String
        let text: String
        let symbol: String
    }
    @Published private(set) var items: [Item]
    @Published var banner: Banner?
    @Published var showing = false
    @Published private(set) var failed: Set<UUID> = []
    private let defaults: UserDefaults
    private var syncing: Set<UUID> = []
    private let key = "notice.history.v1"
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.items = (try? JSONDecoder().decode([Item].self, from: defaults.data(forKey: "notice.history.v1") ?? Data())) ?? []
    }
    var unread: Int { items.filter { !$0.read }.count }
    private func persist() {
        items.sort { $0.time > $1.time }
        if items.count > 300 { items.removeLast(items.count - 300) }
        if let data = try? JSONEncoder().encode(items) { defaults.set(data, forKey: key) }
    }
    func mark(_ id: UUID? = nil) {
        for index in items.indices where id == nil || items[index].id == id { items[index].read = true }
        persist()
    }
    func remove(_ id: UUID) {
        items.removeAll { $0.device == id }
        failed.remove(id)
        defaults.removeObject(forKey: "notice.cursor.\(id)")
        for kind in NoticeKind.allCases { defaults.removeObject(forKey: kind.inboxKey(id)) }
        persist()
    }
    @discardableResult
    func record(_ kind: NoticeKind, device: SavedDevice, text: String, date: Date = .now,
                remote: Int? = nil, announce: Bool = true) -> Bool {
        guard kind.enabled(device.id, defaults: defaults) else { return false }
        let twin = items.firstIndex { row in
            row.device == device.id && row.kind == kind && (row.remote == nil || remote == nil) &&
                abs(row.time.timeIntervalSince(date)) <= 35 && (kind != .schedule || row.text == text)
        }
        if let index = twin {
            if let remote, items[index].remote == nil {
                let item = items[index]
                items[index] = Item(id: item.id, device: device.id, kind: kind, time: date,
                                    text: item.text, read: item.read, remote: remote)
            }
            return false
        }
        items.insert(Item(id: UUID(), device: device.id, kind: kind, time: date, text: text,
                          read: false, remote: remote), at: 0)
        if remote == nil { persist() }
        if announce && !showing { banner = Banner(title: device.name, text: text, symbol: kind.symbol) }
        return true
    }
    func merge(_ events: [HeaterActivity.Event], device: SavedDevice) {
        let key = "notice.cursor.\(device.id)"
        let cursor = defaults.integer(forKey: key)
        var added = 0
        for event in events.sorted(by: { $0.id < $1.id }) where event.id > cursor {
            guard let kind = NoticeKind.classify(event.text) else { continue }
            let date = Date(timeIntervalSince1970: Double(event.at))
            if record(kind, device: device, text: event.text, date: date, remote: event.id, announce: false) { added += 1 }
        }
        guard let latest = events.map(\.id).max(), latest > cursor else { return }
        persist()
        defaults.set(latest, forKey: key)
        if added > 0 && !showing, let row = items.first(where: { $0.device == device.id && !$0.read }) {
            banner = Banner(title: added == 1 ? device.name : "\(device.name) · новых событий \(added)",
                            text: row.text, symbol: row.kind.symbol)
        }
    }
    func sync(_ store: HeaterStore) async {
        for device in store.devices where device.cloudDeviceID != nil {
            if Task.isCancelled { return }
            guard syncing.insert(device.id).inserted else { continue }
            defer { syncing.remove(device.id) }
            do {
                guard let (client, id) = try store.cloudClient(for: device) else { continue }
                let activity = try await client.activity(deviceID: id)
                guard !Task.isCancelled, store.devices.contains(where: { $0.id == device.id && $0.cloudDeviceID == id }) else { continue }
                failed.remove(device.id)
                merge(activity.events, device: device)
            } catch {
                if !Task.isCancelled { failed.insert(device.id) }
            }
        }
    }
}

struct InboxBell: View {
    @ObservedObject private var inbox = NotificationInbox.shared
    var body: some View {
        Button { inbox.showing = true } label: {
            Image(systemName: inbox.unread > 0 ? "bell.fill" : "bell")
                .frame(width: 44, height: 44)
                .overlay(alignment: .topTrailing) {
                    if inbox.unread > 0 {
                        Text(inbox.unread > 99 ? "99+" : String(inbox.unread))
                            .font(.system(size: 11, weight: .bold, design: .rounded))
                            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.72)
                            .foregroundStyle(.white)
                            .frame(width: 20, height: 20)
                            .background(.red, in: Circle())
                            .accessibilityHidden(true)
                            .allowsHitTesting(false)
                    }
                }.contentShape(Rectangle())
        }.accessibilityLabel("Уведомления").accessibilityValue("Новых \(inbox.unread)").accessibilityIdentifier("inboxBell")
    }
}

struct InboxOverlay: ViewModifier {
    @EnvironmentObject private var store: HeaterStore
    @Environment(\.scenePhase) private var phase
    @ObservedObject private var inbox = NotificationInbox.shared
    func body(content: Content) -> some View {
        content
            .task(id: phase) {
                guard phase == .active else { return }
                while !Task.isCancelled {
                    await inbox.sync(store)
                    do { try await Task.sleep(for: .seconds(60)) } catch { break }
                }
            }
            .overlay(alignment: .top) {
                if let banner = inbox.banner, !inbox.showing {
                    HStack(spacing: 12) {
                        Button {
                            inbox.banner = nil
                            inbox.showing = true
                        } label: {
                            HStack {
                                Image(systemName: banner.symbol).foregroundStyle(.orange).font(.title2)
                                VStack(alignment: .leading) {
                                    Text(banner.title).font(.headline).lineLimit(1)
                                    Text(banner.text).font(.subheadline).lineLimit(2)
                                }.foregroundStyle(.primary).frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }.buttonStyle(.plain)
                        Button { inbox.banner = nil } label: { Image(systemName: "xmark.circle.fill").frame(width: 36, height: 44) }
                            .accessibilityLabel("Скрыть")
                    }.padding(12).background {
                        HeaterCardSurface().background(DashboardBackdrop.top, in: RoundedRectangle(cornerRadius: 14))
                    }
                        .padding(.horizontal).shadow(radius: 8)
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .task(id: banner.id) {
                            do { try await Task.sleep(for: .seconds(5)) } catch { return }
                            if inbox.banner?.id == banner.id { inbox.banner = nil }
                        }
                }
            }
            .animation(.easeOut(duration: 0.22), value: inbox.banner?.id)
            .sheet(isPresented: $inbox.showing) {
                NavigationStack {
                    HeaterList {
                        if !inbox.failed.isEmpty {
                            Label("Показаны сохранённые события. Потяните вниз для синхронизации.", systemImage: "wifi.slash")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        if inbox.items.isEmpty {
                            ContentUnavailableView("Пока нет событий", systemImage: "bell",
                                description: Text("Здесь появятся сообщения ваших отопителей."))
                        }
                        ForEach(inbox.items) { item in
                            Button { inbox.mark(item.id) } label: {
                                HStack(alignment: .top, spacing: 12) {
                                    Image(systemName: item.kind.symbol).foregroundStyle(.orange).frame(width: 22)
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(store.devices.first(where: { $0.id == item.device })?.name ?? "Отопитель")
                                            .font(.headline)
                                        Text(item.text).font(.subheadline)
                                        Text(item.time, format: .dateTime.day().month().hour().minute().second())
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if !item.read { Circle().fill(.orange).frame(width: 8, height: 8) }
                                }.padding(.vertical, 5)
                            }.buttonStyle(.plain)
                        }
                    }.navigationTitle("Уведомления")
                        .task { inbox.banner = nil; await inbox.sync(store) }
                        .refreshable { await inbox.sync(store) }
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Готово") { inbox.showing = false }
                            }
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Прочитать все") { inbox.mark() }.disabled(inbox.unread == 0)
                            }
                        }
                }.preferredColorScheme(.dark)
            }
    }
}
