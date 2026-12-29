import Foundation
import CicadaCore
import CicadaIPC
import CicadaRelayClient
import CicadaSleepHoldCore
import CicadaSystem

public protocol DaemonManaging {
    func install() throws
    func start() throws
    func stop()
    func restart() throws
    func uninstall()
    func status() -> DaemonStatus
    func logPaths() -> [String]
}

public protocol SentinelAppManaging {
    func install() throws
    func start() throws
    func stop()
    func restart() throws
    func uninstall()
    func status() -> SentinelAppStatus
}

public protocol DaemonControlClienting {
    func grantCreate(name: String, commands: [String], ttlMs: Int64) throws -> DaemonControlResponse
    func grantCreate(name: String, commands: [String], ttlMs: Int64, existingToken: String?) throws -> DaemonControlResponse
    func grantList() throws -> DaemonControlResponse
    func grantRevoke(grantId: String) throws -> DaemonControlResponse
    func powerAssertionStart() throws -> DaemonControlResponse
    func powerAssertionStop() throws -> DaemonControlResponse
    func sentryStart() throws -> DaemonControlResponse
    func sentryStop() throws -> DaemonControlResponse
    func sentryStatus() throws -> DaemonControlResponse
    func sentryUnlock() throws -> DaemonControlResponse
    func relayConfigReload(enrollmentCode: String?) throws -> DaemonControlResponse
    func workSessionStart(leaseMinutes: Int?) throws -> DaemonControlResponse
    func workSessionStart(leaseMinutes: Int?, params: [String: String]?) throws -> DaemonControlResponse
    func workSessionStop() throws -> DaemonControlResponse
    func workSessionStop(params: [String: String]?) throws -> DaemonControlResponse
    func workSessionStatus() throws -> DaemonControlResponse
}

public extension DaemonControlClienting {
    func grantCreate(name: String, commands: [String], ttlMs: Int64, existingToken: String?) throws -> DaemonControlResponse {
        try grantCreate(name: name, commands: commands, ttlMs: ttlMs)
    }

    func relayConfigReload(enrollmentCode: String?) throws -> DaemonControlResponse {
        DaemonControlResponse(ok: true)
    }

    func workSessionStart(leaseMinutes: Int?) throws -> DaemonControlResponse {
        try powerAssertionStart()
    }

    func workSessionStart(leaseMinutes: Int?, params: [String: String]?) throws -> DaemonControlResponse {
        try workSessionStart(leaseMinutes: leaseMinutes)
    }

    func workSessionStop() throws -> DaemonControlResponse {
        try powerAssertionStop()
    }

    func workSessionStop(params: [String: String]?) throws -> DaemonControlResponse {
        try workSessionStop()
    }

    func workSessionStatus() throws -> DaemonControlResponse {
        DaemonControlResponse(ok: false, code: "unsupported", error: "unsupported")
    }
}

public protocol LocalCommandExecuting {
    func execute(command rawCommand: String) -> CommandExecutionResult
    func execute(command rawCommand: String, params: [String: String]) -> CommandExecutionResult
}

public extension LocalCommandExecuting {
    func execute(command rawCommand: String, params: [String: String]) -> CommandExecutionResult {
        execute(command: rawCommand)
    }
}

extension DaemonManager: DaemonManaging {
    public func install() throws {
        try install(sourceBinaryPath: nil)
    }
}

extension SentinelAppManager: SentinelAppManaging {
    public func install() throws {
        try install(sourceAppPath: nil)
    }
}
extension UdsDaemonControlClient: DaemonControlClienting {
    public func grantCreate(name: String, commands: [String], ttlMs: Int64) throws -> DaemonControlResponse {
        try grantCreate(name: name, commands: commands, ttlMs: ttlMs, existingToken: nil)
    }

    public func workSessionStart(leaseMinutes: Int?) throws -> DaemonControlResponse {
        try workSessionStart(leaseMinutes: leaseMinutes, params: nil)
    }

    public func workSessionStart(leaseMinutes: Int?, params: [String: String]?) throws -> DaemonControlResponse {
        let resolvedMinutes = leaseMinutes ?? LocalPolicyStore().load().defaultLeaseMinutes
        return try workSessionStart(leaseMinutes: resolvedMinutes, params: params)
    }
}
extension MacOSCommandGateway: LocalCommandExecuting {}

