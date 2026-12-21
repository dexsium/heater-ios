import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var store: HeaterStore
    @Environment(\.dismiss) var dismiss
    let deviceID: UUID
    @State private var confirmDelete = false
    @State private var confirmReboot = false
    var index: Int? { store.devices.firstIndex { $0.id == deviceID } }
    var body: some View {
        HeaterList {
            if let index {
                Section("Устройство") {
                    TextField("Название", text: $store.devices[index].name)
                    LabeledContent("Модуль", value: store.moduleOnline ? "В сети" : "Недоступен")
                    LabeledContent("Отопитель", value: store.status?.fresh == true ? "Есть ответ" : "Нет актуального ответа")
                }
                if !store.devices[index].isSecond {
                Section("Подключение") {
                    LabeledContent("Адрес", value: store.devices[index].host)
                    NavigationLink("Изменить адрес") { AddressChangeView(deviceID: deviceID) }
                    NavigationLink("Сменить сеть") { ReconfigureView(deviceID: deviceID) }
                    Text("Смена сети не удаляет радиопривязку.").font(.footnote).foregroundStyle(.secondary)
                }
                }
                Section("Радиосвязь") {
                    LabeledContent("Протокол", value: store.status?.version ?? "Нет данных")
                    Text("Повторная привязка доступна при добавлении устройства.").font(.footnote).foregroundStyle(.secondary)
                }
                Section("Диагностика") {
                    LabeledContent("Теплообменник", value: store.status?.caseTemperatureDiagnosticText ?? "Нет данных")
                    ComponentDiagnostics(status: store.moduleOnline ? store.status : nil)
                    LabeledContent("Ошибки", value: store.status?.russianError ?? "Нет данных об ошибках")
                }
                ControllerClimateDiagnostics(status: store.moduleOnline ? store.status : nil)
                Section("Уведомления") { Text("Фоновые уведомления не настроены. Проверяйте состояние в открытом приложении.").font(.footnote) }
                if !store.devices[index].isSecond && store.secondDevice(for: store.devices[index]) == nil {
                Section("Обслуживание") {
                    Button("Перезагрузить модуль") { confirmReboot = true }.disabled(store.status?.fresh != true || store.status?.state != "OFF")
                    Button("Удалить устройство", role: .destructive) { confirmDelete = true }
                }
                }
            }
        }.navigationTitle("Настройки")
        .confirmationDialog("Удалить устройство из приложения? Настройки ESP32 сохранятся.", isPresented: $confirmDelete) {
            Button("Удалить", role: .destructive) { store.devices.removeAll { $0.id == deviceID }; dismiss() }
        }
        .confirmationDialog("Перезагрузить модуль?", isPresented: $confirmReboot) {
            Button("Перезагрузить", role: .destructive) { Task { await reboot() } }
        }
    }
    func reboot() async {
        guard let index else { return }
        let device = store.devices[index]
        guard !device.isSecond, store.secondDevice(for: device) == nil else { return }
        do {
            let current = try await store.readStatus(host: device.host)
            guard current.fresh, current.state == "OFF" else { store.message = "Перезагрузка доступна только при подтверждённом выключенном отопителе."; return }
            _ = try await store.api.request(host: device.host, path: "/api/reboot", query: [], timeout: 10)
        }
        catch { store.message = "Не удалось подтвердить перезагрузку модуля." }
    }
}
