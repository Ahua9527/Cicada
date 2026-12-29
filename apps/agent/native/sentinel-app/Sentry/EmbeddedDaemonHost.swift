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
}

extension CicadaDaemonRuntime: EmbeddedDaemonRuntimeControlling {}

/// 在 `Cicada.app` 进程内托管后台控制服务（Relay / 局域网配对 / 本机 UDS 控制通道），
/// 免去用户为 `cicada-agent` 手动进入「系统设置 → 登录项与扩展」授权后台运行。
final class EmbeddedDaemonHost {
    static let shared = EmbeddedDaemonHost()

    private let lock = NSLock()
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

        guard !isShuttingDown else {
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

    func stop() {
        lock.lock()
        defer { lock.unlock() }
        isShuttingDown = true
        runtime.stop()
    }

    /// 升级迁移：清理旧版本注册的独立 `SMAppService.agent` 与用户级 LaunchAgent plist，
    /// 并平滑退出仍在占用 `daemon.sock.lock` 的旧 `cicada-agent` 进程，由主程序接管。
    private static func cleanupLegacyStandaloneAgent(daemonSocketPath: String) {
        let legacyService = SMAppService.agent(plistName: "com.cicada.agent.plist")
        if legacyService.status == .enabled || legacyService.status == .requiresApproval {
            try? legacyService.unregister()
        }

        let legacyPlistPath = RuntimePaths.daemonPlistPath
        if FileManager.default.fileExists(atPath: legacyPlistPath) {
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
        for _ in 0 ..< 20 {
            if kill(pid, 0) != 0 { break }
            Thread.sleep(forTimeInterval: 0.1)
        }
    }
}