public struct CLIResult: Equatable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String

    public init(exitCode: Int32, stdout: String = "", stderr: String = "") {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }
}

public final class CicadaCLI {
    private let configStore: ConfigStore
    private let daemonManager: any DaemonManaging
    private let sentinelAppManager: any SentinelAppManaging
    private let sleepHoldManager: any SleepHoldManaging
    private let daemonControlClient: any DaemonControlClienting
    private let commandExecutor: any LocalCommandExecuting
    private let notifier: any NotifierSending
    private let nativeCapabilities: () -> [String: Any]
    private let runtimeSnapshotLoader: () -> [String: Any]?

    public convenience init() {
        self.init(
            configStore: ConfigStore(),
            daemonManager: DaemonManager(),
            sentinelAppManager: SentinelAppManager(),
            sleepHoldManager: SleepHoldServiceManager(),
            daemonControlClient: UdsDaemonControlClient(),
            commandExecutor: MacOSCommandGateway(),
            notifier: UdsNotifier(autoStart: false),
            nativeCapabilities: { NativeCapabilityReporter().snapshot().dictionary() },
            runtimeSnapshotLoader: Self.loadDaemonRuntimeSnapshot
        )
    }

    public init(
        configStore: ConfigStore,
        daemonManager: any DaemonManaging,
        sentinelAppManager: any SentinelAppManaging,
        sleepHoldManager: any SleepHoldManaging,
        daemonControlClient: any DaemonControlClienting,
        commandExecutor: any LocalCommandExecuting,
        notifier: any NotifierSending = UdsNotifier(),
        nativeCapabilities: @escaping () -> [String: Any],
        runtimeSnapshotLoader: @escaping () -> [String: Any]?
    ) {
        self.configStore = configStore
        self.daemonManager = daemonManager
        self.sentinelAppManager = sentinelAppManager
        self.sleepHoldManager = sleepHoldManager
        self.daemonControlClient = daemonControlClient
        self.commandExecutor = commandExecutor
        self.notifier = notifier
        self.nativeCapabilities = nativeCapabilities
        self.runtimeSnapshotLoader = runtimeSnapshotLoader
    }

    public func run(arguments: [String]) -> CLIResult {
        switch CLICommandRouter.route(arguments: arguments) {
        case let .setup(args):
            return handleSetup(args)
        case .start:
            return handleStart()
        case .stop:
            return handleStop()
        case .restart:
            return handleRestart()
        case let .status(args):
            return handleStatus(args)
        case let .grant(args):
            return handleGrant(args)
        case let .run(args):
            return handleRun(args)
        case let .advanced(args):
            return handleAdvanced(args)
        case .help:
            return .success(usageText)
        case let .unknown(command):
            return .failure("未知命令: \(command)\n\n\(usageText)")
        }
    }

    private var usageText: String {
        """
        Cicada CLI

        Typical flow:
          cicada setup --relay-url https://relay.example.com
          cicada start
          cicada grant create
          cicada status
          cicada run ping

        Commands:
          cicada setup [--relay-url <url>]
          cicada start
          cicada stop
          cicada restart
          cicada status [--json]
          cicada grant create|list|revoke
          cicada run <command> [key=value ...]

        Troubleshooting:
          cicada advanced --help
        """
    }

    private var advancedUsageText: String {
        """
        Cicada advanced commands

        Commands:
          cicada advanced config get|set|validate|path
          cicada advanced daemon install|start|stop|restart|status|uninstall|logs
          cicada advanced sleep install|uninstall|status|ping|create|extend|terminate
          cicada advanced doctor --json
        """
    }

