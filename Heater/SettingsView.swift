import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var store: HeaterStore
    @Environment(\.dismiss) var dismiss
    let deviceID: UUID
    @State private var confirmDelete = false
    @State private var confirmReboot = false
    var index: Int? { store.devices.firstIndex { $0.id == deviceID } }
    var body: some View {
        List {
            if let index {
                Section("Устройство") {
                    TextField("Название", text: $store.devices[index].name)
                    LabeledContent("Модуль", value: store.moduleOnline ? "В сети" : "Недоступен")
                    LabeledContent("Отопитель", value: store.status?.fresh == true ? "Есть ответ" : "Нет актуального ответа")
                }
                Section("Подключение") {
                    TextField("IP или имя .local", text: $store.devices[index].host).textInputAutocapitalization(.never)
                    Text("Для смены сети заново добавьте модуль. Радиопривязка на модуле при этом не удаляется.").font(.footnote).foregroundStyle(.secondary)
                }
                Section("Радиосвязь") {
                    LabeledContent("Протокол", value: store.status?.version ?? "Нет данных")
                    Text("Повторная привязка доступна при добавлении устройства.").font(.footnote).foregroundStyle(.secondary)
                }
                Section("Диагностика") {
                    LabeledContent("Теплообменник", value: store.status?.fresh == true ? store.status?.caseTemperature.map { "\(Int($0)) °C" } ?? "Нет данных" : "Нет данных")
                    LabeledContent("Вентилятор", value: "Нет данных")
                    LabeledContent("Ошибки", value: "Нет данных об ошибках")
                }
                Section("Уведомления") { Text("Фоновые уведомления не настроены. Проверяйте состояние в открытом приложении.").font(.footnote) }
                Section("Обслуживание") {
                    Button("Перезагрузить модуль") { confirmReboot = true }.disabled(store.status?.fresh != true || store.status?.state != "OFF")
                    Button("Удалить устройство", role: .destructive) { confirmDelete = true }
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
        await store.refresh(device)
        guard store.status?.fresh == true, store.status?.state == "OFF" else { store.message = "Перезагрузка доступна только при подтверждённом выключенном отопителе."; return }
        do { _ = try await store.api.request(host: device.host, path: "/api/reboot", query: [], timeout: 10) }
        catch { store.message = "Не удалось подтвердить перезагрузку модуля." }
    }
}
