import SwiftUI

// Демонстрация полностью изолирована от HeaterStore и DieselPilotAPI.
private enum DemoPage: Int, CaseIterable, Identifiable {
    case welcome = 1, search, found, wifi, connecting, pair, waiting, added, devices
    case running, starting, stopping, settings, device, connection, radio, diagnostics, notifications, service
    case noResponse, off, power, notFound, wifiError
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .welcome: return "Первый вход"
        case .search: return "Поиск устройства"
        case .found: return "Модуль найден"
        case .wifi: return "Домашняя сеть"
        case .connecting: return "Подключение модуля"
        case .pair: return "Привязка отопителя"
        case .waiting: return "Ожидание ответа"
        case .added: return "Устройство добавлено"
        case .devices: return "Список устройств"
        case .running: return "Работает"
        case .starting: return "Запуск"
        case .stopping: return "Остановка"
        case .settings: return "Настройки"
        case .device: return "Устройство"
        case .connection: return "Подключение"
        case .radio: return "Радиосвязь"
        case .diagnostics: return "Диагностика"
        case .notifications: return "Уведомления"
        case .service: return "Обслуживание"
        case .noResponse: return "Нет ответа отопителя"
        case .off: return "Отопитель выключен"
        case .power: return "Режим мощности"
        case .notFound: return "Модуль не найден"
        case .wifiError: return "Ошибка подключения"
        }
    }
    var dashboard: Bool { [.running, .starting, .stopping, .noResponse, .off, .power].contains(self) }
}