    private func handleSetup(_ args: [String]) -> CLIResult {
        let relayURL: String?
        let enrollmentCode: String?
        do {
            relayURL = try CLIArgumentParser.optionalValue(args, flag: "--relay-url")
            enrollmentCode = try CLIArgumentParser.optionalValue(args, flag: "--enrollment-code")
        } catch {
            return .failure(String(describing: error))
        }

        if let unknown = CLIArgumentParser.firstUnknownFlag(args, allowed: ["--relay-url", "--enrollment-code"]) {
            return .failure("未知参数: \(unknown)")
        }

        do {
            let config = configStore.exists() ? try configStore.load() : CicadaConfig.defaultConfig()
            var updated = config
            if let relayURL {
                updated.relayURL = relayURL.trimmingCharacters(in: .whitespacesAndNewlines)
                updated.autoConnect = !updated.isPlaceholderRelayURL
            }
            let trimmedEnrollment = enrollmentCode?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let explicitCode = trimmedEnrollment {
                guard !explicitCode.isEmpty else {
                    return .failure("--enrollment-code 不能为空")
                }
                guard !updated.isPlaceholderRelayURL else {
                    return .failure("提供 --enrollment-code 时需要先配置有效的 --relay-url")
                }
            }
            try configStore.save(updated)

            let reloadCode = trimmedEnrollment ?? ProcessInfo.processInfo.environment["CICADA_ENROLLMENT_CODE"]
            if !updated.isPlaceholderRelayURL {
                if let explicitCode = trimmedEnrollment {
                    do {
                        let resp = try daemonControlClient.relayConfigReload(enrollmentCode: explicitCode)
                        if !resp.ok {
                            return .failure("配置已保存，但后台服务重载注册码失败: \(resp.error ?? "unknown error")")
                        }
                    } catch {
                        return .failure("配置已保存，但后台服务未运行（一次性注册码不落盘）。请先运行 cicada start，再执行 cicada setup --enrollment-code <code>")
                    }
                } else {
                    _ = try? daemonControlClient.relayConfigReload(enrollmentCode: reloadCode)
                }
            }

            var lines = [
                "Cicada 已准备好配置。",
                "Config: \(configStore.configPath())",
                "Device ID: \(updated.deviceId)",
                "Relay URL: \(updated.relayURL)",
            ]
            if updated.isPlaceholderRelayURL {
                lines.append("下一步: cicada setup --relay-url <url>")
            } else {
                lines.append("下一步: cicada start")
            }
            return .success(lines.joined(separator: "\n"))
        } catch {
            return .failure("setup 失败: \(error)")
        }
    }

    private func handleStart() -> CLIResult {
        do {
            _ = try configStore.initializeLocalDefaultIfNeeded()
        } catch {
            return .failure("初始化默认配置失败: \(error)")
        }

        do {
            let daemonStatus = daemonManager.status()
            if !daemonStatus.installed {
                try daemonManager.install()
            }
            try daemonManager.start()

            let sentinelStatus = sentinelAppManager.status()
            if !sentinelStatus.installed {
                try sentinelAppManager.install()
            }
            try sentinelAppManager.start()

            return .success("Cicada 已启动。\n下一步: cicada grant create")
        } catch {
            return .failure("start 失败: \(error)")
        }
    }

    private func handleStop() -> CLIResult {
        stopSentinelBeforeDaemon()
        daemonManager.stop()
        return .success("Cicada 已停止。")
    }

    private func handleRestart() -> CLIResult {
        stopSentinelBeforeDaemon()
        daemonManager.stop()
        return handleStart()
    }

    private func stopSentinelBeforeDaemon() {
        _ = try? daemonControlClient.sentryStop()
        _ = try? daemonControlClient.powerAssertionStop()
        sentinelAppManager.stop()
    }

