import XCTest
import CryptoKit
@testable import Heater

final class FirmwarePackageStoreTests: XCTestCase {
    func testCacheIsScopedAndRejectsDamagedImage() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try FirmwarePackageStore(directory: dir)
        let image = Data([0xe9, 0x01, 0x02])
        let digest = SHA256.hash(data: image).map { String(format: "%02x", $0) }.joined()
        let manifest = LocalFirmwarePackage.Manifest(target: "heater-esp32-4m-v1", version: "1.32.0",
            build: 59, size: image.count, sha256: digest, signature: "signed")
        let package = LocalFirmwarePackage(manifest: manifest, image: image)
        XCTAssertNil(try store.load(for: "other"))
        try store.save(package, for: "one")
        XCTAssertEqual(try store.load(for: "one")?.image, image)
        XCTAssertNil(try store.load(for: "other"))
        XCTAssertThrowsError(try store.save(LocalFirmwarePackage(manifest: manifest, image: Data([0xe9])), for: "one"))
        XCTAssertEqual(try store.load(for: "one")?.image, image)
    }
}
