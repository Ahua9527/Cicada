import CicadaCore
import CicadaIPC
import CicadaSleepHoldCore
import CicadaSystem
import Darwin
import Foundation
import XCTest
@testable import CicadaUI

final class InProcessSnapshotBridgeTests: XCTestCase {
    @MainActor
    func testLocalInstrumentModelPrefersInProcessProviderWithZeroUDSCalls() async throws {
        let socketPath = makeSocketPath("inproc")
        let actionLock = NSLock()
        var receivedActions: [DaemonControlAction] = []
        let server = UdsDaemonControlServer(socketPath: socketPath)
        try server.start { request in
            actionLock.withLock { receivedActions.append(request.action) }
            return DaemonControlResponse(ok: true)
        }
        defer { server.stop() }

        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let fp = String(repeating: "a", count: 64)
        let expectedGrant = makeGrant(id: "g-direct", name: "iPhone Direct", nowMs: nowMs)
        let pending = PendingPairingRequest(
            requestId: "pair-direct",
            clientId: "ios-new",
            clientName: "iPhone New",
            clientFingerprint: "fp-new",
            createdAtMs: nowMs,
            expiresAtMs: nowMs + 60_000
        )
        let directPayload = DaemonUISnapshotPayload(
            localPolicy: LocalPolicy(bonjourEnabled: true, defaultLeaseMinutes: 180, autoLockOnLeaseExpiry: true),
            localControlPort: 18787,
            activeGrants: [expectedGrant],
            pendingRequests: [pending],
            pairingCode: PairingCodeState(code: "482 · 917", expiresAtMs: nowMs + 120_000),
            workSession: DaemonWorkSessionSnapshot(
                remainingSeconds: 5400,
                sessionId: "ws_test",
                leaseMinutes: 90,
                noSleepActive: true,
                sleepHoldActive: true,
                continuous: false
            ),
            runtimeState: DaemonRuntimeSnapshot(
                mode: "connected",
                connectionState: "connected",
                updatedAt: nowMs,
                lastRttMs: 22,
                lastHttpStatus: nil,
                lastError: nil,
                publicKeyFingerprint: fp
            )
        )

        let model = LocalInstrumentModel(
            daemonClient: UdsDaemonControlClient(socketPath: socketPath, timeoutMs: 1_000),
            inProcessSnapshotProvider: { directPayload }
        )

        await model.refreshFromHostAsync()
        await model.refreshFromHostAsync()

        XCTAssertTrue(actionLock.withLock { receivedActions.isEmpty }, "In-process bridge must open 0 UDS sockets")
        XCTAssertTrue(model.isDaemonReachable)
        XCTAssertEqual(model.localControlPort, 18787)
        XCTAssertEqual(model.bonjourEnabled, true)
        XCTAssertEqual(model.leaseMinutes, 180)
        XCTAssertEqual(model.autoLockOnLeaseExpiry, true)
        XCTAssertEqual(model.authorizedClients.map(\.id), ["g-direct"])
        XCTAssertEqual(model.pendingPairingRequests, [pending])
        XCTAssertEqual(model.pairingCode, "482 · 917")
        XCTAssertEqual(model.activeLeaseRemainingSeconds, 5400)
        XCTAssertEqual(model.nativePowerAssertionActive, true)
        XCTAssertEqual(model.continuousProtection, false)
        XCTAssertEqual(model.daemonConnectionState, "connected")
        XCTAssertEqual(model.relayRttMs, 22)
        XCTAssertEqual(model.rttHistory, [22], "Unchanged updatedAt must not duplicate RTT history entries")
        XCTAssertEqual(model.fullPublicKeyFingerprint, fp)
    }