    private func handleStatus(_ args: [String]) -> CLIResult {
        if let invalid = args.first(where: { $0 != "--json" }) {
            return .failure("未知参数: \(invalid)\n用法: cicada status [--json]")
        }
        let json = args.contains("--json")
        let report = statusReport()
        if json {
            return .success(CLIOutputFormatter.json(report))
        }

        let health = report["health"] as? String ?? "unknown"
        let config = report["config"] as? [String: Any] ?? [:]
        let daemon = report["daemon"] as? [String: Any] ?? [:]
        let sentinel = report["sentinel"] as? [String: Any] ?? [:]
        let sleepHold = report["sleepHold"] as? [String: Any] ?? [:]
        let runtime = report["runtime"] as? [String: Any] ?? [:]
        let native = report["nativeCapabilities"] as? [String: Any] ?? [:]
        var lines = [
            "Cicada: \(health)",
            "Config: \(boolText(config["valid"] as? Bool)) \(config["path"] as? String ?? "")",
            "Daemon: \(runningText(daemon))",
            "Sentinel: \(runningText(sentinel))",
            "SleepHold: \(runningText(sleepHold)) \(sleepHold["powerStatus"] as? String ?? "unknown")",
            "Runtime: \(runtime["connectionState"] as? String ?? "unknown")",
            "Accessibility: \(boolText(native["accessibilityTrusted"] as? Bool))",
            "No-sleep: \(boolText(native["noSleepAssertionActive"] as? Bool))",
        ]
        if let lastError = runtime["lastError"] as? String, !lastError.isEmpty {
            lines.append("Last error: \(lastError)")
        }
        if health == "needs_setup" {
            lines.append("下一步: cicada setup --relay-url <url>")
        } else if health == "stopped" {
            lines.append("下一步: cicada start")
        }
        return .success(lines.joined(separator: "\n"))
    }

    private func handleGrant(_ args: [String]) -> CLIResult {
        guard let action = args.first else {
            return .failure("用法: cicada grant create|list|revoke")
        }

        switch action {
        case "create":
            return handleGrantCreate(Array(args.dropFirst()))
        case "list":
            return handleGrantList()
        case "revoke":
            guard args.count >= 2 else {
                return .failure("用法: cicada grant revoke <id>")
            }
            return handleGrantRevoke(args[1])
        default:
            return .failure("用法: cicada grant create|list|revoke")
        }
    }

    private func handleGrantCreate(_ args: [String]) -> CLIResult {
        guard daemonManager.status().running else {
            return .failure("daemon 未运行。请先运行: cicada start")
        }

        let parsed: GrantCreateArguments
        do {
            parsed = try CLIArgumentParser.grantCreate(args)
        } catch {
            return .failure(String(describing: error))
        }

        let resolvedToken = parsed.existingToken ?? ProcessInfo.processInfo.environment["CICADA_CLIENT_TOKEN"]
        do {
            let response = try daemonControlClient.grantCreate(
                name: parsed.name,
                commands: parsed.commands,
                ttlMs: parsed.ttlMs,
                existingToken: resolvedToken
            )
            guard response.ok, let token = response.clientToken, let grant = response.clientGrant else {
                return .failure(response.error ?? "grant create 失败")
            }
            return .success(grantCreateText(token: token, grant: grant))
        } catch {
            return .failure("daemon 未运行或控制通道不可用。请先运行: cicada start")
        }
    }

    private func handleGrantList() -> CLIResult {
        do {
            let response = try daemonControlClient.grantList()
            guard response.ok else {
                return .failure(response.error ?? "grant list 失败")
            }
            let grants = response.clientGrants ?? []
            if grants.isEmpty {
                return .success("没有已签发的客户端访问令牌。")
            }
            let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
            return .success(grants.map { grant in
                let status: String
                if grant.revokedAt != nil {
                    status = "[revoked]"
                } else if grant.expiresAt <= nowMs {
                    status = "[expired]"
                } else {
                    status = "[active]"
                }
                return "\(grant.grantId)  \(status)  \(grant.name)  \(grant.tokenPreview)  \(grant.allowedCommands.joined(separator: ","))"
            }.joined(separator: "\n"))
        } catch {
            return .failure("daemon 未运行或控制通道不可用。请先运行: cicada start")
        }
    }

    private func handleGrantRevoke(_ grantId: String) -> CLIResult {
        do {
            let response = try daemonControlClient.grantRevoke(grantId: grantId)
            guard response.ok else {
                return .failure(response.error ?? "grant revoke 失败")
            }
            return .success("客户端访问令牌已撤销: \(grantId)")
        } catch {
            return .failure("daemon 未运行或控制通道不可用。请先运行: cicada start")
        }
    }

