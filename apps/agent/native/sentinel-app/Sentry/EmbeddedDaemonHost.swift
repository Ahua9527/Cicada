import CicadaCore
import CicadaIPC
import CicadaRelayClient
import CicadaSystem
import CicadaUI
import Darwin
import Foundation
import ServiceManagement

protocol EmbeddedDaemonRuntimeControlling {
    var isRunning: Bool { get }
    func start(enableFileLogging: Bool) -> CicadaDaemonStartOutcome
    func stop()
    func embeddedUISnapshot() -> DaemonUISnapshotPayload?
}

extension EmbeddedDaemonRuntimeControlling {
    func embeddedUISnapshot() -> DaemonUISnapshotPayload? { nil }
}

extension CicadaDaemonRuntime: EmbeddedDaemonRuntimeControlling {
    func embeddedUISnapshot() -> DaemonUISnapshotPayload? {
        currentUISnapshot()
    }
}

/// 在 `Cicada.app` 进程内托管后台控制服务（Relay / 局域网配对 / 本机 UDS 控制通道），
/// 免去用户为 `cicada-agent` 手动进入「系统设置 → 登录项与扩展」授权后台运行。
final class EmbeddedDaemonHost {
    static let shared = EmbeddedDaemonHost()

    private let lock = NSLock()
    private let shutdownLock = NSLock()
    private let runtime: any EmbeddedDaemonRuntimeControlling
    private let cleanupLegacyAgent: () -> Void
    private let isExternalDaemonResponsive: () -> Bool
    private var didCleanLegacyAgent = false
    private var isShuttingDown = false

    convenience init() {
        let cicadaHome = CicadaSentinelPaths.cicadaHomeDirectory().path
        let daemonSocketPath = CicadaSentinelPaths.daemonSocketPath()
        let sentinelSocketPath = CicadaSentinelPaths.sentinelSocketPath()
        let policyPath = cicadaHome + "/local-policy.json"

        let runtime = CicadaDaemonRuntime(
            configStore: ConfigStore(path: CicadaSentinelPaths.configPath()),
            policyStore: LocalPolicyStore(path: policyPath),
            grantStore: ClientGrantStore(path: cicadaHome + "/client-grants.json"),
            identityStore: RelayIdentityStore(path: cicadaHome + "/agent.identity.json"),
            daemonSocketPath: daemonSocketPath,
            daemonLogPath: cicadaHome + "/daemon.log",
            daemonStatePath: cicadaHome + "/daemon.state.json",
            onPairingRequestReceived: {
                Task { @MainActor in
                    AppModel.shared.localInstrument.refreshFromHost()
                }
            },
            commandGatewayFactory: {
                MacOSCommandGateway(
                    sentinelSocketPath: sentinelSocketPath,
                    autoStartSentinel: false,
                    localPolicyStore: LocalPolicyStore(path: policyPath)
                )
            }
        )

        self.init(
            runtime: runtime,
            cleanupLegacyAgent: {
                Self.cleanupLegacyStandaloneAgent(daemonSocketPath: daemonSocketPath)
            },
            isExternalDaemonResponsive: {
                (try? UdsDaemonControlClient(socketPath: daemonSocketPath, timeoutMs: 800).localPolicyGet().ok) == true
            }
        )
    }

    init(
        runtime: any EmbeddedDaemonRuntimeControlling,
        cleanupLegacyAgent: @escaping () -> Void,
        isExternalDaemonResponsive: @escaping () -> Bool
    ) {
        self.runtime = runtime
        self.cleanupLegacyAgent = cleanupLegacyAgent
        self.isExternalDaemonResponsive = isExternalDaemonResponsive
    }

    @discardableResult
    func ensureRunning() -> DaemonServiceInstallOutcome {
        lock.lock()
        defer { lock.unlock() }

        guard !shutdownLock.withLock({ isShuttingDown }) else {
            return .failed("应用正在退出")
        }
        if runtime.isRunning {
            return .enabled
        }
        if !didCleanLegacyAgent {
            didCleanLegacyAgent = true
            cleanupLegacyAgent()
        }

        switch runtime.start(enableFileLogging: true) {
        case .started, .alreadyRunning:
            return .enabled
        case .lockHeldByAnotherProcess:
            return isExternalDaemonResponsive()
                ? .enabled
                : .failed("控制通道被其他进程占用")
        case let .failed(reason):
            return .failed(reason)
        }
    }