    @MainActor
    func testLocalInstrumentModelFallsBackToBatchedUISnapshotWhenInProcessReturnsNil() async throws {
        let socketPath = makeSocketPath("batched")
        let actionLock = NSLock()
        var receivedActions: [DaemonControlAction] = []
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let batchedPayload = DaemonUISnapshotPayload(
            localPolicy: LocalPolicy(bonjourEnabled: false, defaultLeaseMinutes: 90, autoLockOnLeaseExpiry: false),
            localControlPort: 18999,
            activeGrants: [makeGrant(id: "g-uds", name: "iPad UDS", nowMs: nowMs)],
            pendingRequests: [],
            pairingCode: PairingCodeState(code: "777 · 888", expiresAtMs: nowMs + 60_000),
            workSession: DaemonWorkSessionSnapshot(
                remainingSeconds: 1200,
                noSleepActive: true,
                sleepHoldActive: false,
                continuous: false
            ),
            runtimeState: DaemonRuntimeSnapshot(
                mode: "connected",
                connectionState: "connected",
                updatedAt: nowMs,
                lastRttMs: 31,
                publicKeyFingerprint: String(repeating: "b", count: 64)
            )
        )

        let server = UdsDaemonControlServer(socketPath: socketPath)
        try server.start { request in
            actionLock.withLock { receivedActions.append(request.action) }
            if request.action == .uiSnapshot {
                return DaemonControlResponse(ok: true, uiSnapshot: batchedPayload)
            }
            return DaemonControlResponse(ok: false, code: "unexpected", error: "should not hit legacy RPCs")
        }
        defer { server.stop() }

        let model = LocalInstrumentModel(
            daemonClient: UdsDaemonControlClient(socketPath: socketPath, timeoutMs: 1_000),
            inProcessSnapshotProvider: { nil }
        )

        await model.refreshFromHostAsync()

        XCTAssertEqual(actionLock.withLock { receivedActions }, [.uiSnapshot])
        XCTAssertTrue(model.isDaemonReachable)
        XCTAssertEqual(model.localControlPort, 18999)
        XCTAssertEqual(model.bonjourEnabled, false)
        XCTAssertEqual(model.leaseMinutes, 90)
        XCTAssertEqual(model.authorizedClients.map(\.id), ["g-uds"])
        XCTAssertEqual(model.pairingCode, "777 · 888")
        XCTAssertEqual(model.activeLeaseRemainingSeconds, 1200)
        XCTAssertEqual(model.nativePowerAssertionActive, true)
        XCTAssertEqual(model.daemonConnectionState, "connected")
        XCTAssertEqual(model.relayRttMs, 31)
    }

    @MainActor
    func testLocalInstrumentModelFallsBackToLegacyRPCsOnUnknownAndInvalidRequestCodes() async throws {
        for legacyRejectCode in ["unknown_action", "invalid_request"] {
            let socketPath = makeSocketPath("legacy-\(legacyRejectCode.prefix(4))")
            let actionLock = NSLock()
            var receivedActions: [DaemonControlAction] = []
            let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
            let activeGrant = makeGrant(id: "g-legacy-active", name: "iPhone Legacy", nowMs: nowMs)
            let revokedGrant = ClientGrant(
                grantId: "g-legacy-revoked",
                deviceId: "MAC_0123456789ABCDEF0123456789ABCDEF",
                name: "Old Phone",
                tokenHash: "h",
                tokenPreview: "prev",
                allowedCommands: ["ping"],
                expiresAt: nowMs + 60_000,
                revokedAt: nowMs - 1_000,
                createdAt: nowMs - 5_000,
                updatedAt: nowMs - 1_000
            )
            let legacyPolicy = LocalPolicy(bonjourEnabled: true, defaultLeaseMinutes: 210, autoLockOnLeaseExpiry: true)

            let server = UdsDaemonControlServer(socketPath: socketPath)
            try server.start { request in
                actionLock.withLock { receivedActions.append(request.action) }
                switch request.action {
                case .uiSnapshot:
                    return DaemonControlResponse(ok: false, code: legacyRejectCode, error: "unsupported")
                case .localPolicyGet:
                    return DaemonControlResponse(ok: true, localPolicy: legacyPolicy, localControlPort: 18787)
                case .grantList:
                    return DaemonControlResponse(ok: true, clientGrants: [activeGrant, revokedGrant])
                case .pairingPendingList:
                    return DaemonControlResponse(
                        ok: true,
                        pairingCode: "333 · 444",
                        pairingExpiresAtMs: nowMs + 60_000,
                        pendingPairingRequests: [],
                        localControlPort: 18787
                    )
                case .workSessionStatus:
                    return DaemonControlResponse(
                        ok: true,
                        commandResult: CommandExecutionResult(
                            success: true,
                            message: "ok",
                            data: ["no_sleep_active": "true", "continuous": "true"]
                        ),
                        workSessionRemainingSeconds: 600
                    )
                default:
                    return DaemonControlResponse(ok: false, code: "unexpected", error: "unexpected")
                }
            }
            defer { server.stop() }

            let model = LocalInstrumentModel(
                daemonClient: UdsDaemonControlClient(socketPath: socketPath, timeoutMs: 1_000),
                inProcessSnapshotProvider: { nil }
            )

            await model.refreshFromHostAsync()

            XCTAssertEqual(
                actionLock.withLock { receivedActions },
                [.uiSnapshot, .localPolicyGet, .grantList, .pairingPendingList, .workSessionStatus],
                "Fallback for code=\(legacyRejectCode)"
            )
            XCTAssertTrue(model.isDaemonReachable)
            XCTAssertEqual(model.leaseMinutes, 210)
            XCTAssertEqual(model.autoLockOnLeaseExpiry, true)
            XCTAssertEqual(model.authorizedClients.map(\.id), ["g-legacy-active"])
            XCTAssertEqual(model.pairingCode, "333 · 444")
            XCTAssertEqual(model.activeLeaseRemainingSeconds, 600)
            XCTAssertEqual(model.continuousProtection, true)
            XCTAssertEqual(model.nativePowerAssertionActive, true)
        }
    }