    private func handleRun(_ args: [String]) -> CLIResult {
        guard let command = args.first else {
            return .failure("用法: cicada run <command> [key=value ...]")
        }
        let paramArgs = Array(args.dropFirst())
        if let malformed = paramArgs.first(where: { !$0.contains("=") || $0.hasPrefix("=") }) {
            return .failure("参数格式错误: \(malformed)（请使用 key=value 形式，例如 lease_minutes=60）")
        }
        let params = Self.parseRunParams(paramArgs)

        if command == RemoteCommand.workSessionStart.rawValue || command == RemoteCommand.workSessionStop.rawValue {
            do {
                let response: DaemonControlResponse
                if command == RemoteCommand.workSessionStart.rawValue {
                    let leaseMinutes = params["lease_minutes"].flatMap { Int($0) }
                    response = try daemonControlClient.workSessionStart(leaseMinutes: leaseMinutes, params: params.isEmpty ? nil : params)
                } else {
                    response = try daemonControlClient.workSessionStop(params: params.isEmpty ? nil : params)
                }
                let result = response.commandResult ?? CommandExecutionResult(
                    success: response.ok,
                    message: response.error ?? (response.ok ? "daemon 操作成功" : "daemon 操作失败")
                )
                return cliResult(from: result)
            } catch {
                return .failure("daemon 未运行或控制通道不可用，无法持久执行 \(command)。请先运行: cicada start")
            }
        }

        if let sentryCommand = RemoteCommand(rawValue: command), sentryCommand.isSentryCommand {
            do {
                let response = try daemonControlResponse(for: sentryCommand)
                let result = response.commandResult ?? CommandExecutionResult(
                    success: response.ok,
                    message: response.error ?? (response.ok ? "Sentinel 操作成功" : "Sentinel 操作失败")
                )
                return cliResult(from: result)
            } catch {
                return .failure("daemon 未运行或控制通道不可用，无法执行 \(command)。请先运行: cicada start")
            }
        }

        let result: CommandExecutionResult
        if command == RemoteCommand.status.rawValue {
            var base = commandExecutor.execute(command: command, params: params)
            // 优先从正在运行的 cicada-agent 读取真实防休眠与工作会话倒计时，避免返回 CLI 短命进程内的空状态。
            if let wsResp = try? daemonControlClient.workSessionStatus(), wsResp.ok {
                var merged = base.data ?? [:]
                let protectionKey = MacHardwareProfile.current.isDesktop ? "no_sleep_active" : "sleep_hold_active"
                if let active = wsResp.commandResult?.data?["lid_guard_active"] ?? wsResp.commandResult?.data?[protectionKey] {
                    merged["lid_guard_active"] = active
                }
                if let continuous = wsResp.commandResult?.data?["continuous"] {
                    merged["continuous"] = continuous
                }
                if let sessionId = wsResp.commandResult?.data?["work_session_id"] {
                    merged["work_session_id"] = sessionId
                }
                if let leaseMins = wsResp.commandResult?.data?["lease_minutes"] {
                    merged["lease_minutes"] = leaseMins
                }
                if let rem = wsResp.workSessionRemainingSeconds {
                    merged["lease_remaining_sec"] = String(max(0, rem))
                }
                base = CommandExecutionResult(success: base.success, message: base.message, data: merged)
            }
            result = base
        } else {
            result = commandExecutor.execute(command: command, params: params)
        }
        if let config = try? configStore.load(), config.showNotifications {
            let level: NotificationLevel = result.success ? .success : .error
            _ = notifier.notifyQuick(
                source: "cli",
                level: level,
                title: NotificationTitles.command(command),
                message: result.message,
                durationMs: 2500
            )
        }
        return cliResult(from: result)
    }

    static func parseRunParams(_ args: [String]) -> [String: String] {
        var params: [String: String] = [:]
        for arg in args {
            guard let separator = arg.firstIndex(of: "=") else { continue }
            let key = String(arg[..<separator]).trimmingCharacters(in: .whitespaces)
            let value = String(arg[arg.index(after: separator)...])
            if !key.isEmpty {
                params[key] = value
            }
        }
        return params
    }

    private func daemonControlResponse(for command: RemoteCommand) throws -> DaemonControlResponse {
        switch command {
        case .sentryStart:
            return try daemonControlClient.sentryStart()
        case .sentryStop:
            return try daemonControlClient.sentryStop()
        case .sentryStatus:
            return try daemonControlClient.sentryStatus()
        case .sentryUnlock:
            return try daemonControlClient.sentryUnlock()
        default:
            return try daemonControlClient.sentryStatus()
        }
    }

