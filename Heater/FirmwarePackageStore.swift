import Foundation
import CryptoKit

/// Stores a previously downloaded signed release so it can be used without
/// internet. Firmware authenticity is checked by the controller on receipt.
struct FirmwarePackageStore {
    private let directory: URL

    init(directory: URL? = nil) throws {
        if let directory {
            self.directory = directory
        } else {
            let support = try FileManager.default.url(for: .applicationSupportDirectory,
                in: .userDomainMask, appropriateFor: nil, create: true)
            self.directory = support.appendingPathComponent("FirmwarePackages", isDirectory: true)
        }
    }

    private func file(for deviceID: String) throws -> URL {
        guard !deviceID.isEmpty, deviceID.utf8.count <= 128 else { throw CloudClient.Failure.invalidDevice }
        let name = SHA256.hash(data: Data(deviceID.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(name + ".json", isDirectory: false)
    }

    func save(_ package: LocalFirmwarePackage, for deviceID: String) throws {
        _ = try package.validated()
        let url = try file(for: deviceID)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(package)
        guard data.count <= 2_000_000 else { throw CloudClient.Failure.response }
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func load(for deviceID: String) throws -> LocalFirmwarePackage? {
        let url = try file(for: deviceID)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let size = attributes[.size] as? NSNumber, size.intValue <= 2_000_000 else {
            throw CloudClient.Failure.response
        }
        return try JSONDecoder().decode(LocalFirmwarePackage.self, from: Data(contentsOf: url)).validated()
    }
}