    /// 仅在进程内嵌入式后台运行且独占 daemon 锁时返回内存快照；
    /// 停止、尚未启动或由外部独立 `cicada-agent` 接管时返回 `nil`，由 UI 自动回退到 UDS。
    /// 使用独立 `shutdownLock` 而非生命周期 `lock`，绝不因启动期 `cleanupLegacyAgent()` 阻塞主线程。
    func currentUISnapshot() -> DaemonUISnapshotPayload? {
        guard !shutdownLock.withLock({ isShuttingDown }), runtime.isRunning else {
            return nil
        }
        return runtime.embeddedUISnapshot()
    }

    func stop() {
        shutdownLock.withLock { isShuttingDown = true }
        lock.lock()
        defer { lock.unlock() }
        runtime.stop()
    }

    static let legacyMigrationDefaultsKey = "didMigrateLegacyLaunchAgentV1"

    /// 升级迁移：清理旧版本注册的独立 `SMAppService.agent` 与用户级 LaunchAgent plist，
    /// 并平滑退出仍在占用 `daemon.sock.lock` 的旧 `cicada-agent` 进程，由主程序接管。
    /// 迁移完成后通过 `UserDefaults` 持久化标记，后续冷启动不再每次发起 `SMAppService.status` BTM XPC（约 6ms），
    /// 仅当磁盘上再次出现旧版 LaunchAgent plist 时重新执行清理。
    static func cleanupLegacyStandaloneAgent(
        daemonSocketPath: String,
        defaults: UserDefaults = .standard,
        legacyPlistPath: String = RuntimePaths.daemonPlistPath,
        unregisterLegacySMService: () -> Bool = {
            let legacyService = SMAppService.agent(plistName: "com.cicada.agent.plist")
            let status = legacyService.status
            if status == .enabled || status == .requiresApproval {
                try? legacyService.unregister()
                let statusAfter = legacyService.status
                return statusAfter != .enabled && statusAfter != .requiresApproval
            }
            return true
        }
    ) {
        let legacyPlistExists = FileManager.default.fileExists(atPath: legacyPlistPath)
        let alreadyMigrated = defaults.bool(forKey: legacyMigrationDefaultsKey)
        guard !alreadyMigrated || legacyPlistExists else { return }

        var smServiceMigrated = alreadyMigrated
        if !alreadyMigrated || legacyPlistExists {
            smServiceMigrated = unregisterLegacySMService()
        }

        if legacyPlistExists {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
            process.arguments = ["unload", legacyPlistPath]
            process.standardOutput = Pipe()
            process.standardError = Pipe()
            try? process.run()
            process.waitUntilExit()
            try? FileManager.default.removeItem(atPath: legacyPlistPath)
        }

        terminateLegacyStandaloneAgentIfHoldingLock(daemonSocketPath: daemonSocketPath)

        if smServiceMigrated && !FileManager.default.fileExists(atPath: legacyPlistPath) {
            defaults.set(true, forKey: legacyMigrationDefaultsKey)
        }
    }

    private static func terminateLegacyStandaloneAgentIfHoldingLock(daemonSocketPath: String) {
        let lockPath = daemonSocketPath + ".lock"
        guard let pidText = try? String(contentsOfFile: lockPath, encoding: .utf8),
              let pid = pid_t(pidText.trimmingCharacters(in: .whitespacesAndNewlines)),
              pid > 1,
              pid != getpid(),
              kill(pid, 0) == 0
        else { return }

        var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let pathLen = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
        let runningPath = pathLen > 0 ? String(cString: pathBuffer) : ""
        guard runningPath.hasSuffix("/cicada-agent") || runningPath.contains("cicada-agent") else {
            return
        }

        _ = kill(pid, SIGTERM)
        _ = ProcessExitWaiter.waitForExit(of: [pid], timeout: 2.0)
    }
}