    private func handleAdvanced(_ args: [String]) -> CLIResult {
        guard let action = args.first else {
            return .success(advancedUsageText)
        }
        if action == "--help" || action == "-h" || action == "help" {
            return .success(advancedUsageText)
        }
        let subArgs = Array(args.dropFirst())
        switch action {
        case "config":
            return handleConfig(subArgs)
        case "daemon":
            return handleDaemon(subArgs)
        case "sleep":
            return handleSleep(subArgs)
        case "doctor":
            guard subArgs.isEmpty || subArgs == ["--json"] else {
                return .failure("用法: cicada advanced doctor --json")
            }
            return .success(CLIOutputFormatter.json(statusReport()))
        default:
            return .failure("未知 advanced 命令: \(action)\n\n\(advancedUsageText)")
        }
    }

    private func handleConfig(_ args: [String]) -> CLIResult {
        guard let action = args.first else {
            return .failure("用法: cicada advanced config get|set|validate|path")
        }
        do {
            switch action {
            case "get":
                let config = try configStore.load()
                if args.count >= 2 {
                    return .success(try configStore.getValue(key: args[1]))
                }
                return .success(CLIOutputFormatter.json(effectiveConfig(config)))
            case "set":
                guard args.count >= 3 else {
                    return .failure("用法: cicada advanced config set <key> <value>")
                }
                try configStore.set(key: args[1], value: args[2])
                _ = try? daemonControlClient.relayConfigReload(enrollmentCode: nil)
                return .success("配置已更新: \(args[1])")
            case "validate":
                _ = try configStore.load()
                return .success("配置校验通过")
            case "path":
                return .success(configStore.configPath())
            default:
                return .failure("用法: cicada advanced config get|set|validate|path")
            }
        } catch {
            return .failure("config 操作失败: \(error)")
        }
    }

    private func handleDaemon(_ args: [String]) -> CLIResult {
        guard let action = args.first else {
            return .failure("用法: cicada advanced daemon install|start|stop|restart|status|uninstall|logs")
        }
        do {
            switch action {
            case "install":
                try daemonManager.install()
                return .success("daemon 已安装并启动")
            case "start":
                try daemonManager.start()
                return .success("daemon 已启动")
            case "stop":
                daemonManager.stop()
                return .success("daemon 已停止")
            case "restart":
                try daemonManager.restart()
                return .success("daemon 已重启")
            case "status":
                return .success(CLIOutputFormatter.json(daemonObject(daemonManager.status())))
            case "uninstall":
                daemonManager.uninstall()
                return .success("daemon 已卸载")
            case "logs":
                return .success(daemonManager.logPaths().joined(separator: "\n"))
            default:
                return .failure("用法: cicada advanced daemon install|start|stop|restart|status|uninstall|logs")
            }
        } catch {
            return .failure("daemon 操作失败: \(error)")
        }
    }

    private func handleSleep(_ args: [String]) -> CLIResult {
        guard let action = args.first else {
            return .failure("用法: cicada advanced sleep install|uninstall|status|ping|create|extend|terminate")
        }
        do {
            switch action {
            case "install":
                try sleepHoldManager.install()
                return .success("SleepHold service 已安装并启动")
            case "uninstall":
                sleepHoldManager.uninstall()
                return .success("SleepHold service 已卸载")
            case "status":
                return .success(CLIOutputFormatter.json(sleepHoldObject(sleepHoldManager.status())))
            case "ping":
                let response = try sleepHoldManager.ping()
                guard response.ok else {
                    return .failure(response.error ?? "SleepHold ping 失败")
                }
                return .success(response.message ?? "pong")
            case "create":
                return sleepResponseResult(try sleepHoldManager.createSession())
            case "extend":
                guard args.count >= 2 else {
                    return .failure("用法: cicada advanced sleep extend <sessionId>")
                }
                return sleepResponseResult(try sleepHoldManager.extendSession(args[1]))
            case "terminate":
                guard args.count >= 2 else {
                    return .failure("用法: cicada advanced sleep terminate <sessionId>")
                }
                return sleepResponseResult(try sleepHoldManager.terminateSession(args[1]))
            default:
                return .failure("用法: cicada advanced sleep install|uninstall|status|ping|create|extend|terminate")
            }
        } catch {
            return .failure("SleepHold 操作失败: \(error)")
        }
    }

