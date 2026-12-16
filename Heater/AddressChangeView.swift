import SwiftUI

struct AddressChangeView: View {
    @EnvironmentObject private var store: HeaterStore
    @Environment(\.dismiss) private var dismiss
    let deviceID: UUID
    @State private var address = ""
    @State private var checked = false
    @State private var checking = false
    @State private var message: String?
    var body: some View {
        Form {
            Section("Новый адрес") {
                TextField("IP или имя .local", text: $address).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Проверить модуль") { Task { await check() } }.disabled(checking || address.isEmpty)
                if checking { ProgressView() }
                if let message { Text(message).foregroundStyle(.orange) }
            }
            if checked {
                Section {
                    Text("Модуль ответил. Убедитесь, что это ваша плата: прошивка не предоставляет надёжный идентификатор.")
                    Button("Это мой модуль — сохранить адрес") {
                        guard let index = store.devices.firstIndex(where: { $0.id == deviceID }) else { return }
                        store.devices[index].host = address.trimmingCharacters(in: .whitespacesAndNewlines)
                        store.status = nil; store.moduleOnline = false
                        dismiss()
                    }
                }
            }
        }.navigationTitle("Адрес модуля").onChange(of: address) { _, _ in checked = false }
    }
    private func check() async {
        checking = true; defer { checking = false }
        let candidate = address
        do { _ = try await store.api.info(host: candidate); guard candidate == address else { return }; checked = true; message = nil }
        catch { checked = false; message = "Модуль не найден. Проверьте адрес и доступ к сети." }
    }
}
