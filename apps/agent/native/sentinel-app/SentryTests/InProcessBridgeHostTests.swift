import CicadaCore
import CicadaIPC
import CicadaRelayClient
import CicadaUI
import Foundation
import XCTest
@testable import Sentry

final class InProcessBridgeHostTests: XCTestCase {
    func testEmbeddedDaemonHostCurrentUISnapshotReturnsNilWhenStoppedOrExternal() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cicada-host-bridge-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let runtime = CicadaDaemonRuntime(
            configStore: ConfigStore(path: dir.appendingPathComponent("config.json").path),
            policyStore: LocalPolicyStore(path: dir.appendingPathComponent("policy.json").path),
            grantStore: ClientGrantStore(path: dir.appendingPathComponent("grants.json").path),
            identityStore: RelayIdentityStore(path: dir.appendingPathComponent("identity.json").path),
            daemonSocketPath: dir.appendingPathComponent("d.sock").path,
            notifierSocketPath: dir.appendingPathComponent("n.sock").path,
            daemonLogPath: dir.appendingPathComponent("daemon.log").path,
            daemonStatePath: dir.appendingPathComponent("state.json").path,
            enableLocalNetworkServer: false
        )
        let host = EmbeddedDaemonHost(
            runtime: runtime,
            cleanupLegacyAgent: {},
            isExternalDaemonResponsive: { false }
        )

        // 1. 启动前必须返回 nil（确保外部 daemon 场景可走 UDS）
        XCTAssertNil(host.currentUISnapshot())

        // 2. 启动后进程内直连返回有效快照
        XCTAssertEqual(host.ensureRunning(), .enabled)
        let snap = try XCTUnwrap(host.currentUISnapshot())
        XCTAssertEqual(snap.localPolicy, LocalPolicy())
        XCTAssertEqual(snap.activeGrants, [])
        XCTAssertEqual(snap.workSession.remainingSeconds, 0)
        XCTAssertNotNil(snap.runtimeState)

        // 3. 停止后必须重新返回 nil
        host.stop()
        XCTAssertNil(host.currentUISnapshot())

        // 4. 若由外部 daemon 占锁，嵌入式 runtime 未运行，必须返回 nil 以自动回退 UDS
        let externalLockRuntime = StubBridgeDaemonRuntime(startOutcome: .lockHeldByAnotherProcess)
        let externalHost = EmbeddedDaemonHost(
            runtime: externalLockRuntime,
            cleanupLegacyAgent: {},
            isExternalDaemonResponsive: { true }
        )
        XCTAssertEqual(externalHost.ensureRunning(), .enabled)
        XCTAssertNil(externalHost.currentUISnapshot())
    }

    @MainActor
    func testSentinelControllerCurrentStatusPayloadMatchesStatusSnapshot() {
        let controller = SentinelController.shared
        let shield = AppModel.shared.privacyShield
        controller.resetForTesting()
        shield.disengage()
        defer {
            shield.disengage()
            controller.resetForTesting()
        }

        let idleSnap = controller.statusSnapshot()
        let idlePayload = controller.currentStatusPayload()
        XCTAssertEqual(idlePayload.state, idleSnap.state)
        XCTAssertEqual(idlePayload.activityHint, idleSnap.activityHint)
        XCTAssertEqual(idlePayload.recordingEnabled, idleSnap.recordingEnabled)
        XCTAssertEqual(idlePayload.sleepHoldActive, idleSnap.sleepHoldActive)
        XCTAssertEqual(idlePayload.sleepHoldSessionId, idleSnap.sleepHoldSessionId)
        XCTAssertEqual(idlePayload.privacyShieldActive, idleSnap.privacyShieldActive)
        XCTAssertEqual(idlePayload.privacyShieldTheme, idleSnap.privacyShieldTheme)

        controller.configureForTesting(
            isMacLocked: { true },
            makeSentry: {
                Sentry(
                    configuration: .init(),
                    onAlarmingActivaty: { _ in },
                    shouldStartRuntimeLoop: false,
                    makeWindowController: { _ in nil },
                    readSystemVolume: { 0.5 },
                    setSystemVolume: { _ in }
                )
            }
        )
        XCTAssertTrue(controller.start().ok)
        let runningPayload = controller.currentStatusPayload()
        XCTAssertEqual(runningPayload.state, "Running")
    }

    @MainActor
    func testHostWiredAppModelRefreshesFromEmbeddedDaemonAndSentinelInProcess() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cicada-host-e2e-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let policyStore = LocalPolicyStore(path: dir.appendingPathComponent("policy.json").path)
        try policyStore.save(LocalPolicy(bonjourEnabled: true, defaultLeaseMinutes: 165, autoLockOnLeaseExpiry: true))

        let runtime = CicadaDaemonRuntime(
            configStore: ConfigStore(path: dir.appendingPathComponent("config.json").path),
            policyStore: policyStore,
            grantStore: ClientGrantStore(path: dir.appendingPathComponent("grants.json").path),
            identityStore: RelayIdentityStore(path: dir.appendingPathComponent("identity.json").path),
            daemonSocketPath: dir.appendingPathComponent("d.sock").path,
            notifierSocketPath: dir.appendingPathComponent("n.sock").path,
            daemonLogPath: dir.appendingPathComponent("daemon.log").path,
            daemonStatePath: dir.appendingPathComponent("state.json").path,
            enableLocalNetworkServer: false
        )
        let host = EmbeddedDaemonHost(
            runtime: runtime,
            cleanupLegacyAgent: {},
            isExternalDaemonResponsive: { false }
        )
        XCTAssertEqual(host.ensureRunning(), .enabled)
        defer { host.stop() }

        let missingSock = dir.appendingPathComponent("missing.sock").path
        let model = LocalInstrumentModel(
            daemonClient: UdsDaemonControlClient(socketPath: missingSock, timeoutMs: 50),
            inProcessSnapshotProvider: { host.currentUISnapshot() }
        )

        await model.refreshFromHostAsync()
        XCTAssertTrue(model.isDaemonReachable)
        XCTAssertEqual(model.leaseMinutes, 165)
        XCTAssertEqual(model.autoLockOnLeaseExpiry, true)
        XCTAssertEqual(model.fullPublicKeyFingerprint.count, 64)
    }
}

private final class StubBridgeDaemonRuntime: EmbeddedDaemonRuntimeControlling {
    var isRunning = false
    let startOutcome: CicadaDaemonStartOutcome

    init(startOutcome: CicadaDaemonStartOutcome) {
        self.startOutcome = startOutcome
    }

    func start(enableFileLogging: Bool) -> CicadaDaemonStartOutcome {
        if startOutcome == .started || startOutcome == .alreadyRunning {
            isRunning = true
        }
        return startOutcome
    }

    func stop() {
        isRunning = false
    }

    func embeddedUISnapshot() -> DaemonUISnapshotPayload? {
        DaemonUISnapshotPayload(
            localPolicy: LocalPolicy(),
            activeGrants: [],
            pendingRequests: [],
            workSession: DaemonWorkSessionSnapshot()
        )
    }
}
