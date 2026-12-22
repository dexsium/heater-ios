import SwiftUI

private let smartAccent = Color(red: 1, green: 0.70, blue: 0.41)

private struct SmartLifePresence: View {
    let device: SmartLifeDevice
    let stale: Bool

    var body: some View {
        let state = stale ? nil : device.online
        HStack(spacing: 7) {
            Circle().fill(state == true ? Color.green : .secondary).frame(width: 8, height: 8)
                .accessibilityHidden(true)
            Text(state == true ? "В сети" : state == false ? "Не в сети" : "Статус неизвестен")
        }
        .font(.subheadline)
        .foregroundStyle(state == true ? Color.green : .secondary)
    }
}

struct SmartLifeCards: View {
    @ObservedObject var store: SmartLifeStore
    let configure: () -> Void
    @Environment(\.scenePhase) private var phase

    var body: some View {
        if store.linked {
            HStack {
                Text("Smart Life · \(store.devices.count)")
                    .font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                if store.loading { ProgressView().accessibilityLabel("Обновление устройств") }
                Button(action: configure) {
                    Image(systemName: "gearshape").frame(width: 44, height: 44)
                }.accessibilityLabel("Настройки Smart Life")
            }
            if store.devices.isEmpty && !store.loading && store.listError == nil {
                Text("В подключённом аккаунте пока нет устройств. Добавьте их в Smart Life и потяните список вниз.")
                    .foregroundStyle(.secondary)
            }
        }
        if let message = store.listError {
            VStack(alignment: .leading, spacing: 8) {
                Text(message).foregroundStyle(.secondary)
                Button("Повторить") { Task { await store.refresh(force: true) } }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        ForEach(store.devices) { device in
            HStack(spacing: 0) {
                NavigationLink {
                    SmartLifeDetail(store: store, deviceID: device.id)
                } label: {
                    HStack(spacing: 14) {
                        Image(systemName: device.symbol)
                            .font(.title2).foregroundStyle(smartAccent).frame(width: 30)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 6) {
                            Text(verbatim: device.displayName).font(.headline)
                                .fixedSize(horizontal: false, vertical: true)
                            SmartLifePresence(device: device, stale: store.listError != nil || store.checked == nil)
                            if device.isPlug {
                                let state = store.plugState(device.id)
                                Text(verbatim: "Мощность · " + store.powerLabel(device.id))
                                    .monospacedDigit().foregroundStyle(DashboardLayout.hint).font(.subheadline)
                                if let issue = state.commandIssue ?? state.issue {
                                    Text(issue).font(.caption).foregroundStyle(smartAccent)
                                }
                            } else if !device.isClimateSensor, let product = device.displayProductName, product != device.displayName {
                                Text(verbatim: product).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }
                        }
                        Spacer(minLength: 0)
                        if device.isClimateSensor {
                            SmartLifeSensorSummary(state: store.sensorState(device.id))
                                .layoutPriority(1).padding(.trailing, 16)
                        } else if !device.isPlug {
                            Image(systemName: "chevron.right").foregroundStyle(.secondary).accessibilityHidden(true)
                                .padding(.trailing, 16)
                        }
                    }
                    .multilineTextAlignment(.leading)
                    .padding(.leading, 16).padding(.vertical, 15).frame(maxWidth: .infinity).contentShape(Rectangle())
                    .accessibilityElement(children: .combine)
                }.buttonStyle(.plain)
                if device.isPlug {
                    PlugPowerButton(store: store, deviceID: device.id, compact: true)
                        .padding(.horizontal, 12)
                }
            }
            .background { HeaterCardSurface() }
            .task(id: phase == .active && store.checked != nil && device.isClimateSensor) {
                guard device.isClimateSensor, phase == .active, store.checked != nil else { return }
                while !Task.isCancelled {
                    await store.readSensor(id: device.id)
                    do { try await Task.sleep(for: .seconds(60)) } catch { return }
                }
            }
            .task(id: phase == .active ? store.checked : nil) {
                guard device.isPlug, store.checked != nil else { return }
                while !Task.isCancelled && phase == .active {
                    await store.liveRead(id: device.id)
                    do { try await Task.sleep(for: .seconds(max(15, store.liveInterval(device.id)))) } catch { return }
                }
            }
        }
    }
}

struct SmartLifeDetail: View {
    @ObservedObject var store: SmartLifeStore
    let deviceID: String
    @Environment(\.scenePhase) private var phase

