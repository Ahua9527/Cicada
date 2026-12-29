import CicadaCore
import CicadaIPC
import CicadaRelayClient
import Foundation
import XCTest

final class InProcessSnapshotBridgeTests: XCTestCase {
    func testDaemonRuntimeUISnapshotReturnsActiveOnlyGrantsAndMatchesInProcess() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let configPath = dir.appendingPathComponent("config.json").path
        let policyPath = dir.appendingPathComponent("policy.json").path
        let grantPath = dir.appendingPathComponent("grants.json").path
        let identityPath = dir.appendingPathComponent("identity.json").path
        let statePath = dir.appendingPathComponent("state.json").path
        let logPath = dir.appendingPathComponent("daemon.log").path
        let socketPath = dir.appendingPathComponent("d.sock").path
        let notifierPath = dir.appendingPathComponent("n.sock").path

        let configStore = ConfigStore(path: configPath)
        let config = try configStore.initializeLocalDefaultIfNeeded()

        let policyStore = LocalPolicyStore(path: policyPath)
        let customPolicy = LocalPolicy(
            bonjourEnabled: false,
            defaultLeaseMinutes: 180,
            autoLockOnLeaseExpiry: true
        )
        try policyStore.save(customPolicy)

        // 构造恶劣历史授权场景：20 条活跃授权 + 980 条已撤销历史授权（1,000 条）
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        var seededGrants: [ClientGrant] = []
        seededGrants.reserveCapacity(1_000)
        for index in 0 ..< 20 {
            seededGrants.append(
                ClientGrant(
                    grantId: "grant-active-\(index)",
                    deviceId: config.deviceId,
                    clientId: "ios-active-\(index)",
                    name: "iPhone Active \(index)",
                    tokenHash: String(repeating: "a", count: 43),
                    tokenPreview: "cicada_tk_act...\(String(format: "%04d", index))",
                    allowedCommands: ["ping", "status", "lock"],
                    expiresAt: nowMs + 86_400_000,
                    revokedAt: nil,
                    createdAt: nowMs - 10_000,
                    updatedAt: nowMs - 10_000
                )
            )
        }
        for index in 0 ..< 980 {
            seededGrants.append(
                ClientGrant(
                    grantId: "grant-revoked-\(index)",
                    deviceId: config.deviceId,
                    clientId: "ios-old-\(index)",
                    name: "Old iPhone \(index)",
                    tokenHash: String(repeating: "r", count: 43),
                    tokenPreview: "cicada_tk_old...\(String(format: "%04d", index))",
                    allowedCommands: RemoteCommand.allCases.map(\.rawValue),
                    expiresAt: nowMs + 86_400_000,
                    revokedAt: nowMs - 5_000,
                    createdAt: nowMs - 20_000,
                    updatedAt: nowMs - 5_000
                )
            )
        }
        let encodedGrants = try JSONEncoder().encode(seededGrants)
        try encodedGrants.write(to: URL(fileURLWithPath: grantPath), options: .atomic)

        let grantStore = ClientGrantStore(path: grantPath)
        let identityStore = RelayIdentityStore(path: identityPath)
        let runtime = CicadaDaemonRuntime(
            configStore: configStore,
            policyStore: policyStore,
            grantStore: grantStore,
            identityStore: identityStore,
            daemonSocketPath: socketPath,
            notifierSocketPath: notifierPath,
            daemonLogPath: logPath,
            daemonStatePath: statePath,
            enableLocalNetworkServer: false
        )

        XCTAssertEqual(runtime.start(enableFileLogging: false), .started)
        defer { runtime.stop() }

        let client = UdsDaemonControlClient(socketPath: socketPath, timeoutMs: 2_000)

        // 1. Batched ui_snapshot UDS RPC 仅返回 20 条活跃授权（跳过 980 条已撤销历史）
        let udsSnapshot = try client.uiSnapshot(timeoutMs: 2_000)
        XCTAssertEqual(udsSnapshot.localPolicy, customPolicy)
        XCTAssertEqual(udsSnapshot.activeGrants.count, 20)
        XCTAssertTrue(udsSnapshot.activeGrants.allSatisfy { $0.revokedAt == nil })
        XCTAssertEqual(udsSnapshot.workSession.remainingSeconds, 0)
        XCTAssertNotNil(udsSnapshot.runtimeState)
        XCTAssertEqual(udsSnapshot.runtimeState?.publicKeyFingerprint?.count, 64)

