import Foundation
import XCTest
@testable import CicadaCore

final class ConfigStoreTests: XCTestCase {
    func testDefaultConfigValidation() throws {
        let config = CicadaConfig.defaultConfig()
        XCTAssertNoThrow(try config.validate())
    }

    func testConfigStoreRoundtrip() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("cicada-swift-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let configPath = tempDir.appendingPathComponent("config.json").path
        let store = ConfigStore(path: configPath)

        var config = CicadaConfig.defaultConfig()
        config.relayURL = "https://example.com"

        try store.save(config)
        let loaded = try store.load()

        XCTAssertEqual(loaded.relayURL, config.relayURL)
        XCTAssertEqual(loaded.deviceId, config.deviceId)
    }

    func testConfigLoadIgnoresObsoleteApiKeyFieldAndSaveDropsIt() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("cicada-swift-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let configPath = tempDir.appendingPathComponent("config.json").path
        let store = ConfigStore(path: configPath)
        let raw = """
        {
          "relayURL": "https://example.com",
          "deviceId": "MAC_0123456789ABCDEF0123456789ABCDEF",
          "apiKey": "legacy-unused",
          "autoConnect": true,
          "showNotifications": true,
          "enableAutoReconnect": true,
          "reconnectInterval": 5000,
          "maxReconnectAttempts": 10,
          "heartbeatInterval": 30000,
          "connectionTimeout": 10000
        }
        """
        try raw.write(toFile: configPath, atomically: true, encoding: .utf8)

        let loaded = try store.load()
        XCTAssertEqual(loaded.relayURL, "https://example.com")
        XCTAssertEqual(loaded.deviceId, "MAC_0123456789ABCDEF0123456789ABCDEF")

        try store.save(loaded)
        let saved = try String(contentsOfFile: configPath, encoding: .utf8)
        XCTAssertFalse(saved.contains("apiKey"))
    }

    func testConfigValidationRejectsInvalidDeviceIdFormat() {
        var config = CicadaConfig.defaultConfig()
        config.deviceId = "dev_1"
        XCTAssertThrowsError(try config.validate())
    }

    func testConfigValidationRejectsInvalidConnectionTimeout() {
        var config = CicadaConfig.defaultConfig()
        config.connectionTimeout = 0
        XCTAssertThrowsError(try config.validate())
    }

    func testRelayURLNormalizerAutoCompletesBareHostAndPreservesValidURLs() {
        XCTAssertEqual(RelayURLNormalizer.normalize("cicada-relay.ahua.space"), "https://cicada-relay.ahua.space")
        XCTAssertEqual(RelayURLNormalizer.normalize("  cicada-relay.ahua.space/  "), "https://cicada-relay.ahua.space")
        XCTAssertEqual(RelayURLNormalizer.normalize("cicada-relay.ahua.space/api"), "https://cicada-relay.ahua.space/api")
        XCTAssertEqual(RelayURLNormalizer.normalize("wss://cicada-relay.ahua.space"), "https://cicada-relay.ahua.space")
        XCTAssertEqual(RelayURLNormalizer.normalize("ws://localhost:8787"), "http://localhost:8787")
        XCTAssertEqual(RelayURLNormalizer.normalize("localhost:8787"), "https://localhost:8787")
        XCTAssertEqual(RelayURLNormalizer.normalize("http://localhost:8787/"), "http://localhost:8787")
        XCTAssertEqual(RelayURLNormalizer.normalize("ftp://relay.example.com"), "ftp://relay.example.com")
        XCTAssertEqual(RelayURLNormalizer.normalize("ftp:relay.example.com"), "ftp:relay.example.com")
        XCTAssertEqual(RelayURLNormalizer.normalize("   "), "")
    }

    func testInitializeLocalDefaultUsesConfiguredReleaseRelayURLWhenPresent() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("cicada-swift-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = ConfigStore(path: tempDir.appendingPathComponent("config.json").path)
        let config = try store.initializeLocalDefaultIfNeeded(defaultRelayURL: "cicada-relay.ahua.space")
        XCTAssertEqual(config.relayURL, "https://cicada-relay.ahua.space")
        XCTAssertTrue(config.autoConnect)
        XCTAssertEqual(config.activeRelayURL, "https://cicada-relay.ahua.space")
    }

    func testInitializeLocalDefaultDisablesAutoConnectWhenNoDefaultRelayConfigured() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("cicada-swift-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = ConfigStore(path: tempDir.appendingPathComponent("config.json").path)
        let config = try store.initializeLocalDefaultIfNeeded(defaultRelayURL: nil)
        XCTAssertEqual(config.relayURL, RelayURLNormalizer.placeholderRelayURL)
        XCTAssertFalse(config.autoConnect)
        XCTAssertNil(config.activeRelayURL)
    }

    func testConfiguredDefaultRelayURLReadsInfoPlistAndEnvironment() {
        XCTAssertEqual(
            RelayURLNormalizer.configuredDefaultRelayURL(
                infoDictionary: ["CicadaDefaultRelayURL": "cicada-relay.ahua.space"],
                environment: [:]
            ),
            "https://cicada-relay.ahua.space"
        )
        XCTAssertEqual(
            RelayURLNormalizer.configuredDefaultRelayURL(
                infoDictionary: ["CicadaDefaultRelayURL": "https://cicada-relay.ahua.space"],
                environment: ["CICADA_DEFAULT_RELAY_URL": ""]
            ),
            nil
        )
        XCTAssertNil(
            RelayURLNormalizer.configuredDefaultRelayURL(
                infoDictionary: ["CicadaDefaultRelayURL": "https://example.com"],
                environment: [:]
            )
        )
    }
}
