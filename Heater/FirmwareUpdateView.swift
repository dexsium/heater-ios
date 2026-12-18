import SwiftUI

struct FirmwareInfo: Decodable, Equatable {
    struct Release: Decodable, Equatable {
        let version: String
        let build: Int
        var label: String { "\(version) (сборка \(build))" }
    }

    let installed: Release?
    let latest: Release?
    let phase: String
    let reason: String?
    let canInstall: Bool
    let progress: Int

    var installing: Bool { phase == "sending" || phase == "rebooting" }
    var offer: Release? {
        guard canInstall, reason == nil, ["idle", "failed", "installed"].contains(phase),
              let installed, let latest, installed.build > 0, latest.build > installed.build else { return nil }
        return latest
    }
    var message: String {
        if phase == "sending" { return "Передача прошивки на пульт" }
        if phase == "rebooting" { return "Пульт перезапускается. Ждём подтверждения новой версии." }
        switch reason {
        case "offline": return "Пульт не в сети. Проверьте питание и подключение к Wi-Fi."
        case "usb": return "Для первого обновления нужна прошивка с поддержкой обновлений через интернет. Установите её по USB."
        case "unsafe": return "Для обновления дождитесь остановки отопителя, окончания продувки и свежего ответа от пульта."
        case "busy": return "Дождитесь завершения предыдущей команды или настройки."
        case "empty": return "На сервере пока нет опубликованной прошивки."
        case "current": return phase == "installed" ? "Обновление установлено" : "Установлена актуальная версия"
        default:
            if phase == "failed" { return "Установку не удалось подтвердить. Проверьте версию перед повторной попыткой." }
            return offer == nil ? "Проверьте состояние пульта." : "Доступно обновление"
        }
    }
}

struct FirmwareUpdateView: View {
    @Environment(\.scenePhase) private var scenePhase
    let demo: Bool
    let request: @MainActor (Int?) async throws -> FirmwareInfo
    @State private var info: FirmwareInfo?
    @State private var error: String?
    @State private var proposed: FirmwareInfo.Release?
    @State private var confirm = false
    @State private var working = false
    @State private var checkingAfterTimeout = false

    var body: some View {
        List {
            if demo { Text("ДЕМО · Обновление имитируется").foregroundStyle(.orange) }
            Section("Пульт ESP32") {
                LabeledContent("Установлено", value: info?.installed?.label ?? "Нет данных")
                LabeledContent("На сервере", value: info?.latest?.label ?? "Нет данных")
            }
            Section {
                if let error {
                    Text(error).foregroundStyle(.orange)
                } else if let info {
                    Text(info.message)
                    if info.phase == "sending" {
                        let percent = min(100, max(0, info.progress))
                        ProgressView(value: Double(percent), total: 100) {
                            Text("Передано \(percent) %")
                        }
                    } else if info.phase == "rebooting" {
                        ProgressView("Проверка подключения")
                    }
                }
                if working && info?.installing != true { ProgressView("Связываемся с сервером") }
                if info?.installing != true || error != nil {
                    Button("Проверить обновления") { Task { await fetch() } }.disabled(working)
                }
                if error == nil, let release = info?.offer {
                    Button("Установить обновление") {
                        proposed = release
                        confirm = true
                    }.disabled(working)
                }
            } footer: {
                Text("Не отключайте питание до завершения обновления. Пульт проверит подпись прошивки и перезапустится. Настройки Wi-Fi и привязка сохранятся.")
            }
        }
        .navigationTitle("Обновление прошивки")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Обновить пульт?", isPresented: $confirm, presenting: proposed) { release in
            Button("Установить") {
                guard release == info?.offer else { return }
                Task { await fetch(build: release.build) }
            }
            Button("Отмена", role: .cancel) {}
        } message: { release in
            Text("Версия \(release.label). Во время обновления управление отопителем будет недоступно.")
        }
        .refreshable { await fetch() }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            await fetch()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                if info?.installing == true || checkingAfterTimeout { await fetch() }
            }
        }
    }

    @MainActor private func fetch(build: Int? = nil) async {
        guard !working else { return }
        working = true
        defer { working = false }
        do {
            info = try await request(build)
            checkingAfterTimeout = false
            self.error = nil
        } catch is CancellationError {
            return
        } catch CloudClient.Failure.notFound {
            self.error = "Сервер не нашёл пульт или пока не поддерживает обновления."
        } catch let failure as URLError where failure.code == .userAuthenticationRequired {
            self.error = "Для обновления подключите пульт к удалённому управлению."
        } catch {
            if build != nil { checkingAfterTimeout = true }
            self.error = info?.installing == true || checkingAfterTimeout
                ? "Ждём ответ сервера. Повторно отправлять команду не нужно."
                : "Нет ответа от сервера. Проверьте интернет и повторите проверку."
        }
    }
}

struct DeviceFirmwareLink: View {
    @EnvironmentObject private var store: HeaterStore
    let deviceID: UUID
    var body: some View {
        NavigationLink {
            FirmwareUpdateView(demo: false) { build in
                guard let device = store.devices.first(where: { $0.id == deviceID }),
                      let (client, id) = try store.cloudClient(for: device) else {
                    throw URLError(.userAuthenticationRequired)
                }
                return try await client.firmware(deviceID: id, install: build)
            }
        } label: {
            Label("Обновление прошивки", systemImage: "arrow.down.circle")
        }
    }
}
