import CicadaCore
import CicadaIPC
import CicadaRelayClient
import Foundation
import XCTest

final class CicadaDaemonRuntimeTests: XCTestCase {
    func testEmbeddedRuntimeStartsServesControlSocketAndReleasesLockOnStop() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cicada-rt-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let socketPath = dir.appendingPathComponent("d.sock").path
        let notifierPath = dir.appendingPathComponent("n.sock").path
        let configPath = dir.appendingPathComponent("config.json").path
        let policyPath = dir.appendingPathComponent("policy.json").path
        let grantPath = dir.appendingPathComponent("grants.json").path
        let identityPath = dir.appendingPathComponent("identity.json").path
        let statePath = dir.appendingPathComponent("state.json").path
        let logPath = dir.appendingPathComponent("daemon.log").path

        let runtime = CicadaDaemonRuntime(
            configStore: ConfigStore(path: configPath),
            policyStore: LocalPolicyStore(path: policyPath),
            grantStore: ClientGrantStore(path: grantPath),
            identityStore: RelayIdentityStore(path: identityPath),
            daemonSocketPath: socketPath,
            notifierSocketPath: notifierPath,
            daemonLogPath: logPath,
            daemonStatePath: statePath,
            enableLocalNetworkServer: false
        )

        XCTAssertFalse(runtime.isRunning)
        XCTAssertEqual(runtime.start(enableFileLogging: false), .started)
        XCTAssertTrue(runtime.isRunning)
        XCTAssertEqual(runtime.start(enableFileLogging: false), .alreadyRunning)

        // 同一 socket 锁路径下第二个实例不能重复接管
        let contender = CicadaDaemonRuntime(
            configStore: ConfigStore(path: configPath),
            policyStore: LocalPolicyStore(path: policyPath),
            grantStore: ClientGrantStore(path: grantPath),
            identityStore: RelayIdentityStore(path: identityPath),
            daemonSocketPath: socketPath,
            notifierSocketPath: notifierPath,
            daemonLogPath: logPath,
            daemonStatePath: statePath,
            enableLocalNetworkServer: false
        )
        XCTAssertEqual(contender.start(enableFileLogging: false), .lockHeldByAnotherProcess)
        XCTAssertFalse(contender.isRunning)

        // 通过真实 UDS 控制通道验证在进程内也能正常响应 IPC 请求
        let client = UdsDaemonControlClient(socketPath: socketPath, timeoutMs: 1_500)
        let policyResp = try client.localPolicyGet()
        XCTAssertTrue(policyResp.ok)
        XCTAssertNotNil(policyResp.localPolicy)

        let statusResp = try client.workSessionStatus()
        XCTAssertTrue(statusResp.ok)
        XCTAssertEqual(statusResp.workSessionRemainingSeconds, 0)

        runtime.stop()
        XCTAssertFalse(runtime.isRunning)

        // 停止后文件锁释放，其他实例可以顺利重新接管
        XCTAssertEqual(contender.start(enableFileLogging: false), .started)
        XCTAssertTrue(contender.isRunning)
        contender.stop()
        XCTAssertFalse(contender.isRunning)
    }
}