    @MainActor
    func testLocalInstrumentModelFailsFastOnStalledDaemonWithSingleRPC() async throws {
        let socketPath = makeSocketPath("stalled")
        let stalledServer = try StalledUnixSocketServer(path: socketPath)
        defer { stalledServer.stop() }

        let timeoutMs = 200
        let model = LocalInstrumentModel(
            daemonClient: UdsDaemonControlClient(socketPath: socketPath, timeoutMs: timeoutMs),
            inProcessSnapshotProvider: { nil }
        )

        let start = ContinuousClock.now
        await model.refreshFromHostAsync()
        let elapsed = ContinuousClock.now - start
        let elapsedMs = Double(elapsed.components.seconds) * 1000.0
            + Double(elapsed.components.attoseconds) / 1e15

        // 旧实现会串行超时 4 次（4 × 200ms = 800ms+）；单次 fail-fast 应在 1 次超时内返回。
        XCTAssertEqual(stalledServer.acceptedCount, 1, "Stalled daemon must trigger only 1 RPC timeout, not 4")
        XCTAssertLessThan(elapsedMs, 600.0, "Fail-fast should finish in ~1 timeout, took \(elapsedMs)ms")
        XCTAssertFalse(model.isDaemonReachable)
        XCTAssertEqual(model.daemonConnectionState, "disconnected")
    }

    @MainActor
    func testSentinelsModelPrefersInProcessProviderAndFallsBackToUDS() async {
        var udsCallCount = 0
        var inProcessSnapshot: SentinelStatusSnapshot? = SentinelStatusSnapshot(
            state: "Running",
            activityHint: "",
            recordingEnabled: true,
            sleepHoldActive: true,
            sleepHoldSessionId: "session-direct"
        )
        let udsSnapshot = SentinelStatusSnapshot(
            state: "Activity Detected",
            activityHint: "电源断开",
            recordingEnabled: false,
            sleepHoldActive: false,
            sleepHoldSessionId: ""
        )

        let model = SentinelsModel(
            statusProvider: {
                udsCallCount += 1
                return SentinelControlResponse(ok: true, message: "ok", status: udsSnapshot)
            },
            inProcessStatusProvider: {
                inProcessSnapshot
            }
        )

        // 1. 进程内直连路径：零 UDS 调用
        let ok1 = await model.refresh()
        XCTAssertTrue(ok1)
        XCTAssertEqual(udsCallCount, 0)
        XCTAssertEqual(model.state, .running)
        XCTAssertEqual(model.lastSnapshot, inProcessSnapshot)

        // 2. 当进程内 provider 返回 nil 时无缝回退到 UDS
        inProcessSnapshot = nil
        let ok2 = await model.refresh()
        XCTAssertTrue(ok2)
        XCTAssertEqual(udsCallCount, 1)
        XCTAssertEqual(model.state, .warning)
        XCTAssertEqual(model.lastSnapshot, udsSnapshot)
        XCTAssertEqual(model.diagnostic?.message, "电源断开")
    }