struct DemoView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var page: DemoPage
    @State private var showPages = false
    @State private var temperature = 35
    @State private var level = 3
    @State private var name = "Отопитель в гараже"
    @State private var ssid = "Гараж"
    @State private var password = ""
    @State private var version = "AUTO"
    @State private var startNotice = true
    @State private var errorNotice = true
    @State private var connectionNotice = false
    @State private var demoPriming = false
    @State private var demoUpdateStarted: Date?
    @State private var confirmReset = false
    private let accent = Color(red: 1, green: 0.70, blue: 0.41)
    private let card = Color(white: 0.12)

    init() {
        var initial = DemoPage.running
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let position = arguments.firstIndex(of: "-ui-demo-page"), arguments.indices.contains(position + 1),
           let number = Int(arguments[position + 1]), let selected = DemoPage(rawValue: number) {
            initial = selected
        }
        #endif
        _page = State(initialValue: initial)
    }

    var body: some View {
        NavigationStack {
            Group {
                if page.dashboard {
                    demoContent.refreshable {
                        let before = page
                        do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
                        if before == .noResponse && page == before { page = .running }
                    }
                } else {
                    demoContent
                }
            }
            .background(Color.black)
            .safeAreaInset(edge: .bottom) {
                if let title = dockedTitle {
                    action(title) { advanceDocked() }.padding(.horizontal).padding(.bottom, 8).background(Color.black)
                }
            }
            .navigationTitle(page.dashboard ? name : page.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(page.dashboard ? .hidden : .visible, for: .navigationBar)
            .safeAreaInset(edge: .top, spacing: 0) {
                if page.dashboard {
                    DashboardHeader(title: name, back: { if page == .running { dismiss() } else { page = previous(page) } }, settings: { page = .settings }, screens: { showPages = true })
                        .background(Color.black)
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        if page == .running { dismiss() } else { page = previous(page) }
                    } label: { Image(systemName: "chevron.left") }
                        .accessibilityLabel(page == .running ? "Закрыть демо" : "Назад")
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if page.dashboard { Button { page = .settings } label: { Image(systemName: "gearshape") }.accessibilityLabel("Настройки") }
                    Button { showPages = true } label: { Image(systemName: "square.grid.2x2") }.accessibilityLabel("Все экраны демо")
                }
            }
            .alert("Сбросить демоустройство?", isPresented: $confirmReset) {
                Button("Сбросить демоустройство", role: .destructive) {
                    demoUpdateStarted = nil
                    temperature = 35
                    level = 3
                    name = "Отопитель в гараже"
                    ssid = ""
                    password = ""
                    version = "V2"
                    demoPriming = false
                    startNotice = true
                    errorNotice = true
                    connectionNotice = false
                    page = .welcome
                }
                Button("Отмена", role: .cancel) { confirmReset = false }
            } message: {
                Text("Сбросятся только данные демо. Настройки настоящего пульта сохранятся.")
            }
            .sheet(isPresented: $showPages) {
                NavigationStack {
                    List(DemoPage.allCases) { item in
                        Button(item.title) { page = item; showPages = false }
                    }.navigationTitle("Экраны демо")
                        .toolbar { Button("Готово") { showPages = false } }
                }.preferredColorScheme(.dark)
            }
        }.preferredColorScheme(.dark).tint(accent)
    }

    @ViewBuilder private var demoBanner: some View {
        let banner = Text("ДЕМО · данные и действия условные")
            .font(.system(size: 9, weight: .semibold)).foregroundStyle(accent)
            .frame(maxWidth: .infinity)
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-ui-demo-gallery") {
            Button {
                if let next = DemoPage(rawValue: page.rawValue + 1) { page = next }
            } label: { banner.contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .accessibilityIdentifier("demoBanner")
            .accessibilityValue(Text(String(page.rawValue)))
        } else {
            banner.accessibilityIdentifier("demoBanner")
        }
        #else
        banner.accessibilityIdentifier("demoBanner")
        #endif
    }

    private var demoContent: some View {
        AdaptiveVerticalScroll {
            VStack(spacing: 10) {
                demoBanner
                if page.dashboard { dashboard } else { pageContent }
            }.padding(.horizontal, 12).padding(.vertical, 6)
        }
    }

    private var dashboard: some View {
        VStack(spacing: 8) {
            VStack(spacing: 6) {
                HStack { Circle().fill(page == .noResponse || page == .off ? Color.gray : Color.green).frame(width: 11, height: 11); Text(dashboardStatus).font(.title2.bold()) }
                Text(page == .noResponse ? "Последние данные устарели" : "В сети").foregroundStyle(.secondary)
                DashboardClimateView(climate: DashboardClimate(
                    controller: page == .noResponse ? nil : ControllerClimate(temperature: 9.4, humidity: 52.6, ageMs: 0),
                    room: page == .noResponse ? nil : 9
                ))
            }.frame(maxWidth: .infinity).padding(12).background { DashboardCardBackground(color: card, accent: accent) }
                .accessibilityElement(children: .contain).accessibilityIdentifier("ambientTemperatureCard")
            HeatExchangerCard(value: page == .noResponse ? "— °C" : "126 °C", hasData: page != .noResponse)
            if page != .noResponse {
                    HStack {
                        Text(page == .power ? "Уровень мощности" : "Заданная температура").frame(maxWidth: 120, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("−") { change(-1) }.buttonStyle(AdjustmentButtonStyle()).accessibilityLabel("Уменьшить")
                        Text(page == .power ? "\(level) из 6" : "\(temperature) °C").font(.title2.bold()).foregroundStyle(accent)
                        Button("+") { change(1) }.buttonStyle(AdjustmentButtonStyle()).accessibilityLabel("Увеличить")
                }.padding(12).background(card, in: RoundedRectangle(cornerRadius: 14))
                    .overlay { RoundedRectangle(cornerRadius: 14).stroke(Color.white.opacity(0.13), lineWidth: 1) }
            }
            if page == .noResponse {
                action("Проверить связь") { page = .running }
                Text("Управление недоступно · Нет данных об ошибках").foregroundStyle(.secondary)
            } else {
                HStack(spacing: 0) {
                    modeButton("По температуре", selected: page != .power) { page = .running }
                    modeButton("По мощности", selected: page == .power) { page = .power }
                }.padding(4).background(card, in: Capsule())
                Text("Работа отопителя").font(.title2.bold()).frame(maxWidth: .infinity, alignment: .leading)
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    tile("Насос", page == .running || page == .power ? "Подача топлива" : "Остановлен", "fuelpump", active: page == .running || page == .power)
                    tile("Вентилятор", page == .off ? "Остановлен" : "Работает", "fan", active: page != .off, spinning: page != .off)
                    tile("Свеча накала", page == .starting ? "Работает" : "Выключена", "bolt", active: page == .starting)
                }
                HStack {
                    Button { demoPriming.toggle() } label: {
                        tile("Прокачка топлива", demoPriming ? "Демо · работает" : "Демо · выключена", "priming", active: demoPriming, spinning: demoPriming, horizontal: true)
                    }.buttonStyle(.plain).frame(maxWidth: .infinity).accessibilityLabel("Прокачка топлива").accessibilityValue(demoPriming ? "Демо · работает" : "Демо · выключена").accessibilityIdentifier("demoPriming").accessibilityHint("Переключить анимацию прокачки в демо")
                    tile("Продувка", page == .stopping ? "Охлаждение" : "Выключена", "wind", active: page == .stopping, horizontal: true)
                }
                action(page == .off ? "Запустить отопитель" : "Остановить отопитель", destructive: page != .off) {
                    page = page == .off ? .starting : .stopping
                }
                if page == .starting { action("Показать работу") { page = .running } }
                if page == .stopping { action("Показать выключенное состояние") { page = .off } }
                DashboardFooter(voltage: "12,6 В", error: "Нет ошибок")
            }
        }
    }
    private var dashboardStatus: String {
        switch page { case .off: return "Выключен"; case .starting: return "Запуск"; case .stopping: return "Остановка"; case .noResponse: return "Нет ответа отопителя"; default: return "Работает" }
    }
    private func change(_ by: Int) { if page == .power { level = min(6, max(1, level + by)) } else { temperature = min(35, max(5, temperature + by)) } }
    private func modeButton(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).font(.subheadline.bold()).frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle()).foregroundStyle(selected ? .black : .white).background(selected ? accent : .clear, in: Capsule()) }
    }
    private func tile(_ title: String, _ detail: String, _ symbol: String, active: Bool = false, spinning: Bool = false, horizontal: Bool = false) -> some View {
        IndicatorTile(title: title, detail: detail, symbol: symbol, accent: accent, background: card, active: active, spinning: spinning, horizontal: horizontal)
    }
    private func action(_ title: String, destructive: Bool = false, perform: @escaping () -> Void) -> some View {
        Button(action: perform) { HStack { if title == "Остановить отопитель" { Image(systemName: "stop") }; Text(title) }.font(.headline).frame(maxWidth: .infinity, minHeight: 52).foregroundStyle(destructive ? .white : .black).background(destructive ? Color(red: 0.54, green: 0.22, blue: 0.18) : accent, in: RoundedRectangle(cornerRadius: 14)) }
    }
    private func row(_ title: String, _ value: String, symbol: String = "circle") -> some View {
        HStack { Image(systemName: symbol).foregroundStyle(accent).frame(width: 28); Text(title); Spacer(); Text(value).foregroundStyle(.secondary) }.padding().frame(minHeight: 54).background(card, in: RoundedRectangle(cornerRadius: 14))
    }
    private func nextRow(_ title: String, _ symbol: String, _ next: DemoPage) -> some View {
        Button { page = next } label: { HStack { Image(systemName: symbol).foregroundStyle(accent).frame(width: 28); Text(title); Spacer(); Image(systemName: "chevron.right") }.padding().frame(minHeight: 54).background(card, in: RoundedRectangle(cornerRadius: 14)) }.buttonStyle(.plain)
    }
    @ViewBuilder private var pageContent: some View {
        switch page {
        case .welcome:
            hero("heater.vertical", "Добавьте отопитель", "")
        case .search:
            hero("magnifyingglass", "Ищем модуль рядом", "Подайте питание на ESP32")
            action("Модуль найден") { page = .found }
            Button("Показать отсутствие результата") { page = .notFound }
        case .found:
            row("Модуль отопителя", "ESP32 обнаружен", symbol: "cpu")
        case .wifi, .wifiError:
            VStack(alignment: .leading, spacing: 12) {
                Text("Сеть Wi‑Fi"); TextField("Название сети", text: $ssid).textFieldStyle(.roundedBorder)
                Text("Пароль сети"); SecureField("Пароль", text: $password).textFieldStyle(.roundedBorder)
            }.padding().background(card, in: RoundedRectangle(cornerRadius: 16))
            if page == .wifiError { Text("Не удалось подключиться к Wi‑Fi").foregroundStyle(.red) }
            if page == .wifiError { action("Попробовать снова") { page = .connecting } }
            if page == .wifi { Button("Показать ошибку подключения") { page = .wifiError } }
        case .connecting:
            hero("wifi", "Подключаем ESP32…", "Демонстрация этапов подключения")
            row("Модуль найден", "Готово", symbol: "checkmark.circle")
            row("Подключение к роутеру", "Ожидание", symbol: "wifi")
            row("Проверка связи с модулем", "Ожидание", symbol: "network")
            action("Продолжить") { page = .pair }
        case .pair:
            hero("antenna.radiowaves.left.and.right", "ESP32 в сети", "Включите режим привязки на панели отопителя")
            action("Начать привязку") { page = .waiting }
            nextRow("Параметры протокола", "gearshape", .radio)
        case .waiting:
            hero("clock", "Ожидаем ответ отопителя…", "Демонстрационное ожидание")
            row("Связь с ESP32", "Есть", symbol: "checkmark.circle")
            row("Ответ отопителя", "Ожидаем", symbol: "clock")
            action("Показать ответ") { page = .added }
            action("Отменить", destructive: true) { page = .pair }
        case .added:
            hero("checkmark.circle", "Отопитель отвечает", "")
            TextField("Имя устройства", text: $name).textFieldStyle(.roundedBorder)
        case .devices:
            nextRow(name, "heater.vertical", .running)
        case .settings:
            hero("heater.vertical", name, "Связь с ESP32 · Есть\nОтопитель · Отвечает")
            nextRow("Устройство", "cpu", .device)
            nextRow("Подключение", "wifi", .connection)
            nextRow("Радиосвязь", "link", .radio)
            nextRow("Диагностика", "waveform.path.ecg", .diagnostics)
            nextRow("Уведомления", "bell", .notifications)
            nextRow("Обслуживание", "wrench", .service)
        case .device:
            TextField("Имя устройства", text: $name).textFieldStyle(.roundedBorder)
            row("Модуль", "ESP32", symbol: "cpu")
            row("Версия прошивки", demoFirmware.installed?.label ?? "Нет данных", symbol: "info.circle")
            demoFirmwareLink
            action("Сохранить") { page = .settings }
        case .connection:
            row("Модуль в сети", "Есть", symbol: "checkmark.circle")
            row("Сеть Wi‑Fi", ssid, symbol: "wifi")
            row("Частота", "2,4 ГГц", symbol: "antenna.radiowaves.left.and.right")
            row("IP-адрес", "192.168.1.45", symbol: "network")
            action("Сменить сеть") { page = .wifi }
        case .radio:
            row("Отопитель отвечает", "Есть", symbol: "checkmark.circle")
            row("Протокол", "V2", symbol: "link")
            row("CC1101", "Отвечает по SPI", symbol: "cpu")
            row("Сигнал отопителя", "Сильный · −64 дБм", symbol: "antenna.radiowaves.left.and.right")
            RadioProtocolPicker(version: $version)
            action("Привязать заново") { page = .pair }
        case .diagnostics:
            row("CC1101", "Отвечает по SPI", symbol: "cpu")
            row("Сигнал отопителя", "Сильный · −64 дБм", symbol: "antenna.radiowaves.left.and.right")
            row("Сигнал Wi‑Fi", "−52 дБм", symbol: "wifi")
            row("Питание", "12,6 В", symbol: "battery.100")
            row("У пульта", "9,4 °C · 52,6 %", symbol: "drop")
            row("Теплообменник", "126 °C", symbol: "thermometer.medium")
            row("Насос", "3,2 Гц", symbol: "fuelpump")
            row("Вентилятор", "Нет данных", symbol: "fan")
            row("Последний ответ", "Только что", symbol: "clock")
            row("Ошибки", "Нет", symbol: "exclamationmark.triangle")
        case .notifications:
            VStack { Toggle("Запуск подтверждён", isOn: $startNotice); Divider(); Toggle("Ошибка отопителя", isOn: $errorNotice); Divider(); Toggle("Потеря связи", isOn: $connectionNotice) }.tint(accent).padding().background(card, in: RoundedRectangle(cornerRadius: 16))
            Text("Демонстрация не отправляет уведомления. Фоновые уведомления требуют отдельной настройки.").font(.footnote).foregroundStyle(.secondary)
        case .service:
            demoFirmwareLink
            action("Перезагрузить модуль") { page = .settings }
            action("Удалить из приложения", destructive: true) { page = .welcome }
            action("Полный сброс", destructive: true) { confirmReset = true }
            Text("В деморежиме эти действия ничего не изменяют на устройстве.").font(.footnote).foregroundStyle(.secondary)
        case .notFound:
            hero("cpu", "Модуль не найден", "Убедитесь, что ESP32 включена и находится рядом")
            action("Повторить поиск") { page = .search }
            Button("Ручное подключение") { page = .found }
        default: EmptyView()
        }
    }
    private var demoFirmware: FirmwareInfo { demoStatus(at: Date()) }
    private func demoStatus(at time: Date) -> FirmwareInfo {
        let elapsed = demoUpdateStarted.map { max(0, time.timeIntervalSince($0)) } ?? 0
        let done = elapsed >= 9
        let latest = FirmwareInfo.Release(version: "1.5.0", build: 5)
        let phase = done ? "installed" : (demoUpdateStarted == nil ? "idle" : (elapsed >= 3 ? "rebooting" : "sending"))
        return FirmwareInfo(installed: done ? latest : .init(version: "1.5.0", build: 4),
                            latest: latest, phase: phase, reason: done ? "current" : nil,
                            canInstall: demoUpdateStarted == nil, progress: Int(min(100, elapsed * 34)))
    }

    private var demoFirmwareLink: some View {
        NavigationLink {
            TimelineView(.periodic(from: .now, by: 0.25)) { context in
                let info = demoStatus(at: context.date)
                let restart = demoUpdateStarted.flatMap { start -> FirmwareRestart? in
                    guard info.phase == "rebooting" else { return nil }
                    return FirmwareRestart(began: start.addingTimeInterval(3),
                        online: context.date.timeIntervalSince(start) >= 5 ? start.addingTimeInterval(5) : nil)
                }
                FirmwareScreen(name: name, demo: true, info: info, error: nil, pending: info.installing,
                               restart: restart, sending: false, refresh: {}, install: { _, _ in demoUpdateStarted = Date() })
            }
        } label: {
            Label("Обновление прошивки", systemImage: "arrow.down.circle")
                .frame(maxWidth: .infinity, minHeight: 48).contentShape(Rectangle())
        }
    }

    private func hero(_ symbol: String, _ title: String, _ detail: String) -> some View {
        VStack(spacing: 18) {
            if symbol == "heater.vertical" { HeaterGlyph().frame(width: 80, height: 80) }
            else { Image(systemName: symbol).font(.system(size: 52)).foregroundStyle(accent) }
            Text(title).font(.title2.bold()).multilineTextAlignment(.center)
            if !detail.isEmpty { Text(detail).foregroundStyle(.secondary).multilineTextAlignment(.center) }
        }.frame(maxWidth: .infinity, minHeight: 210).padding().background(card, in: RoundedRectangle(cornerRadius: 20))
    }
    private var dockedTitle: String? {
        switch page {
        case .welcome, .devices: return "Добавить устройство"
        case .found: return "Подключиться"
        case .wifi: return "Подключить к Wi‑Fi"
        case .added: return "Готово"
        default: return nil
        }
    }
    private func advanceDocked() {
        switch page {
        case .welcome, .devices: page = .search
        case .found: page = .wifi
        case .wifi: page = .connecting
        case .added: page = .devices
        default: break
        }
    }
    private func previous(_ page: DemoPage) -> DemoPage {
        switch page {
        case .device, .connection, .radio, .diagnostics, .notifications, .service: return .settings
        case .settings, .starting, .stopping, .noResponse, .off, .power: return .running
        case .search, .notFound: return .welcome
        case .found: return .search
        case .wifi, .wifiError: return .found
        case .connecting: return .wifi
        case .pair: return .connecting
        case .waiting: return .pair
        case .added: return .waiting
        case .devices: return .added
        default: return .running
        }
    }
}