    private final class ProbeResultBox<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var value: T

        init(_ initial: T) {
            self.value = initial
        }

        func set(_ newValue: T) {
            lock.lock()
            value = newValue
            lock.unlock()
        }

        func get() -> T {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
    }

    private func statusReport() -> [String: Any] {
        let group = DispatchGroup()
        let probeQueue = DispatchQueue.global(qos: .userInitiated)

        let daemonBox = ProbeResultBox<DaemonStatus?>(nil)
        let workSessionBox = ProbeResultBox<DaemonControlResponse?>(nil)
        let sentinelBox = ProbeResultBox<SentinelAppStatus?>(nil)
        let sleepHoldBox = ProbeResultBox<SleepHoldServiceStatus?>(nil)

        group.enter()
        probeQueue.async {
            let status = self.daemonManager.status()
            daemonBox.set(status)
            if status.running {
                workSessionBox.set(try? self.daemonControlClient.workSessionStatus())
            }
            group.leave()
        }

        group.enter()
        probeQueue.async {
            sentinelBox.set(self.sentinelAppManager.status())
            group.leave()
        }

        group.enter()
        probeQueue.async {
            sleepHoldBox.set(self.sleepHoldManager.status())
            group.leave()
        }

        let configExists = configStore.exists()
        let loadedConfig = try? configStore.load()
        let runtimeSnapshot = runtimeSnapshotLoader()
        var native = nativeCapabilities()

        group.wait()

        let daemonStatus = daemonBox.get()!
        let sentinelStatus = sentinelBox.get()!
        let sleepHoldStatus = sleepHoldBox.get()!

        if let daemonNative = runtimeSnapshot?["nativeCapabilities"] as? [String: Any] {
            native["daemonSnapshot"] = daemonNative
            if daemonStatus.running, let daemonNoSleep = daemonNative["noSleepAssertionActive"] as? Bool {
                native["noSleepAssertionActive"] = daemonNoSleep
            }
        }
        if daemonStatus.running,
           let wsResp = workSessionBox.get(),
           wsResp.ok,
           let data = wsResp.commandResult?.data
        {
            if let noSleep = data["no_sleep_active"] {
                native["noSleepAssertionActive"] = (noSleep == "true")
            }
            if let sleepHoldActive = data["sleep_hold_active"] {
                native["sleepHoldActive"] = (sleepHoldActive == "true")
            }
        }

        let configValid = configExists && loadedConfig != nil
        let health: String = {
            if !configValid { return "needs_setup" }
            if !daemonStatus.running { return "stopped" }
            if !sentinelStatus.running { return "degraded" }
            return "ready"
        }()

        var runtime: [String: Any] = [
            "mode": daemonStatus.running ? (loadedConfig?.autoConnect == true ? "connected" : "idle") : "local_only",
            "connectionState": daemonStatus.running ? (loadedConfig?.autoConnect == true ? "connecting" : "idle") : "stopped",
            "effectiveConfig": effectiveConfig(loadedConfig),
        ]
        if daemonStatus.running, let runtimeSnapshot {
            for key in ["mode", "connectionState", "updatedAt", "lastError", "lastHttpStatus", "lastRttMs", "publicKeyFingerprint"] {
                if let value = runtimeSnapshot[key] {
                    runtime[key] = value
                }
            }
        }

        return [
            "health": health,
            "config": [
                "path": configStore.configPath(),
                "exists": configExists,
                "valid": configValid,
            ],
            "daemon": daemonObject(daemonStatus),
            "sentinel": sentinelObject(sentinelStatus),
            "sleepHold": sleepHoldObject(sleepHoldStatus),
            "runtime": runtime,
            "nativeCapabilities": native,
        ]
    }