    var body: some View {
        if store.socket(deviceID) != nil {
            SmartLifePlugView(store: store, deviceID: deviceID)
        } else if store.sensor(deviceID) != nil {
            SmartLifeSensorView(store: store, deviceID: deviceID)
        } else {
            readingsPage
        }
    }

    private var readingsPage: some View {
        HeaterList {
            if let device = store.devices.first(where: { $0.id == deviceID }) {
                Section {
                    Label(device.displayName, systemImage: device.symbol).font(.headline)
                    SmartLifePresence(device: device, stale: store.listError != nil || store.checked == nil)
                    if let product = device.displayProductName, product != device.displayName {
                        LabeledContent("Модель", value: product)
                    }
                    if let category = device.displayCategory, category != device.displayName {
                        LabeledContent("Категория", value: category)
                    }
                    LabeledContent("Устройство", value: "…\(device.id.suffix(6))")
                } footer: {
                    if let issue = store.listError { Text(issue) }
                    else if device.online == false {
                        Text("Устройство не в сети. В облаке могут оставаться прежние показания.")
                    }
                }
                if store.detail.id == deviceID {
                    details(store.detail)
                } else {
                    ProgressView("Получаем показания…")
                }
                Section {
                    Button { Task { await update(force: true) } } label: {
                        Label("Обновить показания", systemImage: "arrow.clockwise")
                    }.disabled(store.detail.loading || store.loading)
                } footer: {
                    Text("Только чтение. Время обновления показывает, когда iPhone получил ответ Tuya. Само измерение могло быть сделано раньше.")
                }
            } else {
                Text("Устройство больше не доступно в этом аккаунте.")
            }
        }
        .navigationTitle("Smart Life")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await update(force: true) }
        .task(id: phase == .active) {
            guard phase == .active else { return }
            while !Task.isCancelled {
                await update(force: false)
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
            }
        }
    }

    private func update(force: Bool) async {
        await store.refresh(force: force)
        guard !Task.isCancelled else { return }
        await store.read(id: deviceID)
    }

    @ViewBuilder private func details(_ detail: SmartLifeStore.Detail) -> some View {
        Section {
            if detail.loading { ProgressView("Обновление…") }
            if let error = detail.issue { Text(error).foregroundStyle(smartAccent) }
            if !detail.loading && detail.issue == nil && detail.rows.isEmpty {
                Text("Для этой модели Tuya не передала доступных показаний.").foregroundStyle(.secondary)
            }
            ForEach(detail.rows) { row in
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        Text(verbatim: row.title).foregroundStyle(.secondary).fixedSize()
                        Spacer(minLength: 0)
                        Text(verbatim: row.value).monospacedDigit().fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(verbatim: row.title).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Text(verbatim: row.value).monospacedDigit().fixedSize(horizontal: false, vertical: true)
                    }
                }.accessibilityElement(children: .combine)
            }
        } header: {
            Text("Показания")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if let when = detail.readAt {
                    let date = when.formatted(.dateTime.day().month().hour().minute().second().locale(Locale(identifier: "ru_RU")))
                    Text("Получено \(date)")
                }
                if detail.rawUnits && !detail.rows.isEmpty {
                    Text("У этой модели нет описания параметров. Числа без единиц показаны в исходном виде.")
                }
            }
        }
    }
}

struct SmartLifeSetup: View {
    @ObservedObject var store: SmartLifeStore
    @Environment(\.dismiss) private var dismiss
    @State private var region: SmartLifeRegion = .centralEurope
    @State private var clientID = ""
    @State private var secret = ""
    @State private var uid = ""
    @State private var replacing = false
    @State private var removing = false
    @State private var failure: String?
    @State private var job: Task<Void, Never>?
    @State private var scanner = false
    @State private var encrypted: String?
    @State private var transferDigits = ""
    @State private var unlocking = false