        // 2. 进程内直接快照与 UDS 聚合快照完全一致
        let directSnapshot = runtime.currentUISnapshot()
        XCTAssertEqual(directSnapshot, udsSnapshot)

        // 3. 传统 4 个 RPC 保持 100% 兼容（grant_list 仍返回全量 1,000 条供 CLI 使用）
        let legacyPolicy = try client.localPolicyGet()
        XCTAssertTrue(legacyPolicy.ok)
        XCTAssertEqual(legacyPolicy.localPolicy, customPolicy)

        let legacyGrants = try client.grantList()
        XCTAssertTrue(legacyGrants.ok)
        XCTAssertEqual(legacyGrants.clientGrants?.count, 1_000)

        let legacyPending = try client.pairingPendingList()
        XCTAssertTrue(legacyPending.ok)
        XCTAssertEqual(legacyPending.pendingPairingRequests, [])

        let legacyWS = try client.workSessionStatus()
        XCTAssertTrue(legacyWS.ok)
        XCTAssertEqual(legacyWS.workSessionRemainingSeconds, 0)

        // 4. 运行期 grantCreate / grantRevoke / localPolicySet 立即同步到内存缓存快照
        let created = try client.grantCreate(name: "iPad Pro", commands: ["ping", "status"], ttlMs: 60_000)
        let createdGrantId = try XCTUnwrap(created.clientGrant?.grantId)
        XCTAssertEqual(runtime.currentUISnapshot().activeGrants.count, 21)
        XCTAssertTrue(runtime.currentUISnapshot().activeGrants.contains(where: { $0.grantId == createdGrantId }))

        let revoked = try client.grantRevoke(grantId: createdGrantId)
        XCTAssertTrue(revoked.ok)
        XCTAssertEqual(runtime.currentUISnapshot().activeGrants.count, 20)
        XCTAssertFalse(runtime.currentUISnapshot().activeGrants.contains(where: { $0.grantId == createdGrantId }))

        let updatedPolicy = LocalPolicy(bonjourEnabled: true, defaultLeaseMinutes: 90, autoLockOnLeaseExpiry: false)
        let setResp = try client.localPolicySet(updatedPolicy)
        XCTAssertTrue(setResp.ok)
        XCTAssertEqual(runtime.currentUISnapshot().localPolicy, updatedPolicy)
        XCTAssertEqual(try client.uiSnapshot().localPolicy, updatedPolicy)
    }

    func testDaemonUISnapshotPayloadRoundTripsCodable() throws {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let payload = DaemonUISnapshotPayload(
            localPolicy: LocalPolicy(bonjourEnabled: true, defaultLeaseMinutes: 120, autoLockOnLeaseExpiry: true),
            localControlPort: 18787,
            activeGrants: [
                ClientGrant(
                    grantId: "g-1",
                    deviceId: "MAC_0123456789ABCDEF0123456789ABCDEF",
                    name: "iPhone 16",
                    tokenHash: "hash",
                    tokenPreview: "cicada_tk_ab...1234",
                    allowedCommands: ["ping", "status"],
                    expiresAt: nowMs + 60_000,
                    createdAt: nowMs,
                    updatedAt: nowMs
                ),
            ],
            pendingRequests: [
                PendingPairingRequest(
                    requestId: "pair-1",
                    clientId: "ios-1",
                    clientName: "iPhone",
                    clientFingerprint: "fp-1",
                    createdAtMs: nowMs,
                    expiresAtMs: nowMs + 90_000
                ),
            ],
            pairingCode: PairingCodeState(code: "123 · 456", expiresAtMs: nowMs + 180_000),
            workSession: DaemonWorkSessionSnapshot(
                remainingSeconds: 1800,
                sessionId: "ws_12345678",
                leaseMinutes: 30,
                noSleepActive: true,
                sleepHoldActive: true,
                continuous: false
            ),
            runtimeState: DaemonRuntimeSnapshot(
                mode: "connected",
                connectionState: "connected",
                updatedAt: nowMs,
                lastRttMs: 24,
                lastHttpStatus: nil,
                lastError: nil,
                publicKeyFingerprint: String(repeating: "f", count: 64)
            )
        )

        let data = try JSONEncoder().encode(payload)
        let decoded = try JSONDecoder().decode(DaemonUISnapshotPayload.self, from: data)
        XCTAssertEqual(decoded, payload)
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cicada-bridge-rt-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
