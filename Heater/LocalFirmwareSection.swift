import SwiftUI
import UniformTypeIdentifiers

struct LocalFirmwareSection: View {
    @EnvironmentObject private var store: HeaterStore
    let device: SavedDevice
    let installedBuild: Int?
    @State private var cached: LocalFirmwarePackage?
    @State private var busy = false
    @State private var confirm = false
    @State private var progress = 0.0
    @State private var message: String?
    @State private var localAddress = ""
    @State private var importing = false

    var body: some View {
        Section {
            if let cached {
                LabeledContent("На телефоне", value: "\(cached.manifest.version) (\(cached.manifest.build))")
            } else {
                Text("Сохраните файл заранее, пока доступен сервер.").foregroundStyle(.secondary)
            }
            if let installedBuild, installedBuild < 59 {
                Text("По последним данным сервера установлена версия до 59. Для обновления по Wi‑Fi на пульте нужна версия 59 или новее.")
                    .font(.footnote).foregroundStyle(.secondary)
            } else if let installedBuild, let cached, cached.manifest.build <= installedBuild {
                Text("По последним данным сервера файл не новее установленной версии.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if busy { ProgressView(value: progress) }
            TextField("Локальный адрес пульта", text: $localAddress)
                .textInputAutocapitalization(.never).autocorrectionDisabled().disabled(busy)
            if let message { Text(message).font(.footnote) }
            Button("Скачать прошивку на телефон") { Task { await download() } }.disabled(busy)
            Button("Выбрать файл прошивки") { importing = true }.disabled(busy)
            Button("Установить через Wi‑Fi") { confirm = true }
                .disabled(busy || cached == nil)
        } header: {
            Text("Резервное обновление по Wi‑Fi")
        } footer: {
            Text("Телефон и пульт должны быть в одной сети Wi‑Fi. Не закрывайте приложение и не отключайте питание до подтверждения установки.")
        }
        .task { localAddress = device.host; load() }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                let accessing = url.startAccessingSecurityScopedResource()
                defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                let values = try url.resourceValues(forKeys: [.fileSizeKey])
                guard let count = values.fileSize, count > 0, count <= 2_000_000,
                      let id = device.cloudDeviceID else { throw CloudClient.Failure.response }
                let data = try Data(contentsOf: url)
                guard data.count <= 2_000_000 else { throw CloudClient.Failure.response }
                let package = try JSONDecoder().decode(LocalFirmwarePackage.self, from: data).validated()
                try FirmwarePackageStore().save(package, for: id)
                cached = package
                message = "Файл сохранён на телефоне. Подпись проверит пульт перед записью."
            } catch {
                message = "Не удалось прочитать файл прошивки. Проверьте формат и повторите."
            }
        }
        .alert("Установить прошивку через Wi‑Fi?", isPresented: $confirm) {
            Button("Установить") { Task { await install() } }
            Button("Отмена", role: .cancel) { }
        } message: {
            Text("Пульт проверит подпись и перезапустится. Во время перезапуска используйте штатный пульт отопителя.")
        }
    }

    private func load() {
        guard let id = device.cloudDeviceID else { return }
        cached = try? FirmwarePackageStore().load(for: id)
    }

    @MainActor private func download() async {
        guard !busy else { return }
        busy = true; defer { busy = false }
        message = nil; progress = 0
        do {
            guard let (client, id) = try store.cloudClient(for: device) else { throw URLError(.userAuthenticationRequired) }
            let localKey = try await client.localAccess(deviceID: id)
            guard LANSession.bytes(localKey) != nil else { throw URLError(.cannotParseResponse) }
            try CloudTokenStore.save(localKey, account: LANSession.account(id))
            let package = try await client.localFirmwarePackage(deviceID: id)
            try FirmwarePackageStore().save(package, for: id)
            cached = package; progress = 1
            message = "Файл сохранён на телефоне."
        } catch { message = "Не удалось сохранить файл. Проверьте доступ к серверу и повторите." }
    }

    @MainActor private func install() async {
        guard !busy, let cached else { return }
        busy = true; defer { busy = false }
        message = "Передаём прошивку на пульт…"; progress = 0
        do {
            let local = try LocalFirmwareLAN(device: device, host: localAddress)
            try await local.upload(cached) { progress = $0 }
            message = "Пульт перезапускается. Подтверждаем новую версию…"
            try await local.activateAndConfirm(build: cached.manifest.build)
            message = "Обновление подтверждено пультом."
        } catch let error as URLError where error.code == .userAuthenticationRequired {
            message = "Не удалось подтвердить доступ к пульту. Проверьте адрес; когда сервер доступен, нажмите «Скачать прошивку на телефон»."
        } catch {
            message = "Не удалось подтвердить обновление. Проверьте сеть и версию пульта; при повторе передача продолжится с сохранённого места."
        }
    }
}