    @MainActor
    func testAppModelWiresBothInProcessProvidersWithoutTouchingSockets() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cicada-appmodel-bridge-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let daemonSnap = DaemonUISnapshotPayload(
            localPolicy: LocalPolicy(bonjourEnabled: true, defaultLeaseMinutes: 150, autoLockOnLeaseExpiry: false),
            localControlPort: 18787,
            activeGrants: [makeGrant(id: "g-app", name: "iPhone App", nowMs: nowMs)],
            pendingRequests: [],
            pairingCode: nil,
            workSession: DaemonWorkSessionSnapshot(remainingSeconds: 300, noSleepActive: true),
            runtimeState: DaemonRuntimeSnapshot(
                mode: "connected",
                connectionState: "connected",
                updatedAt: nowMs,
                lastRttMs: 18,
                publicKeyFingerprint: String(repeating: "c", count: 64)
            )
        )
        let sentinelSnap = SentinelStatusSnapshot(
            state: "Running",
            activityHint: "",
            recordingEnabled: true,
            sleepHoldActive: false,
            sleepHoldSessionId: ""
        )

        let missingSocket = dir.appendingPathComponent("nonexistent.sock").path
        let appModel = AppModel(
            sentinelClient: UdsSentinelControlClient(socketPath: missingSocket, timeoutMs: 50),
            sleepHoldClient: SleepHoldControlClient(socketPath: missingSocket, timeoutMs: 50),
            configStore: ConfigStore(path: dir.appendingPathComponent("config.json").path),
            sentryConfigStore: SentryConfigStore(path: dir.appendingPathComponent("sentry.json").path),
            daemonClient: UdsDaemonControlClient(socketPath: missingSocket, timeoutMs: 50),
            inProcessDaemonSnapshotProvider: { daemonSnap },
            inProcessSentinelStatusProvider: { sentinelSnap }
        )