    private func grantCreateText(token: String, grant: ClientGrant) -> String {
        let loaded = try? configStore.load()
        let isPlaceholder = loaded?.isPlaceholderRelayURL ?? true
        let relayURL = (isPlaceholder ? "https://<your-relay-domain>" : (loaded?.relayURL ?? "https://<your-relay-domain>"))
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let relayNote = isPlaceholder ? "\n  (尚未配置 Relay，请先运行 cicada setup --relay-url <url>)" : ""
        return """
        Capability token:
        \(token)

        Grant:
          id: \(grant.grantId)
          commands: \(grant.allowedCommands.joined(separator: ","))
          token preview: \(grant.tokenPreview)

        Unified Control API:
          URL: \(relayURL)/v1/control/command\(relayNote)
          Method: POST
          Header: Authorization: Bearer \(token)
          Header: Content-Type: application/json
          Body: {"device_id":"\(grant.deviceId)","command":"ping","request_id":"cli-ping"}
        """
    }

    private func cliResult(from result: CommandExecutionResult) -> CLIResult {
        let body: [String: Any]
        if let data = result.data {
            body = ["success": result.success, "message": result.message, "data": data]
        } else {
            body = ["success": result.success, "message": result.message]
        }
        return CLIResult(exitCode: result.success ? 0 : 1, stdout: CLIOutputFormatter.json(body))
    }

    private func effectiveConfig(_ config: CicadaConfig?) -> [String: Any] {
        guard let config else { return [:] }
        return [
            "relayURL": config.relayURL,
            "deviceId": config.deviceId,
            "autoConnect": config.autoConnect,
            "showNotifications": config.showNotifications,
            "enableAutoReconnect": config.enableAutoReconnect,
            "reconnectInterval": config.reconnectInterval,
            "heartbeatInterval": config.heartbeatInterval,
            "connectionTimeout": config.connectionTimeout,
        ]
    }

    private func daemonObject(_ status: DaemonStatus) -> [String: Any] {
        [
            "installed": status.installed,
            "running": status.running,
            "plistPath": status.plistPath,
            "binaryPath": status.binaryPath,
        ]
    }

    private func sentinelObject(_ status: SentinelAppStatus) -> [String: Any] {
        [
            "installed": status.installed,
            "running": status.running,
            "plistPath": status.plistPath,
            "appPath": status.appPath,
            "socketPath": status.socketPath,
            "notifierSocketPath": status.notifierSocketPath,
            "notifierSocketReady": status.notifierSocketReady,
            "controlSocketPath": status.sentinelSocketPath,
            "controlSocketReady": status.sentinelSocketReady,
        ]
    }

    private func sleepHoldObject(_ status: SleepHoldServiceStatus) -> [String: Any] {
        status.dictionary()
    }

    private func sleepResponseResult(_ response: SleepHoldControlResponse) -> CLIResult {
        guard response.ok else {
            return .failure(response.error ?? "SleepHold 操作失败")
        }
        return .success(CLIOutputFormatter.json(sleepResponseObject(response)))
    }

    private func sleepResponseObject(_ response: SleepHoldControlResponse) -> [String: Any] {
        var object: [String: Any] = ["ok": response.ok]
        if let message = response.message { object["message"] = message }
        if let sessionId = response.sessionId { object["sessionId"] = sessionId }
        if let status = response.status { object["status"] = status.rawValue }
        if let activeSessions = response.activeSessions { object["activeSessions"] = activeSessions }
        return object
    }

    private func boolText(_ value: Bool?) -> String {
        value == true ? "yes" : "no"
    }

    private func runningText(_ object: [String: Any]) -> String {
        if object["running"] as? Bool == true { return "running" }
        guard object["installed"] as? Bool == true else { return "not installed" }
        return "stopped"
    }

    private static func loadDaemonRuntimeSnapshot() -> [String: Any]? {
        guard FileManager.default.fileExists(atPath: RuntimePaths.daemonStatePath),
              let data = try? Data(contentsOf: URL(fileURLWithPath: RuntimePaths.daemonStatePath)),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return object
    }
}

private extension CLIResult {
    static func success(_ stdout: String) -> CLIResult {
        CLIResult(exitCode: 0, stdout: stdout)
    }

    static func failure(_ stderr: String) -> CLIResult {
        CLIResult(exitCode: 1, stderr: stderr)
    }
}
