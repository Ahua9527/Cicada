import XCTest
@testable import CicadaCore

final class ClientGrantTests: XCTestCase {
    func testCreateStoresOnlyTokenHashAndPreview() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("cicada-grant-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let path = tempDir.appendingPathComponent("client-grants.json").path
        let store = ClientGrantStore(path: path)

        let result = try store.create(
            deviceId: "MAC_0123456789ABCDEF0123456789ABCDEF",
            name: "iPhone",
            commands: ["ping", "status"],
            ttlMs: 60_000,
            now: Date(timeIntervalSince1970: 1_704_067_200)
        )

        XCTAssertTrue(result.token.hasPrefix("cicada_tk_"))
        XCTAssertFalse(result.grant.tokenHash.contains(result.token))
        XCTAssertFalse(result.grant.tokenPreview.contains(result.token))
        XCTAssertEqual(result.grant.allowedCommands, ["ping", "status"])
        XCTAssertEqual(try store.list().count, 1)
    }

    func testAllCommandsExpandsToNonHighRiskCommandSet() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("cicada-grant-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let store = ClientGrantStore(path: tempDir.appendingPathComponent("client-grants.json").path)

        let result = try store.create(
            deviceId: "MAC_0123456789ABCDEF0123456789ABCDEF",
            name: "All",
            commands: ["all"],
            ttlMs: 60_000
        )

        XCTAssertEqual(
            Set(result.grant.allowedCommands),
            Set(RemoteCommand.allCases.filter { !$0.isHighRisk }.map(\.rawValue))
        )
        XCTAssertFalse(result.grant.allowedCommands.contains("sentry_stop"))
        XCTAssertFalse(result.grant.allowedCommands.contains("sentry_unlock"))
    }

    func testAllWithNamedHighRiskCommandIncludesIt() {
        let commands = ClientGrantStore.normalizeCommands(["all", "sentry_stop"])

        XCTAssertTrue(commands.contains("sentry_stop"))
        XCTAssertTrue(commands.contains("ping"))
        XCTAssertFalse(commands.contains("sentry_unlock"))
    }

    func testUnknownAndRemovedCommandsAreFiltered() {
        XCTAssertEqual(
            ClientGrantStore.normalizeCommands(["ping", "format_disk", "bt_toggle", "shutdown"]),
            ["ping"]
        )
        XCTAssertFalse(ClientGrantStore.normalizeCommands(["all", "format_disk"]).contains("format_disk"))
    }

    func testRevokeMarksGrantAndAuthorizationFails() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("cicada-grant-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let store = ClientGrantStore(path: tempDir.appendingPathComponent("client-grants.json").path)
        let result = try store.create(
            deviceId: "MAC_0123456789ABCDEF0123456789ABCDEF",
            name: "iPhone",
            commands: ["ping"],
            ttlMs: 60_000
        )

        let revoked = try store.revoke(grantId: result.grant.grantId)

        XCTAssertNotNil(revoked.revokedAt)
        XCTAssertEqual(
            store.authorize(grantId: result.grant.grantId, command: "ping").code,
            "grant_revoked"
        )
    }

    func testCommandScopeIsEnforced() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("cicada-grant-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let store = ClientGrantStore(path: tempDir.appendingPathComponent("client-grants.json").path)
        let result = try store.create(
            deviceId: "MAC_0123456789ABCDEF0123456789ABCDEF",
            name: "Limited",
            commands: ["ping"],
            ttlMs: 60_000
        )

        XCTAssertTrue(store.authorize(grantId: result.grant.grantId, command: "ping").allowed)
        XCTAssertEqual(
            store.authorize(grantId: result.grant.grantId, command: "lock").code,
            "command_not_allowed"
        )
    }

    func testRePairingSameClientSupersedesPreviousActiveGrants() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("cicada-grant-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let store = ClientGrantStore(path: tempDir.appendingPathComponent("client-grants.json").path)
        let deviceId = "MAC_0123456789ABCDEF0123456789ABCDEF"

        // 模拟旧版无 clientId 的 iPhone 授权 + 另一台 iPad 授权
        let legacyPhone = try store.create(
            deviceId: deviceId,
            name: "iPhone",
            commands: ["ping"],
            ttlMs: 60_000
        )
        let otherDevice = try store.create(
            deviceId: deviceId,
            name: "iPad Pro",
            clientId: "ios-ipad-1",
            commands: ["ping"],
            ttlMs: 60_000
        )

        // 同一台手机带上持久化 clientId 再次配对（同名）时，旧的遗留 iPhone 授权应自动吊销
        let firstModern = try store.create(
            deviceId: deviceId,
            name: "iPhone",
            clientId: "ios-phone-1",
            commands: ["ping", "status"],
            ttlMs: 60_000,
            replaceExistingMatchingClient: true
        )
        XCTAssertEqual(firstModern.supersededGrants.map(\.grantId), [legacyPhone.grant.grantId])
        XCTAssertEqual(try store.activeGrants().count, 2)
        XCTAssertEqual(store.authorize(grantId: legacyPhone.grant.grantId, command: "ping").code, "grant_revoked")

        // 同一台手机改名后再次配对，仍凭相同 clientId 精准去重，不影响 iPad Pro
        let secondModern = try store.create(
            deviceId: deviceId,
            name: "My iPhone 16",
            clientId: "ios-phone-1",
            commands: ["ping", "status"],
            ttlMs: 60_000,
            replaceExistingMatchingClient: true
        )
        XCTAssertEqual(secondModern.supersededGrants.map(\.grantId), [firstModern.grant.grantId])
        let active = try store.activeGrants()
        XCTAssertEqual(active.count, 2)
        XCTAssertTrue(active.contains(where: { $0.grantId == otherDevice.grant.grantId }))
        XCTAssertTrue(active.contains(where: { $0.grantId == secondModern.grant.grantId }))
        XCTAssertEqual(store.authorize(grantId: firstModern.grant.grantId, command: "ping").code, "grant_revoked")
    }
}
