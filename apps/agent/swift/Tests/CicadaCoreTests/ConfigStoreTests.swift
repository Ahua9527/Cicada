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

        config.deviceId = "MAC_0123456789ABCDEF0123456789ABCDE" // 31 hex chars
        XCTAssertThrowsError(try config.validate())

        config.deviceId = "MAC_0123456789ABCDEF0123456789ABCDEG" // non-hex 'G'
        XCTAssertThrowsError(try config.validate())

        config.deviceId = "mac_0123456789abcdef0123456789abcdef" // lowercase prefix
        XCTAssertThrowsError(try config.validate())

        config.deviceId = "MAC_0123456789abcdef0123456789ABCDEF" // mixed-case hex allowed
        XCTAssertNoThrow(try config.validate())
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

    func testConfigStoreCacheInvalidatesOnExternalWriteAndDelete() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("cicada-cfg-cache-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let configPath = tempDir.appendingPathComponent("config.json").path
        let reader = ConfigStore(path: configPath)
        let writer = ConfigStore(path: configPath)

        var cfg = CicadaConfig.defaultConfig()
        cfg.relayURL = "https://first.example.org"
        try writer.save(cfg)

        XCTAssertEqual(try reader.load().relayURL, "https://first.example.org")
        XCTAssertEqual(try reader.load().relayURL, "https://first.example.org")

        cfg.relayURL = "https://second.example.org"
        try writer.save(cfg)
        XCTAssertEqual(try reader.load().relayURL, "https://second.example.org")

        try FileManager.default.removeItem(atPath: configPath)
        XCTAssertThrowsError(try reader.load())
    }

    func testLocalPolicyStoreCacheInvalidatesOnExternalWriteAndDelete() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("cicada-pol-cache-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let policyPath = tempDir.appendingPathComponent("local-policy.json").path
        let reader = LocalPolicyStore(path: policyPath)
        let writer = LocalPolicyStore(path: policyPath)

        XCTAssertEqual(reader.load(), LocalPolicy())

        let first = LocalPolicy(bonjourEnabled: false, defaultLeaseMinutes: 90, autoLockOnLeaseExpiry: true)
        try writer.save(first)
        XCTAssertEqual(reader.load(), first)
        XCTAssertEqual(reader.load(), first)

        let second = LocalPolicy(bonjourEnabled: true, defaultLeaseMinutes: 180, autoLockOnLeaseExpiry: false)
        try writer.save(second)
        XCTAssertEqual(reader.load(), second)

        try FileManager.default.removeItem(atPath: policyPath)
        XCTAssertEqual(reader.load(), LocalPolicy())
    }
}
