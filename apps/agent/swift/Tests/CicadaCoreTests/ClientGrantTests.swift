import CryptoKit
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

    func testCacheInvalidatesImmediatelyOnExternalStoreWritesAndDeletion() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("cicada-grant-ext-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let path = tempDir.appendingPathComponent("client-grants.json").path
        let deviceId = "MAC_0123456789ABCDEF0123456789ABCDEF"

        let readerStore = ClientGrantStore(path: path)
        let writerStore = ClientGrantStore(path: path)

        XCTAssertTrue(try readerStore.list().isEmpty)

        // 外部进程（独立 store 实例）写入新授权后，readerStore 立即通过 stat 失效并命中
        let created = try writerStore.create(
            deviceId: deviceId,
            name: "External CLI",
            commands: ["ping", "status"],
            ttlMs: 60_000
        )
        XCTAssertTrue(readerStore.authorize(grantId: created.grant.grantId, deviceId: deviceId, command: "status").allowed)
        XCTAssertTrue(readerStore.authorizeToken(created.token, deviceId: deviceId, command: "status").allowed)

        let signMsg = "POST\n/v1/local/command\n1735480000000\nnonce-1\ndeadbeef"
        let sigB64 = ClientGrantStore.lanHMACSignature(tokenHash: created.grant.tokenHash, message: signMsg).base64EncodedString()
        XCTAssertTrue(readerStore.authorizeHMAC(
            grantId: created.grant.grantId,
            deviceId: deviceId,
            command: "status",
            signingMessage: signMsg,
            signatureBase64: sigB64
        ).allowed)

        // 外部吊销后立即生效（含 HMAC 路径）
        _ = try writerStore.revoke(grantId: created.grant.grantId)
        XCTAssertEqual(
            readerStore.authorize(grantId: created.grant.grantId, deviceId: deviceId, command: "status").code,
            "grant_revoked"
        )
        XCTAssertEqual(
            readerStore.authorizeToken(created.token, deviceId: deviceId, command: "status").code,
            "grant_revoked"
        )
        XCTAssertEqual(
            readerStore.authorizeHMAC(
                grantId: created.grant.grantId,
                deviceId: deviceId,
                command: "status",
                signingMessage: signMsg,
                signatureBase64: sigB64
            ).code,
            "grant_revoked"
        )

        // 文件被外部删除后缓存立刻清空
        try FileManager.default.removeItem(atPath: path)
        XCTAssertTrue(try readerStore.list().isEmpty)
        XCTAssertEqual(
            readerStore.authorize(grantId: created.grant.grantId, deviceId: deviceId, command: "status").code,
            "invalid_token"
        )
    }

    func testConcurrentAuthorizeHMACAndIndexedAuthScaleCleanly() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("cicada-grant-conc-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let path = tempDir.appendingPathComponent("client-grants.json").path
        let deviceId = "MAC_0123456789ABCDEF0123456789ABCDEF"
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)

        let targetToken = "cicada_tk_concurrent_test_token_0123456789abcdef"
        let targetHash = ClientGrantStore.hashToken(targetToken)
        var grants: [ClientGrant] = (0 ..< 500).map { i in
            ClientGrant(
                grantId: "grant-bulk-\(i)",
                deviceId: deviceId,
                name: "Bulk \(i)",
                tokenHash: ClientGrantStore.hashToken("cicada_tk_bulk_token_\(i)_0123456789abcdef"),
                tokenPreview: "cicada_tk_bulk...cdef",
                allowedCommands: ["ping", "status"],
                expiresAt: nowMs + 600_000,
                createdAt: nowMs - 1_000,
                updatedAt: nowMs - 1_000
            )
        }
        grants.append(ClientGrant(
            grantId: "grant-target",
            deviceId: deviceId,
            name: "Target",
            tokenHash: targetHash,
            tokenPreview: ClientGrantStore.previewToken(targetToken),
            allowedCommands: ["ping", "status"],
            expiresAt: nowMs + 600_000,
            createdAt: nowMs - 1_000,
            updatedAt: nowMs - 1_000
        ))
        try JSONEncoder().encode(grants).write(to: URL(fileURLWithPath: path))

        let store = ClientGrantStore(path: path)
        let msg = "POST\n/v1/local/command\n1735480000000\nnonce-conc\n0123456789abcdef"
        let goodSig = ClientGrantStore.lanHMACSignature(tokenHash: targetHash, message: msg).base64EncodedString()
        let badSig = Data(repeating: 0xAB, count: 32).base64EncodedString()

        let group = DispatchGroup()
        let lock = NSLock()
        var failures: [String] = []
        for t in 0 ..< 8 {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                for i in 0 ..< 40 {
                    let ok = store.authorizeHMAC(
                        grantId: "grant-target",
                        deviceId: deviceId,
                        command: "status",
                        signingMessage: msg,
                        signatureBase64: goodSig
                    )
                    if !ok.allowed {
                        lock.withLock { failures.append("t\(t)-i\(i)-hmac-ok") }
                    }
                    let bad = store.authorizeHMAC(
                        grantId: "grant-target",
                        deviceId: deviceId,
                        command: "status",
                        signingMessage: msg,
                        signatureBase64: badSig
                    )
                    if bad.code != "invalid_signature" {
                        lock.withLock { failures.append("t\(t)-i\(i)-hmac-bad") }
                    }
                    let tok = store.authorizeToken(targetToken, deviceId: deviceId, command: "ping")
                    if !tok.allowed {
                        lock.withLock { failures.append("t\(t)-i\(i)-token") }
                    }
                }
                group.leave()
            }
        }
        group.wait()
        XCTAssertEqual(failures, [])
    }

    func testWritePrunesGrantsExpiredOrRevokedBeyondThirtyDaysOnly() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("cicada-grant-prune-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let path = tempDir.appendingPathComponent("client-grants.json").path
        let deviceId = "MAC_0123456789ABCDEF0123456789ABCDEF"
        let dayMs: Int64 = 24 * 60 * 60 * 1000
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)

        let seedGrants = [
            ClientGrant(
                grantId: "grant-old-revoked",
                deviceId: deviceId,
                name: "Old Revoked",
                tokenHash: "h1",
                tokenPreview: "p1",
                allowedCommands: ["ping"],
                expiresAt: nowMs + 10 * dayMs,
                revokedAt: nowMs - 31 * dayMs,
                createdAt: nowMs - 40 * dayMs,
                updatedAt: nowMs - 31 * dayMs
            ),
            ClientGrant(
                grantId: "grant-recent-revoked",
                deviceId: deviceId,
                name: "Recent Revoked",
                tokenHash: "h2",
                tokenPreview: "p2",
                allowedCommands: ["ping"],
                expiresAt: nowMs + 10 * dayMs,
                revokedAt: nowMs - 10 * dayMs,
                createdAt: nowMs - 20 * dayMs,
                updatedAt: nowMs - 10 * dayMs
            ),
            ClientGrant(
                grantId: "grant-old-expired",
                deviceId: deviceId,
                name: "Old Expired",
                tokenHash: "h3",
                tokenPreview: "p3",
                allowedCommands: ["ping"],
                expiresAt: nowMs - 31 * dayMs,
                revokedAt: nil,
                createdAt: nowMs - 60 * dayMs,
                updatedAt: nowMs - 60 * dayMs
            ),
            ClientGrant(
                grantId: "grant-recent-expired",
                deviceId: deviceId,
                name: "Recent Expired",
                tokenHash: "h4",
                tokenPreview: "p4",
                allowedCommands: ["ping"],
                expiresAt: nowMs - 5 * dayMs,
                revokedAt: nil,
                createdAt: nowMs - 20 * dayMs,
                updatedAt: nowMs - 20 * dayMs
            ),
            ClientGrant(
                grantId: "grant-active",
                deviceId: deviceId,
                name: "Active",
                tokenHash: "h5",
                tokenPreview: "p5",
                allowedCommands: ["ping"],
                expiresAt: nowMs + 10 * dayMs,
                revokedAt: nil,
                createdAt: nowMs - 1 * dayMs,
                updatedAt: nowMs - 1 * dayMs
            ),
        ]
        try JSONEncoder().encode(seedGrants).write(to: URL(fileURLWithPath: path))

        let store = ClientGrantStore(path: path)
        let created = try store.create(
            deviceId: deviceId,
            name: "Fresh",
            commands: ["ping"],
            ttlMs: 7 * dayMs,
            now: now
        )

        let remainingIds = Set(try store.list().map(\.grantId))
        XCTAssertFalse(remainingIds.contains("grant-old-revoked"))
        XCTAssertFalse(remainingIds.contains("grant-old-expired"))
        XCTAssertTrue(remainingIds.contains("grant-recent-revoked"))
        XCTAssertTrue(remainingIds.contains("grant-recent-expired"))
        XCTAssertTrue(remainingIds.contains("grant-active"))
        XCTAssertTrue(remainingIds.contains(created.grant.grantId))
    }

    func testHashTokenMatchesReferenceBase64URLSHA256() {
        let samples = [
            "cicada_tk_a",
            "cicada_tk_0123456789abcdef0123456789abcdef",
            "cicada_tk_with_special_chars_+/=xyz1234567890",
        ]
        for token in samples {
            let expected = Data(SHA256.hash(data: Data(token.utf8)))
                .base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
            XCTAssertEqual(ClientGrantStore.hashToken(token), expected)
        }
    }
}
