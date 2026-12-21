import Foundation
import Security

struct SmartLifeLink: Codable, Equatable, Sendable {
    let account: SmartLifeAccount
    let namespace: UUID
}

protocol SmartLifeSaving {
    func load() throws -> SmartLifeLink?
    func save(_ link: SmartLifeLink) throws
    func forget() throws
    func catalog(for link: SmartLifeLink) -> [SmartLifeDevice]
    func remember(_ devices: [SmartLifeDevice], for link: SmartLifeLink)
}

struct SmartLifeVault: SmartLifeSaving {
    private struct StorageError: Error {}
    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "ru.heater.ios.smartlife.personal.v1",
         kSecAttrAccount as String: "linked-project",
         kSecAttrSynchronizable as String: false]
    }

    func load() throws -> SmartLifeLink? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = item as? Data else { throw StorageError() }
        let link = try JSONDecoder().decode(SmartLifeLink.self, from: bytes)
        guard link.account.isValid else { throw StorageError() }
        return link
    }

    func save(_ link: SmartLifeLink) throws {
        let changes: [String: Any] = [
            kSecValueData as String: try JSONEncoder().encode(link),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        var status = SecItemUpdate(query as CFDictionary, changes as CFDictionary)
        if status == errSecItemNotFound {
            let item = query.merging(changes) { _, value in value }
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw StorageError() }
    }

    func forget() throws {
        let result = SecItemDelete(query as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else { throw StorageError() }
        if let file = cacheURL { try? FileManager.default.removeItem(at: file) }
    }

    // Only the list can survive a restart offline. Never cache keys, readings,
    // online flags, personal locations or raw responses in the catalogue.
    private struct Listing: Codable {
        let namespace: UUID
        let entries: [Entry]
        struct Entry: Codable {
            let id, name, category: String
            let productName: String?
        }
    }

    private var cacheURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("smartlife-catalog-v1.json")
    }

    func catalog(for link: SmartLifeLink) -> [SmartLifeDevice] {
        guard let file = cacheURL, let data = try? Data(contentsOf: file),
              let list = try? JSONDecoder().decode(Listing.self, from: data),
              list.namespace == link.namespace else { return [] }
        return list.entries.map {
            SmartLifeDevice(id: $0.id, name: $0.name, category: $0.category, online: nil,
                            productName: $0.productName, status: [])
        }
    }

    func remember(_ devices: [SmartLifeDevice], for link: SmartLifeLink) {
        let list = Listing(namespace: link.namespace, entries: devices.map {
            Listing.Entry(id: $0.id, name: $0.name, category: $0.category, productName: $0.productName)
        })
        guard let file = cacheURL, let data = try? JSONEncoder().encode(list) else { return }
        #if os(iOS)
        try? data.write(to: file, options: [.atomic, .completeFileProtection])
        #else
        try? data.write(to: file, options: .atomic)
        #endif
    }
}
