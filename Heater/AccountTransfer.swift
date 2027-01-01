import Foundation
import Security

struct AccountTransferCode {
    private let code: String

    init?(_ payload: String) {
        let prefix = "HeaterTransfer1."
        guard payload.utf8.count == prefix.utf8.count + 43, payload.hasPrefix(prefix) else { return nil }
        let raw = String(payload.dropFirst(prefix.count))
        guard Self.canonical(raw) else { return nil }
        code = raw
    }

    private static func canonical(_ value: String) -> Bool {
        guard value.utf8.count == 43, !value.contains("+"), !value.contains("/") else { return false }
        let padded = value.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/") + "="
        guard let bytes = Data(base64Encoded: padded), bytes.count == 32 else { return false }
        return bytes.base64EncodedString() == padded
    }

    private static var endpoint: URL? {
        guard let base = URL(string: CloudDefaults.address), base.scheme == "https" else { return nil }
        return base.appendingPathComponent("v1/accounts/transfer")
    }

    func request() throws -> URLRequest {
        guard let url = Self.endpoint else { throw RestoreFailure.exchange }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 12)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        request.httpBody = try JSONEncoder().encode(["code": code])
        return request
    }

    func ownerToken(data: Data, response: URLResponse) throws -> String {
        guard let http = response as? HTTPURLResponse, http.url == Self.endpoint else { throw RestoreFailure.exchange }
        if http.statusCode == 429 { throw RestoreFailure.rateLimited }
        if (400..<500).contains(http.statusCode) { throw RestoreFailure.rejected }
        guard (200..<300).contains(http.statusCode), data.count <= 4096,
              let fields = try? JSONDecoder().decode([String: String].self, from: data),
              let token = fields["owner_token"], Self.canonical(token), token != code else {
            throw RestoreFailure.exchange
        }
        return token
    }

    func exchange() async throws -> String {
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        let session = URLSession(configuration: config, delegate: CloudNoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request())
        return try ownerToken(data: data, response: response)
    }
}

enum RestoreFailure: Error, Equatable {
    case existingOwner, existingDevices, noOwner, readKey, saveKey, rejected, rateLimited, exchange, devices, differentDevices

    var message: String {
        switch self {
        case .existingOwner: return "На iPhone уже есть ключ владельца. Нажмите «Восстановить устройства»."
        case .existingDevices: return "Список устройств изменился. Проверьте раздел «Мои устройства»."
        case .noOwner: return "Ключ не найден. Проверьте связку ключей iCloud или выберите «Войти по QR-коду»."
        case .readKey: return "Не удалось прочитать связку ключей. Разблокируйте iPhone и повторите."
        case .saveKey: return "Не удалось сохранить ключ. Запросите у администратора новый QR-код и повторите вход."
        case .rejected: return "QR-код недействителен, уже использован или истёк. Запросите новый код у администратора."
        case .rateLimited: return "Слишком много попыток входа. Попробуйте позже."
        case .exchange: return "Не удалось подтвердить вход. Проверьте интернет и повторите. Если код уже использован, запросите новый."
        case .devices: return "Ключ сохранён. Проверьте интернет и нажмите «Восстановить устройства» ещё раз."
        case .differentDevices: return "В этой учётной записи нет сохранённого отопителя. Проверьте QR-код; прежние настройки сохранены."
        }
    }
}

// Used only after explicit user confirmation. Existing cards and the old server
// key remain intact; a QR for a different heater must never replace access.
@MainActor struct ServerRelink {
    let deviceIDs: () -> Set<String>
    var load: () throws -> String? = { try CloudTokenStore.load(account: CloudDefaults.address) }
    var save: (String) throws -> Void = { try CloudTokenStore.save($0, account: CloudDefaults.address) }
    var exchange: (AccountTransferCode) async throws -> String = { try await $0.exchange() }
    var fetch: (String) async throws -> [CloudDeviceSummary] = { token in
        guard let url = URL(string: CloudDefaults.address) else { throw RestoreFailure.devices }
        return try await CloudClient(baseURL: url, ownerToken: token).devices()
    }

    func run(using code: AccountTransferCode) async throws {
        let expected = deviceIDs()
        guard !expected.isEmpty else { throw RestoreFailure.existingDevices }
        let previous: String?
        do { previous = try load() } catch { throw RestoreFailure.readKey }
        let token: String
        do { token = try await exchange(code) }
        catch let failure as RestoreFailure { throw failure }
        catch { throw RestoreFailure.exchange }
        let devices: [CloudDeviceSummary]
        do { devices = try await fetch(token) } catch { throw RestoreFailure.exchange }
        guard !expected.isDisjoint(with: Set(devices.map(\.deviceID))) else { throw RestoreFailure.differentDevices }
        let current: String?
        do { current = try load() } catch { throw RestoreFailure.readKey }
        guard expected == deviceIDs(), current == previous else { throw RestoreFailure.existingOwner }
        do { try save(token) } catch { throw RestoreFailure.saveKey }
    }
}

@MainActor struct DeviceRestoration {
    let isEmpty: () -> Bool
    let restore: ([CloudDeviceSummary]) -> Void
    var load: () throws -> String? = { try CloudTokenStore.load(account: CloudDefaults.address) }
    var save: (String) throws -> Void = {
        try CloudTokenStore.save($0, account: CloudDefaults.address, replaceExisting: false)
    }
    var exchange: (AccountTransferCode) async throws -> String = { try await $0.exchange() }
    var fetch: (String) async throws -> [CloudDeviceSummary] = { token in
        guard let url = URL(string: CloudDefaults.address) else { throw RestoreFailure.devices }
        return try await CloudClient(baseURL: url, ownerToken: token).devices()
    }

    private func currentOwner() throws -> String? {
        guard isEmpty() else { throw RestoreFailure.existingDevices }
        do { return try load() } catch { throw RestoreFailure.readKey }
    }

    func checkTransferAllowed() throws {
        guard try currentOwner() == nil else { throw RestoreFailure.existingOwner }
    }

    func run(using code: AccountTransferCode?) async throws -> Bool {
        let token: String
        if let code {
            try checkTransferAllowed()
            do { token = try await exchange(code) }
            catch let failure as RestoreFailure { throw failure }
            catch { throw RestoreFailure.exchange }
            try checkTransferAllowed()
            // Save before querying the device list. A consumed code cannot be retried.
            do { try save(token) }
            catch let error as NSError where error.domain == NSOSStatusErrorDomain && error.code == Int(errSecDuplicateItem) {
                throw RestoreFailure.existingOwner
            } catch { throw RestoreFailure.saveKey }
        } else {
            guard let saved = try currentOwner() else { throw RestoreFailure.noOwner }
            token = saved
        }
        let remote: [CloudDeviceSummary]
        do { remote = try await fetch(token) } catch { throw RestoreFailure.devices }
        guard try currentOwner() == token else { throw RestoreFailure.existingOwner }
        restore(remote)
        return !remote.isEmpty
    }
}
