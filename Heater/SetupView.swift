import SwiftUI
import NetworkExtension

struct SetupView: View {
    @EnvironmentObject var store: HeaterStore
    @StateObject private var discovery = ModuleDiscovery()
    @Environment(\.dismiss) var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var step = 0
    @State private var host = "192.168.4.1"
    @State private var ssid = ""
    @State private var password = ""
    @State private var showPassword = false
    @State private var name = "Отопитель"
    @State private var protocolVersion = "AUTO"
    @State private var pairingProgress = ""
    @State private var moduleName = "DieselPilot"
    @State private var expectedModuleID: String?
    @State private var matchingModule = false
    @State private var confirmModule = false
    @State private var foundInHomeNetwork = false
    @State private var deliveryConfirmed = false
    @State private var error: String?
    @State private var working = false
    @State private var pairingTask: Task<Void, Never>?
    @State private var hotspotCheckTask: Task<Void, Never>?
    @State private var awaitingHotspot = false
    @State private var pairingModuleOnline = false
    @State private var submittedHost = ""
    @State private var cloudAddress = CloudDefaults.address
    @State private var cloudToken = ""
    @State private var cloudRegistration: CloudDeviceRegistration?
    @State private var cloudMayHaveConfigured = false
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    switch step {
                    case 0:
                        Text("Подключите модуль").font(.title.bold())
                        Text("Для нового модуля сначала подключитесь к его сети Diesel-Pilot. Поиск в домашней сети найдёт только уже подключённые модули.")
                        Button("Подключиться к Diesel-Pilot") { connectHotspot() }.buttonStyle(ActionStyle())
                        TextField("IP или имя .local", text: $host).textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder)
                        Button("Проверить модуль") { Task { await checkModule() } }.buttonStyle(ActionStyle())
                        Button(discovery.searching ? "Остановить поиск" : "Найти модули в сети") {
                            if discovery.searching { discovery.stop() } else { discovery.start() }
                        }
                        if let message = discovery.message { Text(message).font(.footnote).foregroundStyle(.secondary) }
                        ForEach(discovery.candidates) { candidate in
                            Button { host = candidate.host; discovery.stop(); Task { await checkModule() } } label: {
                                Label(candidate.name, systemImage: "wifi").frame(maxWidth: .infinity, alignment: .leading)
                            }.accessibilityHint("Проверить найденный модуль")
                        }
                        Text("Автопоиск доступен для модулей с поддержкой DieselPilot Bonjour. Для остальных укажите адрес вручную.").font(.footnote).foregroundStyle(.secondary)
                    case 1:
                        Text("Домашняя сеть").font(.title.bold())
                        Text("Выберите сеть 2,4 ГГц или введите имя скрытой сети. Настройку выполняйте в доверенной сети.")
                        WiFiNetworkPicker(host: host, expectedID: expectedModuleID, ssid: $ssid)
                        TextField("Имя сети Wi‑Fi", text: $ssid).textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder)
                        HStack {
                            Group {
                                if showPassword { TextField("Пароль", text: $password) }
                                else { SecureField("Пароль", text: $password) }
                            }.textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder)
                            Button { showPassword.toggle() } label: { Image(systemName: showPassword ? "eye.slash" : "eye") }
                                .accessibilityLabel(showPassword ? "Скрыть пароль" : "Показать пароль")
                        }
                        Button("Передать настройки") { Task { await sendWiFi() } }.buttonStyle(ActionStyle()).disabled(ssid.isEmpty)
                        if foundInHomeNetwork { Button("Оставить текущую сеть") { ssid = ""; password = ""; step = 3 } }
                    case 2:
                        Text("Подключение модуля").font(.title.bold())
                        Label(deliveryConfirmed ? "Настройки переданы" : "Передача настроек не подтверждена", systemImage: deliveryConfirmed ? "checkmark.circle" : "questionmark.circle")
                            .foregroundStyle(deliveryConfirmed ? Color.green : Color.secondary)
                        Label("Подключите iPhone к домашней сети", systemImage: "wifi")
                        Label(confirmModule ? "Модуль обнаружен" : "Ожидаем обнаружение модуля", systemImage: confirmModule ? "checkmark.circle" : "magnifyingglass")
                            .foregroundStyle(confirmModule ? Color.green : Color.secondary)
                        Text("Подключите iPhone к домашней сети. Приложение найдёт тот же модуль автоматически. Если поиск не сработает, укажите его адрес.")
                        TextField("Адрес модуля", text: $host).textInputAutocapitalization(.never).textFieldStyle(.roundedBorder)
                        Button("Проверить подключение") { Task { await checkAfterWiFi() } }.buttonStyle(ActionStyle())
                        Button(discovery.searching ? "Остановить поиск" : "Найти модули в сети") {
                            if discovery.searching { discovery.stop() } else { discovery.start() }
                        }
                        if let message = discovery.message { Text(message).font(.footnote).foregroundStyle(.secondary) }
                        ForEach(discovery.candidates) { candidate in
                            Button { host = candidate.host; discovery.stop(); Task { await checkAfterWiFi() } } label: {
                                Label(candidate.name, systemImage: "wifi").frame(maxWidth: .infinity, alignment: .leading)
                            }.accessibilityHint("Проверить найденный модуль")
                        }
                        Button("Изменить параметры сети") { previousStep() }
                        if error != nil { Button("Не удалось подключиться к Wi‑Fi") { step = 7; error = nil } }
                    case 3:
                        Text("Привязка отопителя").font(.title.bold())
                        Text("Убедитесь, что отопитель остановлен. Переведите его панель в режим привязки, затем начните поиск. Этот шаг можно отложить.")
                        RadioProtocolPicker(version: $protocolVersion)
                        Button("Начать привязку") { error = nil; pairingProgress = "Проверяем подключение"; pairingModuleOnline = false; step = 8; pairingTask = Task { await pair() } }.buttonStyle(ActionStyle())
                        Button("Проверить существующую привязку") { Task { await verifyRadio() } }
                        Button("Привязать отопитель позже") { step = 4; error = nil }
                    case 4:
                        Text("Устройство добавлено").font(.title.bold())
                        TextField("Название", text: $name).textFieldStyle(.roundedBorder)
                        Text("Настройте доступ через интернет, чтобы управлять отопителем вне домашней сети.").foregroundStyle(.secondary)
                        Button("Добавить устройство") { Task { await finishCloudPairing() } }.buttonStyle(ActionStyle())
                        if cloudMayHaveConfigured && cloudRegistration != nil {
                            Button("Сохранить и проверить подключение позже") { saveCloudDevice() }
                        }
                        Button("Сохранить только для домашней сети") {
                            if let module = expectedModuleID, store.devices.contains(where: { $0.moduleID == module }) {
                                error = "Модуль уже добавлен. Для нового отопителя выберите «Добавить устройство» → «Добавить отопитель»."
                                return
                            }
                            store.devices.append(SavedDevice(name: name, host: host, moduleID: expectedModuleID,
                                moduleName: moduleName, enteredSSID: ssid.isEmpty ? nil : ssid))
                            dismiss()
                        }
                    case 5:
                        Image(systemName: "cpu").font(.system(size: 48)).foregroundStyle(.orange)
                        Text("Модуль найден").font(.title.bold())
                        Text(moduleName).font(.headline)
                        Text(foundInHomeNetwork ? "ESP32 уже подключена к сети." : "ESP32 обнаружена. Продолжите настройку домашней сети.").foregroundStyle(.secondary)
                        Button("Подключиться") { step = foundInHomeNetwork ? 3 : 1 }.buttonStyle(ActionStyle())
                        if foundInHomeNetwork { Button("Настроить другую сеть") { step = 1 } }
                    case 6:
                        Image(systemName: "cpu").font(.system(size: 48)).foregroundStyle(.secondary)
                        Text("Модуль не найден").font(.title.bold())
                        Text("Проверьте питание ESP32, доступ к локальной сети и указанный адрес.").foregroundStyle(.secondary)
                        Button("Повторить поиск") { Task { await checkModule() } }.buttonStyle(ActionStyle())
                        Button("Изменить адрес или подключение") { step = 0; error = nil }
                    case 8:
                        Text("Ожидание ответа отопителя").font(.title.bold())
                        Label(pairingModuleOnline ? "Модуль доступен" : "Проверяем модуль", systemImage: pairingModuleOnline ? "checkmark.circle" : "wifi")
                            .foregroundStyle(pairingModuleOnline ? Color.green : Color.secondary)
                        Label(pairingProgress, systemImage: "antenna.radiowaves.left.and.right")
                        Text("Проверка занимает до 80 секунд. Команда запуска не отправляется. Если связь прервалась, проверьте результат перед новой попыткой.").foregroundStyle(.secondary)
                        Button("Отменить привязку") { pairingTask?.cancel(); pairingTask = nil; step = 3; error = nil }.buttonStyle(ActionStyle())
                    default:
                        Text("Не удалось подключиться к Wi‑Fi").font(.title.bold())
                        Text("Проверьте имя сети и пароль. Выберите сеть 2,4 ГГц и повторите настройку.").foregroundStyle(.secondary)
                        Button("Изменить параметры сети") { previousStep() }.buttonStyle(ActionStyle())
                    }
                    if working { ProgressView("Ожидание ответа…") }
                    if let error { Text(error).foregroundStyle(.orange) }
                }.frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .background { HeaterCardSurface() }
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .disabled(working && step != 8)
            }.heaterPageBackground().navigationTitle("Добавить устройство").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Отмена") { pairingTask?.cancel(); dismiss() } }
                    if step != 0 && !working {
                        ToolbarItem(placement: .topBarTrailing) { Button("Назад") { previousStep() } }
                    }
                }
                .onChange(of: ssid) { _, _ in password = "" }
                .onChange(of: host) { _, _ in confirmModule = false }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active && awaitingHotspot && step == 0 { startHotspotCheck() }
                }
                .onChange(of: discovery.candidates.map(\.host)) { _, _ in
                    if step == 2 { Task { await matchDiscoveredModule() } }
                }
                .task(id: step) {
                    while step == 2 && !Task.isCancelled {
                        if !discovery.searching { discovery.start() }
                        try? await Task.sleep(nanoseconds: 2_000_000_000)
                        guard !Task.isCancelled, step == 2, !working, !matchingModule, let expectedModuleID else { continue }
                        if let info = try? await store.api.probe(host: submittedHost), info.moduleID == expectedModuleID,
                           !Task.isCancelled, step == 2, !working {
                            if info.wifiError != nil { error = info.wifiProblem; discovery.stop(); return }
                            if let ip = info.homeIP, DieselPilotAPI.allowedHost(ip) { host = ip }
                            if info.wifiState == "connecting" || info.wifiState == "joined" {
                                error = info.connectionProblem(expectedID: expectedModuleID, ssid: ssid)
                            }
                        }
                        await matchDiscoveredModule()
                    }
                }
                .onDisappear { discovery.stop(); pairingTask?.cancel(); hotspotCheckTask?.cancel() }
        }
    }
    func connectHotspot() {
        awaitingHotspot = true
        error = nil
        if ProcessInfo.processInfo.arguments.contains("-ui-mock-hotspot") {
            startHotspotCheck()
            return
        }
        let configuration = NEHotspotConfiguration(ssid: "Diesel-Pilot", passphrase: "12345678", isWEP: false)
        configuration.joinOnce = true
        NEHotspotConfigurationManager.shared.apply(configuration) { result in
            Task { @MainActor in
                if let result = result as NSError?, !(result.domain == NEHotspotConfigurationErrorDomain && result.code == NEHotspotConfigurationError.alreadyAssociated.rawValue) {
                    error = "Не удалось подключиться автоматически. Откройте «Настройки → Wi‑Fi», выберите Diesel-Pilot и вернитесь в приложение."
                } else {
                    startHotspotCheck()
                }
            }
        }
    }
    func startHotspotCheck() {
        hotspotCheckTask?.cancel()
        hotspotCheckTask = Task { @MainActor in
            working = true
            defer { if !Task.isCancelled { working = false } }
            host = "192.168.4.1"
            for attempt in 0..<10 {
                guard !Task.isCancelled, step == 0 else { return }
                if let info = try? await store.api.info(host: host) {
                    guard !Task.isCancelled, step == 0 else { return }
                    moduleName = info.hostname ?? "DieselPilot"
                    expectedModuleID = info.moduleID
                    foundInHomeNetwork = info.wifiMode == "STA"
                    awaitingHotspot = false
                    error = nil
                    step = 5
                    return
                }
                if attempt < 9 { try? await Task.sleep(nanoseconds: 2_000_000_000) }
            }
            guard !Task.isCancelled, step == 0 else { return }
            error = "Не удалось связаться с модулем. Убедитесь, что iPhone подключён к Diesel-Pilot, разрешите доступ к локальной сети и нажмите «Проверить модуль»."
        }
    }
    func checkModule() async {
        working = true; defer { working = false }
        do {
            let info = try await store.api.info(host: host)
            moduleName = info.hostname ?? "DieselPilot"
            expectedModuleID = info.moduleID
            foundInHomeNetwork = info.wifiMode == "STA"
            error = nil; step = 5
        } catch { self.error = nil; step = 6 }
    }
    func sendWiFi() async {
        guard !working else { return }
        working = true; defer { working = false; password = "" }
        submittedHost = host
        deliveryConfirmed = false
        error = nil
        do {
            let target = try await ModuleWiFi.send(api: store.api, host: host, expectedID: expectedModuleID,
                                                  ssid: ssid, password: password)
            submittedHost = target.host
            expectedModuleID = target.info.moduleID ?? expectedModuleID
            deliveryConfirmed = true
        } catch CloudProvisioner.Failure.wifiDeliveryUnknown {
            self.error = ModuleWiFi.message(CloudProvisioner.Failure.wifiDeliveryUnknown)
        } catch {
            self.error = ModuleWiFi.message(error)
            return
        }
        step = 2
    }
    func checkAfterWiFi() async {
        working = true; defer { working = false }
        let candidate = host
        do {
            let info = try await store.api.info(host: candidate)
            guard candidate == host else { return }
            if let problem = info.connectionProblem(expectedID: expectedModuleID, ssid: ssid) {
                error = problem; return
            }
            discovery.stop()
            error = nil; confirmModule = true; step = 3
        }
        catch { self.error = "Модуль не найден. Проверьте сеть и адрес. При неверном пароле вернитесь к настройке Wi‑Fi." }
    }
    func matchDiscoveredModule() async {
        guard step == 2, !Task.isCancelled, !working, !matchingModule, let expectedModuleID else { return }
        matchingModule = true
        defer { matchingModule = false }
        for candidate in discovery.candidates {
            guard step == 2, !Task.isCancelled else { return }
            if let info = try? await store.api.info(host: candidate.host),
               !Task.isCancelled, step == 2, !working, info.connectionProblem(expectedID: expectedModuleID, ssid: ssid) == nil {
                host = candidate.host
                discovery.stop()
                confirmModule = true
                error = nil
                step = 3
                return
            }
        }
    }
    func pair() async {
        guard !Task.isCancelled, step == 8 else { return }
        working = true
        defer { working = false }
        do {
            let confirmed = try await RadioPairing.run(api: store.api, host: host, expectedID: expectedModuleID, version: protocolVersion) {
                pairingModuleOnline = true
                pairingProgress = $0
            }
            try Task.checkCancellation()
            host = confirmed.host
            error = nil
            step = 4
        } catch {
            guard !Task.isCancelled else { return }
            step = 3
            self.error = RadioPairing.message(error)
        }
    }
    func verifyRadio() async {
        working = true; defer { working = false }
        do {
            let target = try await ModuleWiFi.resolve(api: store.api, host: host, expectedID: expectedModuleID)
            let sample = try await store.readStatus(host: target.host)
            try Task.checkCancellation()
            host = target.host
            if sample.fresh { error = nil; step = 4 }
            else if let chip = sample.radio?.chip, ["timeout", "identity", "config"].contains(chip) {
                error = RadioExchange.explain(chip)
            } else { error = "Нет актуального ответа отопителя." }
        } catch { if !Task.isCancelled { self.error = RadioPairing.message(error) } }
    }
    func finishCloudPairing() async {
        working = true; defer { working = false }
        var stage = "подготовка подключения"
        do {
            guard let url = URL(string: cloudAddress) else { throw CloudClient.Failure.invalidURL }
            if cloudToken.isEmpty {
                stage = "чтение ключа владельца"
                if let saved = try CloudTokenStore.load(account: cloudAddress) { cloudToken = saved }
                else {
                    stage = "связь с сервером"
                    cloudToken = try await CloudClient.createAccount(baseURL: url)
                    stage = "сохранение ключа владельца"
                    try CloudTokenStore.save(cloudToken, account: cloudAddress)
                }
            }
            let client = try CloudClient(baseURL: url, ownerToken: cloudToken)
            stage = "проверка идентификатора модуля"
            guard let moduleID = expectedModuleID else { throw CloudClient.Failure.invalidDevice }
            if cloudRegistration == nil {
                stage = "восстановление регистрации"
                cloudRegistration = try PendingCloudRegistrationStore.load(address: cloudAddress, moduleID: moduleID)
            }
            stage = "поиск модуля на сервере"
            if let existing = try await client.existingDeviceID(moduleID: moduleID) {
                stage = "проверка настроек модуля"
                if try await CloudProvisioner.configuredDeviceID(moduleHost: host) == existing {
                    saveCloudDevice(id: existing)
                    return
                }
                guard cloudRegistration?.deviceID == existing else { throw CloudProvisioner.Failure.response }
            }
            stage = "связь с модулем"
            let pairSession = try await CloudProvisioner.start(moduleHost: host)
            let registration: CloudDeviceRegistration
            if let existing = cloudRegistration { registration = existing }
            else {
                registration = try CloudDeviceRegistration.generate()
                cloudRegistration = registration
            }
            stage = "сохранение ключа устройства"
            try PendingCloudRegistrationStore.save(registration, address: cloudAddress, moduleID: moduleID)
            stage = "регистрация модуля на сервере"
            let registered = try await client.registerDevice(moduleID: moduleID, registration: registration)
            guard registered.deviceID == registration.deviceID, registered.deviceKey == registration.deviceKey else {
                throw CloudClient.Failure.response
            }
            stage = "сохранение ключа владельца"
            try CloudTokenStore.save(cloudToken, account: cloudAddress)
            do {
                stage = "передача настроек модулю"
                try await CloudProvisioner.configure(moduleHost: host, serverURL: url,
                                                     registration: registration, pairSession: pairSession)
            } catch let failure as CloudProvisioner.Failure {
                cloudMayHaveConfigured = false
                throw failure
            } catch {
                cloudMayHaveConfigured = true
                throw error
            }
            saveCloudDevice()
        } catch {
            let failure = error as NSError
            if failure.domain == NSOSStatusErrorDomain {
                self.error = "Не удалось сохранить защищённый ключ (ошибка \(failure.code)). Этап: \(stage). Проверьте подпись приложения и попробуйте снова."
            } else if failure.domain == NSURLErrorDomain {
                self.error = "Нет связи или ответ не получен (ошибка \(failure.code)). Этап: \(stage). Проверьте интернет и подключение к домашней сети."
            } else {
                self.error = "Не удалось завершить подключение. Этап: \(stage). Проверьте интернет и связь с модулем. Можно сохранить устройство для домашней сети."
            }
        }
    }
    func saveCloudDevice() {
        guard let registration = cloudRegistration else { return }
        saveCloudDevice(id: registration.deviceID)
    }
    func saveCloudDevice(id: String) {
        let card = SavedDevice(name: name, host: host, cloudDeviceID: id, cloudBaseURL: cloudAddress,
                               moduleID: expectedModuleID, moduleName: moduleName, enteredSSID: ssid.isEmpty ? nil : ssid)
        guard store.saveConnectedModule(card) else {
            error = "Проверьте привязку модуля в разделе «Мои устройства». Существующая карточка сохранена."
            return
        }
        if let moduleID = expectedModuleID {
            try? PendingCloudRegistrationStore.remove(address: cloudAddress, moduleID: moduleID)
        }
        cloudToken = ""; cloudRegistration = nil
        dismiss()
    }
    private func previousStep() {
        error = nil
        switch step {
        case 5, 6: step = 0
        case 1: step = 5
        case 2, 7: discovery.stop(); host = submittedHost; step = 1
        case 3: step = foundInHomeNetwork ? 5 : 2
        case 4: step = 3
        default: step = 0
        }
    }
}
