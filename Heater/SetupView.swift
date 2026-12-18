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
    @State private var protocolVersion = "V2"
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
    @State private var availableNetworks: [String] = []
    @State private var scanningNetworks = false
    @State private var networkScanMessage: String?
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
                        Text("Введите имя сети 2,4 ГГц. Настройку выполняйте в доверенной сети.")
                        if scanningNetworks { ProgressView("Поиск сетей Wi‑Fi…") }
                        ForEach(availableNetworks, id: \.self) { network in
                            Button { ssid = network } label: {
                                Label(network, systemImage: ssid == network ? "checkmark.circle.fill" : "wifi")
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        if let networkScanMessage { Text(networkScanMessage).font(.footnote).foregroundStyle(.secondary) }
                        Button("Обновить список сетей") { Task { await scanNetworks() } }.disabled(scanningNetworks)
                        TextField("Имя сети Wi‑Fi", text: $ssid).textInputAutocapitalization(.never).textFieldStyle(.roundedBorder)
                        HStack {
                            Group {
                                if showPassword { TextField("Пароль", text: $password) }
                                else { SecureField("Пароль", text: $password) }
                            }.textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder)
                            Button { showPassword.toggle() } label: { Image(systemName: showPassword ? "eye.slash" : "eye") }
                                .accessibilityLabel(showPassword ? "Скрыть пароль" : "Показать пароль")
                        }
                        Button("Передать настройки") { Task { await sendWiFi() } }.buttonStyle(ActionStyle()).disabled(ssid.isEmpty)
                        Button("Модуль уже в домашней сети") { step = 3 }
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
                        Button("Изменить параметры сети") { step = 1; error = nil }
                        if error != nil { Button("Не удалось подключиться к Wi‑Fi") { step = 7; error = nil } }
                    case 3:
                        Text("Привязка отопителя").font(.title.bold())
                        Text("Подключение к домашней сети подтверждено. Привяжите отопитель, когда он будет включён и готов к настройке, или отложите этот шаг.")
                        Picker("Протокол", selection: $protocolVersion) { Text("V1").tag("V1"); Text("V2").tag("V2") }.pickerStyle(.segmented)
                        Button("Начать привязку") { step = 8; pairingTask = Task { await pair() } }.buttonStyle(ActionStyle())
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
                        Button("Сохранить только для домашней сети") { store.devices.append(SavedDevice(name: name, host: host, moduleID: expectedModuleID, moduleName: moduleName, enteredSSID: ssid.isEmpty ? nil : ssid)); dismiss() }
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
                        Label("Ожидаем ответ отопителя", systemImage: "antenna.radiowaves.left.and.right")
                        Text("Привязка может занять больше минуты. Отмена прерывает ожидание в приложении, но модуль может завершить начатую привязку. Команда запуска не отправляется.").foregroundStyle(.secondary)
                        Button("Отменить привязку") { pairingTask?.cancel(); pairingTask = nil; step = 3; error = nil }.buttonStyle(ActionStyle())
                    default:
                        Text("Не удалось подключиться к Wi‑Fi").font(.title.bold())
                        Text("Проверьте имя сети и пароль. Выберите сеть 2,4 ГГц и повторите настройку.").foregroundStyle(.secondary)
                        Button("Изменить параметры сети") { step = 1; error = nil }.buttonStyle(ActionStyle())
                    }
                    if working { ProgressView("Ожидание ответа…") }
                    if let error { Text(error).foregroundStyle(.orange) }
                }.padding().disabled(working && step != 8)
            }.background(Color.black).navigationTitle("Добавить устройство").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Отмена") { pairingTask?.cancel(); dismiss() } }
                    if step != 0 && !working {
                        ToolbarItem(placement: .topBarTrailing) { Button("Назад") { previousStep() } }
                    }
                }
                .onChange(of: host) { _, _ in confirmModule = false }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active && awaitingHotspot && step == 0 { startHotspotCheck() }
                }
                .onChange(of: discovery.candidates.map(\.host)) { _, _ in
                    if step == 2 { Task { await matchDiscoveredModule() } }
                }
                .task(id: step) {
                    if step == 1 { await scanNetworks(); return }
                    while step == 2 && !Task.isCancelled {
                        if !discovery.searching { discovery.start() }
                        try? await Task.sleep(nanoseconds: 12_000_000_000)
                    }
                }
                .onDisappear { discovery.stop(); pairingTask?.cancel(); hotspotCheckTask?.cancel() }
        }
    }
    func scanNetworks() async {
        guard !scanningNetworks else { return }
        scanningNetworks = true
        defer { scanningNetworks = false }
        do {
            let data = try await store.api.request(host: host, path: "/api/wifi/networks", query: [], timeout: 20)
            let response = try JSONDecoder().decode(WiFiScanResponse.self, from: data)
            var seen = Set<String>()
            availableNetworks = response.networks.filter { !$0.isEmpty && $0 != "Diesel-Pilot" && seen.insert($0).inserted }
            networkScanMessage = availableNetworks.isEmpty ? "Сети не найдены. Можно ввести название вручную." : "Выберите домашнюю сеть 2,4 ГГц или введите название вручную."
        } catch {
            availableNetworks = []
            networkScanMessage = "Список сетей недоступен. Введите название вручную."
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
        working = true; defer { working = false; password = "" }
        do {
            try await store.api.configureWiFi(host: host, ssid: ssid, password: password, deviceName: moduleName)
            deliveryConfirmed = true; error = nil; step = 2
        } catch CloudProvisioner.Failure.secureWiFiUnavailable {
            deliveryConfirmed = false
            self.error = "Защищённая настройка недоступна. Проверьте связь с модулем и обновите его прошивку."
        } catch CloudProvisioner.Failure.invalidWiFi {
            deliveryConfirmed = false
            self.error = "Проверьте длину имени сети и пароля Wi‑Fi."
        } catch { deliveryConfirmed = false; self.error = "Не удалось подтвердить отправку. Модуль мог перезагрузиться; проверьте его в домашней сети."; step = 2 }
    }
    func checkAfterWiFi() async {
        working = true; defer { working = false }
        let candidate = host
        do {
            let info = try await store.api.info(host: candidate)
            guard candidate == host else { return }
            guard info.wifiMode == "STA" else { error = "Модуль пока не подключён к домашней сети."; return }
            if let expectedModuleID, info.moduleID != expectedModuleID {
                error = "Найден другой модуль. Продолжаем поиск."; return
            }
            error = nil; confirmModule = true; step = 3
        }
        catch { self.error = "Модуль не найден. Проверьте сеть и адрес. При неверном пароле вернитесь к настройке Wi‑Fi." }
    }
    func matchDiscoveredModule() async {
        guard step == 2, !matchingModule, let expectedModuleID else { return }
        matchingModule = true
        defer { matchingModule = false }
        for candidate in discovery.candidates {
            guard step == 2, !Task.isCancelled else { return }
            if let info = try? await store.api.info(host: candidate.host),
               info.wifiMode == "STA", info.moduleID == expectedModuleID {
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
        working = true; pairingModuleOnline = false
        defer { working = false }
        do {
            _ = try await store.api.info(host: host)
            try Task.checkCancellation()
            pairingModuleOnline = true
            let data = try await store.api.request(host: host, path: "/api/pair/auto", query: [URLQueryItem(name: "version", value: protocolVersion)], timeout: 75)
            guard !(String(data: data, encoding: .utf8) ?? "").lowercased().contains("failed") else { step = 3; error = "Привязка не выполнена. Повторите попытку."; return }
            // A successful HTTP pairing response only acknowledges the module.
            // The patched firmware clears radioValid when a new pairing starts.
            for _ in 0..<7 {
                try Task.checkCancellation()
                if let status = try? await store.readStatus(host: host), status.fresh { error = nil; step = 4; return }
                try await Task.sleep(nanoseconds: 3_000_000_000)
            }
            step = 3
            error = "Нет актуального ответа отопителя. Проверьте радиосвязь и расширение прошивки."
        } catch is CancellationError { return }
        catch {
            guard !Task.isCancelled else { return }
            step = 3
            self.error = "Не удалось завершить привязку. Проверьте модуль и повторите попытку."
        }
    }
    func verifyRadio() async {
        working = true; defer { working = false }
        do { let status = try await store.readStatus(host: host); if status.fresh { error = nil; step = 4 } else { error = "Нет актуального ответа отопителя." } }
        catch { self.error = "Модуль недоступен." }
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
        store.devices.append(SavedDevice(name: name, host: host, cloudDeviceID: id, cloudBaseURL: cloudAddress, moduleID: expectedModuleID, moduleName: moduleName, enteredSSID: ssid.isEmpty ? nil : ssid))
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
        case 2, 7: step = 1
        case 3: step = foundInHomeNetwork ? 5 : 2
        case 4: step = 3
        default: step = 0
        }
    }
}

private struct WiFiScanResponse: Decodable {
    let networks: [String]
}