    private var account: SmartLifeAccount {
        SmartLifeAccount(region: region, clientID: clientID.trimmingCharacters(in: .whitespacesAndNewlines),
                         secret: secret.trimmingCharacters(in: .whitespacesAndNewlines),
                         uid: uid.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    var body: some View {
        NavigationStack {
            HeaterForm {
                if store.linked && !replacing {
                    connected
                } else if encrypted != nil {
                    unlockForm
                } else {
                    scanButton
                    guide
                    fields
                }
                if let failure {
                    Section { Text(failure).foregroundStyle(smartAccent) }
                }
            }
            .navigationTitle("Smart Life")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") { dismiss() }
                }
            }
            .confirmationDialog("Отключить Smart Life на этом iPhone?", isPresented: $removing, titleVisibility: .visible) {
                Button("Отключить", role: .destructive) {
                    Task {
                        do {
                            try await store.forgetArchives()
                            if store.disconnect() { dismiss() }
                            else { failure = "Не удалось удалить доступ. Разблокируйте iPhone и повторите." }
                        } catch { failure = "Не удалось отключить учёт на сервере. Проверьте интернет и повторите." }
                    }
                }
                Button("Отмена", role: .cancel) {}
            } message: {
                Text("Приложение остановит учёт, удалит серверные архивы розеток и датчиков этого аккаунта, свои ключи и карточки Smart Life. В Smart Life устройства останутся. Для полного отзыва доступа отвяжите аккаунт в проекте Tuya.")
            }
            .fullScreenCover(isPresented: $scanner) {
                SmartLifeScanner { payload in
                    encrypted = payload
                    clientID = ""
                    uid = ""
                    secret = ""
                    transferDigits = ""
                }
            }
            .onDisappear {
                guard !scanner else { return }
                encrypted = nil
                transferDigits = ""
                job?.cancel()
                store.cancelImport()
                secret = ""
            }
        }
    }

    @ViewBuilder private var connected: some View {
        Section {
            Label("Аккаунт подключён", systemImage: "checkmark.circle").foregroundStyle(.green)
            LabeledContent("Устройств", value: "\(store.devices.count)")
            if let when = store.checked {
                LabeledContent("Список обновлён") { Text(when, style: .time) }
            }
            if let issue = store.listError { Text(issue).foregroundStyle(smartAccent) }
            Button("Обновить список") {
                Task { await store.refresh(force: true) }
            }.disabled(store.loading)
            if store.loading { ProgressView() }
        } footer: {
            Text("Розетки и датчики температуры и влажности автоматически передают показания в архив на сервере «Отопителя». Ключ проекта хранится там в зашифрованном виде. Чтобы сменить аккаунт и отозвать доступ сервера, отключите Smart Life.")
        }
        Section {
            if !store.hasArchives {
                Button("Подключить другой аккаунт") { replacing = true }
            }
            Button("Отключить Smart Life", role: .destructive) { removing = true }
        }
    }

    @ViewBuilder private var scanButton: some View {
        Section {
            Button {
                failure = nil
                transferDigits = ""
                scanner = true
            } label: {
                Label("Сканировать QR с компьютера", systemImage: "qrcode.viewfinder")
            }.disabled(store.importing)
        } footer: {
            Text("Для записи показаний при закрытом приложении ключ проекта Tuya автоматически передаётся по HTTPS на сервер «Отопителя» при импорте розеток и датчиков температуры и влажности.")
        }
    }

    @ViewBuilder private var unlockForm: some View {
        Section {
            Label("QR-код считан", systemImage: "checkmark.circle").foregroundStyle(.green)
            Text("Нажмите «Показать код» на компьютере. Введите пять групп по четыре цифры подряд.")
            SecureField("20 цифр", text: $transferDigits)
                .textContentType(.oneTimeCode)
                .keyboardType(.numberPad)
                .privacySensitive()
                .onChange(of: transferDigits) { _, value in
                    let filtered = String(value.filter { $0.isASCII && $0.isNumber }.prefix(20))
                    if filtered != value { transferDigits = filtered }
                }
            Text("Введено \(transferDigits.count) из 20").font(.footnote).foregroundStyle(.secondary)
        }.disabled(unlocking || store.importing)
        Section {
            if unlocking || store.importing {
                ProgressView(store.importing ? "Получаем список…" : "Проверяем код…")
            } else {
                Button(replacing ? "Заменить список" : "Импортировать устройства") {
                    importTransfer()
                }.disabled(transferDigits.count != 20)
                Button("Сканировать другой код") {
                    clearTransfer()
                    scanner = true
                }
                Button("Ввести данные вручную") { clearTransfer() }
            }
        } footer: {
            Text("Данные открываются на этом iPhone. Код действует пять минут. Не отправляйте его другим людям.")
        }
    }

    private func clearTransfer() {
        encrypted = nil
        transferDigits = ""
        failure = nil
        unlocking = false
    }