        let sentinelOk = await appModel.refreshAll()
        XCTAssertTrue(sentinelOk)
        XCTAssertEqual(appModel.sentinels.state, .running)
        XCTAssertTrue(appModel.localInstrument.isDaemonReachable)
        XCTAssertEqual(appModel.localInstrument.authorizedClients.map(\.id), ["g-app"])
        XCTAssertEqual(appModel.localInstrument.relayRttMs, 18)
        XCTAssertEqual(appModel.localInstrument.activeLeaseRemainingSeconds, 300)
    }

    @MainActor
    func testLocalInstrumentModelInfiniteAndTimedDisplaySyncPreservesLocalPolicy() async {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        final class SessionBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value: DaemonWorkSessionSnapshot
            init(_ initial: DaemonWorkSessionSnapshot) { self.value = initial }
            func get() -> DaemonWorkSessionSnapshot { lock.withLock { value } }
            func set(_ next: DaemonWorkSessionSnapshot) { lock.withLock { value = next } }
        }
        let sessionBox = SessionBox(
            DaemonWorkSessionSnapshot(
                remainingSeconds: 0,
                sessionId: nil,
                leaseMinutes: nil,
                noSleepActive: true,
                sleepHoldActive: true,
                continuous: true
            )
        )

        let model = LocalInstrumentModel(
            inProcessSnapshotProvider: {
                DaemonUISnapshotPayload(
                    localPolicy: LocalPolicy(bonjourEnabled: true, defaultLeaseMinutes: 180, autoLockOnLeaseExpiry: false),
                    localControlPort: 18787,
                    activeGrants: [],
                    pendingRequests: [],
                    pairingCode: nil,
                    workSession: sessionBox.get(),
                    runtimeState: DaemonRuntimeSnapshot(
                        mode: "connected",
                        connectionState: "connected",
                        updatedAt: nowMs,
                        lastRttMs: 12
                    )
                )
            }
        )

        // 1. 无限模式（continuous=true, remainingSeconds=0）：展示 `∞` 且不破坏预设 180m 策略
        await model.refreshFromHostAsync()
        XCTAssertTrue(model.isContinuousProtectionActive)
        XCTAssertEqual(model.formattedDisplayLeaseDuration, "∞")
        XCTAssertEqual(model.leaseMinutes, 180)

        // 2. 手机端远程改为 60 分钟定时：滑块展示位置同步到 60m（fraction = 30/210），策略仍保持 180m
        sessionBox.set(
            DaemonWorkSessionSnapshot(
                remainingSeconds: 3600,
                sessionId: "ws_ios60",
                leaseMinutes: 60,
                noSleepActive: true,
                sleepHoldActive: true,
                continuous: false
            )
        )
        await model.refreshFromHostAsync()
        XCTAssertFalse(model.isContinuousProtectionActive)
        XCTAssertEqual(model.formattedDisplayLeaseDuration, "01:00")
        XCTAssertEqual(model.displayLeaseFraction, 30.0 / 210.0, accuracy: 0.001)
        XCTAssertEqual(model.leaseMinutes, 180)

        // 3. 停止保护回到待命：滑块回显本地默认偏好 180m
        sessionBox.set(
            DaemonWorkSessionSnapshot(
                remainingSeconds: 0,
                sessionId: nil,
                leaseMinutes: nil,
                noSleepActive: false,
                sleepHoldActive: false,
                continuous: false
            )
        )
        await model.refreshFromHostAsync()
        XCTAssertFalse(model.isContinuousProtectionActive)
        XCTAssertEqual(model.formattedDisplayLeaseDuration, "03:00")
        XCTAssertEqual(model.displayLeaseFraction, Double(180 - 30) / 210.0, accuracy: 0.001)
    }

    private func makeSocketPath(_ tag: String) -> String {
        "/tmp/cicada-br-\(tag)-\(UUID().uuidString.prefix(8)).sock"
    }

    private func makeGrant(id: String, name: String, nowMs: Int64) -> ClientGrant {
        ClientGrant(
            grantId: id,
            deviceId: "MAC_0123456789ABCDEF0123456789ABCDEF",
            clientId: "ios-\(id)",
            name: name,
            tokenHash: "hash-\(id)",
            tokenPreview: "cicada_tk_ab...1234",
            allowedCommands: ["ping", "status"],
            expiresAt: nowMs + 86_400_000,
            createdAt: nowMs - 1_000,
            updatedAt: nowMs - 1_000
        )
    }
}

private final class StalledUnixSocketServer {
    private let path: String
    private let listenFd: Int32
    private let lock = NSLock()
    private var _acceptedCount = 0
    private var clientFds: [Int32] = []
    private var stopped = false

    var acceptedCount: Int {
        lock.withLock { _acceptedCount }
    }

    init(path: String) throws {
        self.path = path
        _ = unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            buf.initializeMemory(as: CChar.self, repeating: 0)
            _ = path.withCString { src in
                strncpy(buf.baseAddress?.assumingMemoryBound(to: CChar.self), src, maxLen - 1)
            }
        }
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, listen(fd, 8) == 0 else {
            close(fd)
            throw POSIXError(.EIO)
        }
        self.listenFd = fd

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.acceptLoop()
        }
    }

    private func acceptLoop() {
        while true {
            let cfd = accept(listenFd, nil, nil)
            if cfd < 0 { break }
            lock.withLock {
                if stopped {
                    close(cfd)
                } else {
                    _acceptedCount += 1
                    // 故意不回复、不关闭，模拟卡死的外部 daemon
                    clientFds.append(cfd)
                }
            }
        }
    }

    func stop() {
        let fdsToClose: [Int32] = lock.withLock {
            stopped = true
            let list = clientFds
            clientFds.removeAll()
            return list
        }
        _ = shutdown(listenFd, SHUT_RDWR)
        close(listenFd)
        for fd in fdsToClose {
            close(fd)
        }
        _ = unlink(path)
    }

    deinit {
        stop()
    }
}