    private func importTransfer() {
        guard let encrypted, !unlocking, !store.importing else { return }
        unlocking = true
        failure = nil
        let digits = transferDigits
        transferDigits = ""
        job = Task { @MainActor in
            defer { unlocking = false }
            do {
                let request = try await Task.detached(priority: .userInitiated) {
                    try SmartLifeTransfer.open(encrypted, digits: digits)
                }.value
                guard !Task.isCancelled else { return }
                let issue = await store.connect(request)
                guard !Task.isCancelled else { return }
                if let issue { failure = issue }
                else { clearTransfer(); dismiss() }
            } catch let error as SmartLifeTransfer.Issue {
                failure = error.localizedDescription
            } catch {
                failure = "Не удалось открыть данные переноса."
            }
        }
    }

    @ViewBuilder private var guide: some View {
        Section {
            Label("Все устройства из Smart Life", systemImage: "square.grid.2x2")
                .font(.headline)
            Text("Каждое устройство появится своей карточкой на экране «Мои устройства». Просмотр показаний и настройка совместимых розеток и датчиков доступны без подключения к отопителю.")
            DisclosureGroup("Как получить доступ") {
                Text("1. Откройте Tuya Developer на компьютере. Откройте Cloud → Create Cloud Project. В поле «Метод разработки» выберите «Умный дом» (Smart Home). Подключите IoT Core, управление авторизационными токенами и Smart Home Basic Service.")
                Text("2. В проекте откройте Devices → Link App Account → Add App Account → Tuya App Account Authorization.")
                Text("3. В Smart Life на iPhone нажмите «+», отсканируйте QR-код с компьютера и подтвердите доступ. Выберите Automatic Link. Проверьте список All Devices.")
                Text("4. Скопируйте UID из списка подключённых аккаунтов. Client ID и Client Secret находятся в Overview → Authorization Key.")
                Link("Инструкция Tuya", destination: URL(string: "https://developer.tuya.com/en/docs/developer/apply-cloud-api-key?id=Kff30z8sv62ah")!)
                Link("Открыть Tuya Developer", destination: URL(string: "https://platform.tuya.com/cloud/")!)
            }
        } footer: {
            Text("Для личного проекта Tuya. Проверьте условия и срок доступа облачных сервисов в консоли. Пароль Smart Life здесь не нужен.")
        }
    }

    private func input(_ title: String, value: Binding<String>, secure: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(verbatim: title).font(.subheadline)
                Spacer()
                if !value.wrappedValue.isEmpty {
                    Text("\(value.wrappedValue.count) симв.").font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack {
                if secure {
                    SecureField("Введите или вставьте", text: value)
                        .accessibilityLabel(Text(verbatim: title))
                } else {
                    TextField("Введите или вставьте", text: value)
                        .accessibilityLabel(Text(verbatim: title))
                }
                PasteButton(payloadType: String.self) { strings in
                    if let first = strings.first {
                        value.wrappedValue = first.trimmingCharacters(in: .whitespacesAndNewlines)
                        failure = nil
                    }
                }
                .labelStyle(.iconOnly)
                .accessibilityLabel(Text(verbatim: "Вставить \(title)"))
                .fixedSize()
            }
        }
    }

    @ViewBuilder private var fields: some View {
        Section {
            Picker("Центр данных", selection: $region) {
                ForEach(SmartLifeRegion.allCases, id: \.self) { Text(verbatim: $0.title).tag($0) }
            }
            Group {
                input("Client ID", value: $clientID)
                input("Client Secret", value: $secret, secure: true)
                input("UID аккаунта Smart Life", value: $uid)
            }
            .keyboardType(.asciiCapable).textInputAutocapitalization(.never).autocorrectionDisabled()
            .privacySensitive()
        } header: {
            Text("Доступ Tuya")
        } footer: {
            Text("Выберите тот же центр, в котором видны устройства в All Devices. Используйте кнопку копирования Client Secret. Кнопка вставки заменяет всё поле. Ключи сохраняются в связке ключей iPhone. Для круглосуточной записи показаний розеток и датчиков температуры и влажности приложение автоматически передаёт ключ проекта по HTTPS на сервер «Отопителя». Там он хранится в зашифрованном виде. Ключ может давать доступ к управлению устройствами.")
        }.disabled(store.importing)
        Section {
            if store.importing { ProgressView("Получаем список…") }
            else {
                Button(replacing ? "Заменить список" : "Импортировать устройства") {
                    let request = account
                    failure = nil
                    job = Task {
                        let error = await store.connect(request)
                        guard !Task.isCancelled else { return }
                        if let error { failure = error } else { dismiss() }
                    }
                }.disabled(clientID.isEmpty || secret.isEmpty || uid.isEmpty)
            }
        } footer: {
            if replacing { Text("При успешном импорте прежние карточки Smart Life на этом iPhone заменятся новыми.") }
        }
    }
}
