import Foundation
import CicadaCore
import CicadaIPC

public final class MacOSCommandGateway {
    public static let defaultPassiveSentinelTimeoutMs = 250
    public static let defaultPassiveCircuitBreakerCooldown: TimeInterval = 5.0
    private static let passiveTimeoutSlowThreshold: TimeInterval = 0.15
    private static let maxPendingLockConfirmNotifications = 8

    private let lockController: any NativeLockControlling
    private let powerController: any NativePowerControlling
    private let displayController: any NativeDisplayControlling
    private let sleepHoldLeaseController: any SleepHoldLeasing
    private let sentinelControlClient: any SentinelControlClienting
    private let passiveSentinelClient: any SentinelControlClienting
    private let passiveStatusClient: any SentinelControlClienting
    private let localPolicyStore: LocalPolicyStore
    public let workSessionManager: WorkSessionManager
    private let holdLock = NSLock()
    /// 按持有人隔离的独立电源防休眠租约集合（如 `"manual"` 与 `"sentry"`），避免离席守护解锁时误关用户的手动防合盖/常亮。
    private var activePowerHoldOwners: Set<String> = []
    /// 被动 Sentinel 查询熔断状态（防 UI 卡死拖垮 `status` 轮询与锁屏确认）。
    private let passiveCircuitLock = NSLock()
    private var passiveCircuitOpenUntil: TimeInterval?
    private let passiveCircuitBreakerCooldown: TimeInterval
    private let monotonicClock: () -> TimeInterval
    private let passiveNotifyQueue = DispatchQueue(
        label: "com.cicada.agent.gateway.sentinel-notify",
        qos: .utility
    )
    private var pendingLockConfirmCount = 0

    public convenience init(
        sentinelSocketPath: String = RuntimePaths.sentinelSocketPath,
        autoStartSentinel: Bool = true,
        localPolicyStore: LocalPolicyStore = LocalPolicyStore()
    ) {
        self.init(
            lockController: NativeLockController(),
            powerController: NativePowerController(),
            displayController: NativeDisplayController(),
            sleepHoldLeaseController: SleepHoldLeaseController(),
            sentinelControlClient: UdsSentinelControlClient(socketPath: sentinelSocketPath, autoStart: autoStartSentinel),
            passiveSentinelClient: UdsSentinelControlClient(socketPath: sentinelSocketPath, autoStart: false),
            passiveStatusClient: UdsSentinelControlClient(
                socketPath: sentinelSocketPath,
                timeoutMs: Self.defaultPassiveSentinelTimeoutMs,
                autoStart: false
            ),
            localPolicyStore: localPolicyStore,
            workSessionManager: WorkSessionManager()
        )
    }

    init(
        lockController: any NativeLockControlling,
        powerController: any NativePowerControlling,
        displayController: any NativeDisplayControlling,
        sleepHoldLeaseController: any SleepHoldLeasing,
        sentinelControlClient: any SentinelControlClienting = UdsSentinelControlClient(),
        passiveSentinelClient: (any SentinelControlClienting)? = nil,
        passiveStatusClient: (any SentinelControlClienting)? = nil,
        localPolicyStore: LocalPolicyStore = LocalPolicyStore(),
        workSessionManager: WorkSessionManager = WorkSessionManager(),
        passiveCircuitBreakerCooldown: TimeInterval = MacOSCommandGateway.defaultPassiveCircuitBreakerCooldown,
        monotonicClock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.lockController = lockController
        self.powerController = powerController
        self.displayController = displayController
        self.sleepHoldLeaseController = sleepHoldLeaseController
        self.sentinelControlClient = sentinelControlClient
        let resolvedPassive = passiveSentinelClient ?? sentinelControlClient
        self.passiveSentinelClient = resolvedPassive
        self.passiveStatusClient = passiveStatusClient ?? resolvedPassive
        self.localPolicyStore = localPolicyStore
        self.workSessionManager = workSessionManager
        self.passiveCircuitBreakerCooldown = passiveCircuitBreakerCooldown
        self.monotonicClock = monotonicClock
    }

    public func execute(command rawCommand: String) -> CommandExecutionResult {
        execute(command: rawCommand, params: [:])
    }

    /// 手机配对获得完整控制权。旧授权和单独签发的自动化凭据仍按原范围执行联动操作。
    public static func authorizedParameters(
        command: String, params: [String: String], authorization: ClientGrantAuthorization
    ) -> [String: String]? {
        guard authorization.allowed else { return nil }
        let commands = authorization.allowedCommands
        switch RemoteCommand(rawValue: command) {
        case .sleepDisplays:
            return [
                "lock": String(commands.contains(RemoteCommand.lock.rawValue)),
                "sentry_start": String(commands.contains(RemoteCommand.sentryStart.rawValue)),
            ]
        case .workSessionStart:
            if boolParam(params, key: "privacy_shield") == true,
               !commands.contains(RemoteCommand.privacyShieldEnable.rawValue) { return nil }
            if boolParam(params, key: "auto_lock") == true,
               !commands.contains(RemoteCommand.lock.rawValue) { return nil }
        case .workSessionStop where boolParam(params, key: "disable_privacy_shield") == true:
            guard commands.contains(RemoteCommand.privacyShieldDisable.rawValue) else { return nil }
        default:
            break
        }
        return params
    }

    public func execute(command rawCommand: String, params: [String: Any]) -> CommandExecutionResult {
        guard let command = RemoteCommand(rawValue: rawCommand) else {
            return CommandExecutionResult(success: false, message: "未知命令: \(rawCommand)")
        }

        switch command {
        case .lock:
            return lockScreen()
        case .ping:
            return CommandExecutionResult(success: true, message: "pong")
        case .sleepDisplays:
            return sleepDisplays(
                lockScreen: Self.boolParam(params, key: "lock") ?? true,
                armSentry: Self.boolParam(params, key: "sentry_start") ?? true
            )
        case .wake:
            return wakeDisplays()
        case .status:
            return systemStatus()
        case .sentryStart:
            return executeSentinelAction(.start)
        case .sentryStop:
            return executeSentinelAction(.stop)
        case .sentryStatus:
            return executeSentinelAction(.status)
        case .sentryUnlock:
            return executeSentinelAction(.unlock)
        case .workSessionStart:
            return startWorkSession(params: params)
        case .workSessionStop:
            return stopWorkSession(params: params)
        case .privacyShieldEnable:
            return enablePrivacyShield(params: params)
        case .privacyShieldDisable:
            return disablePrivacyShield()
        }
    }

    public static func lockCurrentSession() -> CommandExecutionResult {
        lockScreen(using: NativeLockController())
    }

    private static func lockScreen(using controller: any NativeLockControlling) -> CommandExecutionResult {
        switch controller.lockScreen() {
        case .success:
            return CommandExecutionResult(success: true, message: "屏幕已锁定")
        case let .failure(error):
            return CommandExecutionResult(success: false, message: error.message)
        }
    }

    private func lockScreen() -> CommandExecutionResult {
        let result = Self.lockScreen(using: lockController)
        if result.success {
            // 未运行 Cicada.app 时没有幕帘可撤；异步通知宿主避免锁屏指令被 UI 阻塞。
            dispatchSystemLockConfirmedAsync()
        }
        return result
    }

    private func dispatchSystemLockConfirmedAsync() {
        let shouldEnqueue: Bool = passiveCircuitLock.withLock {
            if let openUntil = passiveCircuitOpenUntil, monotonicClock() < openUntil {
                return false
            }
            if pendingLockConfirmCount >= Self.maxPendingLockConfirmNotifications {
                return false
            }
            pendingLockConfirmCount += 1
            return true
        }
        guard shouldEnqueue else { return }

        let client = passiveStatusClient
        passiveNotifyQueue.async { [weak self] in
            defer {
                self?.passiveCircuitLock.withLock {
                    guard let self else { return }
                    self.pendingLockConfirmCount = max(0, self.pendingLockConfirmCount - 1)
                }
            }
            guard let self else { return }
            if self.isPassiveCircuitOpen() {
                return
            }
            let started = self.monotonicClock()
            do {
                _ = try client.request(SentinelControlRequest(action: .systemLockConfirmed))
                self.resetPassiveCircuitBreaker()
            } catch {
                let elapsed = max(0, self.monotonicClock() - started)
                if Self.isPassiveTimeoutError(error, elapsed: elapsed) {
                    self.recordPassiveCircuitTimeout()
                }
            }
        }
    }

    func flushPassiveNotificationsForTesting() {
        passiveNotifyQueue.sync {}
    }

    private func isPassiveCircuitOpen() -> Bool {
        passiveCircuitLock.withLock {
            guard let openUntil = passiveCircuitOpenUntil else { return false }
            if monotonicClock() < openUntil {
                return true
            }
            passiveCircuitOpenUntil = nil
            return false
        }
    }

    private func recordPassiveCircuitTimeout() {
        let cooldown = passiveCircuitBreakerCooldown
        guard cooldown > 0 else { return }
        passiveCircuitLock.withLock {
            passiveCircuitOpenUntil = monotonicClock() + cooldown
        }
    }

    private func resetPassiveCircuitBreaker() {
        passiveCircuitLock.withLock {
            passiveCircuitOpenUntil = nil
        }
    }

    private static func isPassiveTimeoutError(_ error: Error, elapsed: TimeInterval) -> Bool {
        if let daemonError = error as? DaemonControlError,
           case let .unavailable(message) = daemonError
        {
            let lower = message.lowercased()
            if lower.contains("timeout")
                || lower.contains("timed out")
                || lower.contains("temporarily unavailable")
            {
                return true
            }
        }
        if let posixError = error as? POSIXError {
            switch posixError.code {
            case .ETIMEDOUT, .EAGAIN:
                return true
            default:
                break
            }
        }
        if let urlError = error as? URLError, urlError.code == .timedOut {
            return true
        }
        return elapsed >= passiveTimeoutSlowThreshold
    }

    private func queryPassiveSentinelStatus(respectCircuitBreaker: Bool = true) -> SentinelControlResponse? {
        if respectCircuitBreaker, isPassiveCircuitOpen() {
            return nil
        }
        let started = monotonicClock()
        do {
            let response = try passiveStatusClient.request(SentinelControlRequest(action: .status))
            resetPassiveCircuitBreaker()
            return response
        } catch {
            let elapsed = max(0, monotonicClock() - started)
            if Self.isPassiveTimeoutError(error, elapsed: elapsed) {
                recordPassiveCircuitTimeout()
            }
            return nil
        }
    }

    private func sleepDisplays(lockScreen shouldLock: Bool, armSentry shouldArmSentry: Bool) -> CommandExecutionResult {
        var data: [String: String] = [:]
        if shouldLock {
            // 先确认进入系统锁屏并撤掉已有幕帘，避免唤醒后出现“先解系统锁、再解幕帘”的二次解锁。
            let lockResult = lockScreen()
            guard lockResult.success else {
                return CommandExecutionResult(success: false, message: "未熄屏：\(lockResult.message)")
            }
            data["away_mode"] = "system_lock"
            data["shield_active"] = "false"
        }

        var sentryArmed = false
        var sentryError: String?
        if shouldArmSentry {
            let sentryResult = executeSentinelAction(.start)
            if sentryResult.success {
                sentryArmed = true
                data["sentry_state"] = "running"
            } else {
                sentryError = sentryResult.message
                data["sentry_state"] = "idle"
                data["sentry_error"] = sentryResult.message
            }
        }

        switch displayController.sleepDisplays() {
        case .success:
            let message: String
            if shouldLock && shouldArmSentry {
                message = sentryArmed
                    ? "已锁屏、开启离席守护并熄灭屏幕"
                    : "已锁屏并熄灭屏幕（离席守护未开启：\(sentryError ?? "未知原因")）"
            } else if shouldLock {
                message = "已锁屏并熄灭屏幕"
            } else if shouldArmSentry {
                message = sentryArmed
                    ? "已开启离席守护并熄灭屏幕"
                    : "屏幕已熄灭（离席守护未开启：\(sentryError ?? "未知原因")）"
            } else {
                message = "屏幕已熄灭"
            }
            return CommandExecutionResult(
                success: true,
                message: message,
                data: data.isEmpty ? nil : data
            )
        case let .failure(error):
            return CommandExecutionResult(
                success: false,
                message: error.message,
                data: data.isEmpty ? nil : data
            )
        }
    }

    private func wakeDisplays() -> CommandExecutionResult {
        switch displayController.wakeDisplays() {
        case .success:
            return CommandExecutionResult(success: true, message: "显示器已唤醒")
        case let .failure(error):
            return CommandExecutionResult(success: false, message: error.message)
        }
    }

    /// 手动常开替换计时，离席守护的心跳单独持有保护。
    public func acquirePowerHold(holder: String = "manual") -> CommandExecutionResult {
        let normalizedHolder = holder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "manual" : holder
        let result = startNoSleepHold()
        if result.success {
            holdLock.withLock { _ = activePowerHoldOwners.insert(normalizedHolder) }
            if normalizedHolder == "manual", isSleepGuardActive {
                workSessionManager.stop()
            }
        }
        return result
    }

    private var isSleepGuardActive: Bool {
        sleepHoldLeaseController.isActive || (MacHardwareProfile.current.isDesktop && powerController.noSleepAssertionActive)
    }

    public var powerStatus: [String: String] {
        let active = isSleepGuardActive
        return [
            "lid_guard_active": String(active),
            "continuous": String(active && holdLock.withLock { activePowerHoldOwners.contains("manual") }),
        ]
    }

    /// 释放指定持有人的电源防休眠租约；仅当所有独立持有人均已释放且无限时工作会话时才恢复系统休眠。
    public func releasePowerHold(holder: String = "manual") -> CommandExecutionResult {
        let normalizedHolder = holder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "manual" : holder
        let remainingOwners: Set<String> = holdLock.withLock {
            activePowerHoldOwners.remove(normalizedHolder)
            return activePowerHoldOwners
        }
        if !remainingOwners.isEmpty || workSessionManager.currentSnapshot() != nil {
            return CommandExecutionResult(
                success: true,
                message: "独立电源断言已释放，仍有其他防休眠保护运行中",
                data: [
                    "no_sleep_state": powerController.noSleepAssertionActive ? "active" : "not_running",
                    "sleep_hold_state": sleepHoldLeaseController.isActive ? "active" : "not_running",
                ]
            )
        }
        return stopNoSleepHold()
    }

    /// 守护进程退出时立即清理所有工作会话与合盖防休眠租约，避免残留系统级 `SleepDisabled = true`。
    public func shutdown() {
        workSessionManager.stop()
        holdLock.withLock { activePowerHoldOwners.removeAll() }
        _ = stopNoSleepHold()
    }

    private func startNoSleepHold() -> CommandExecutionResult {
        switch powerController.startNoSleepAssertion() {
        case let .success(state):
            var data: [String: String] = ["no_sleep_state": state]
            switch sleepHoldLeaseController.start() {
            case let .success(leaseState):
                data["sleep_hold_state"] = leaseState.status
                if let sessionId = leaseState.sessionId {
                    data["sleep_hold_session_id"] = sessionId
                }
                let message = state == "already_running"
                    ? "原生防休眠已在运行，合盖不休眠保护已激活"
                    : "已开启原生防休眠与合盖不休眠保护"
                return CommandExecutionResult(success: true, message: message, data: data)
            case let .failure(error):
                data["sleep_hold_state"] = "unavailable"
                data["sleep_hold_error"] = error.message
                let message = state == "already_running"
                    ? "原生防休眠已在运行（合盖防休眠未激活：\(error.message)）"
                    : "已开启原生防休眠（合盖防休眠未激活：\(error.message)）"
                return CommandExecutionResult(success: true, message: message, data: data)
            }
        case let .failure(error):
            return CommandExecutionResult(success: false, message: error.message)
        }
    }

    private func stopNoSleepHold() -> CommandExecutionResult {
        let powerResult = powerController.stopNoSleepAssertion()
        let sleepHoldResult = sleepHoldLeaseController.stop()

        switch (powerResult, sleepHoldResult) {
        case let (.success(state), .success(leaseState)):
            var data: [String: String] = [
                "no_sleep_state": state,
                "sleep_hold_state": leaseState.status,
            ]
            if let sessionId = leaseState.sessionId {
                data["sleep_hold_session_id"] = sessionId
            }
            let message = (state == "not_running" && leaseState.status == "not_running")
                ? "原生防休眠未在运行"
                : "已恢复正常休眠"
            return CommandExecutionResult(success: true, message: message, data: data)
        case let (.success(state), .failure(error)):
            return CommandExecutionResult(
                success: false,
                message: "已释放原生防休眠，但合盖防休眠释放失败: \(error.message)",
                data: ["no_sleep_state": state, "sleep_hold_state": "error"]
            )
        case let (.failure(error), _):
            return CommandExecutionResult(success: false, message: error.message)
        }
    }

    private func systemStatus() -> CommandExecutionResult {
        let uptime = formatDuration(ProcessInfo.processInfo.systemUptime)
        let battery = batteryInfo()
        let message = "系统已运行 \(uptime)，电量 \(battery)"

        var data = powerStatus
        data["uptime"] = uptime
        data["battery"] = battery

        if let ws = workSessionManager.currentSnapshot() {
            data["work_session_id"] = ws.sessionId
            data["lease_minutes"] = String(ws.leaseMinutes)
            data["lease_remaining_sec"] = String(ws.remainingSeconds)
        } else {
            data["lease_remaining_sec"] = "0"
        }

        if let sentinelResp = queryPassiveSentinelStatus(),
           let snap = sentinelResp.status
        {
            let lowerState = snap.state.lowercased()
            let sentryState: String
            if lowerState.contains("alarm")
                || lowerState.contains("warning")
                || lowerState.contains("activity detected")
                || lowerState.contains("告警")
                || lowerState.contains("异常")
            {
                sentryState = "warning"
            } else if lowerState.contains("running") || lowerState.contains("monitor") || lowerState.contains("守护") || lowerState.contains("布防") {
                sentryState = "running"
            } else {
                sentryState = "idle"
            }
            data["sentry_state"] = sentryState
            if let shieldActive = snap.privacyShieldActive {
                data["shield_active"] = shieldActive ? "true" : "false"
            }
            if let theme = snap.privacyShieldTheme, !theme.isEmpty {
                data["shield_theme"] = theme
            }
        } else {
            data["sentry_state"] = "idle"
            data["shield_active"] = "false"
        }
        // 离席守护可在解锁时运行，也可能晚于 Touch ID 更新。只有系统会话能确认锁屏。
        if let locked = lockController.isScreenLocked {
            data["away_mode"] = locked ? "system_lock" : (data["shield_active"] == "true" ? "privacy_shield" : "awake")
        }

        return CommandExecutionResult(
            success: true,
            message: message,
            data: data
        )
    }

    private func startWorkSession(params: [String: Any]) -> CommandExecutionResult {
        let result: CommandExecutionResult
        if Self.boolParam(params, key: "continuous") == true {
            let hold = acquirePowerHold()
            guard hold.success else { return hold }
            guard isSleepGuardActive else {
                _ = releasePowerHold()
                return CommandExecutionResult(success: false, message: "请先在 Mac 上开启防合盖后台服务")
            }
            var data = powerStatus
            data["lease_remaining_sec"] = "0"
            data.merge(hold.data ?? [:]) { _, new in new }
            result = CommandExecutionResult(
                success: true,
                message: MacHardwareProfile.current.isDesktop ? "已持续开启防休眠" : "已持续开启防合盖",
                data: data
            )
        } else {
            result = startTimedWorkSession(params: params)
        }
        guard result.success, Self.boolParam(params, key: "privacy_shield") == true else { return result }
        let shield = enablePrivacyShield(params: params)
        var data = result.data ?? [:]
        data["privacy_shield"] = shield.success ? "active" : "unavailable"
        if !shield.success { data["privacy_shield_error"] = shield.message }
        return CommandExecutionResult(success: true, message: "\(result.message)，\(shield.message)", data: data)
    }

    private func startTimedWorkSession(params: [String: Any]) -> CommandExecutionResult {
        let policy = localPolicyStore.load()
        let leaseMinutes = min(max(Self.intParam(params, key: "lease_minutes") ?? policy.defaultLeaseMinutes, 15), 480)
        let lockOverride = Self.boolParam(params, key: "auto_lock")

        let holdResult = startNoSleepHold()
        guard holdResult.success else {
            return holdResult
        }

        // 滑块把手动常开改为定时，独立的离席守护不受影响。
        holdLock.withLock { _ = activePowerHoldOwners.remove("manual") }
        let wsSnapshot = workSessionManager.start(
            leaseMinutes: leaseMinutes,
            autoLockOnExpiry: lockOverride ?? policy.autoLockOnLeaseExpiry
        ) { [weak self] _ in
            guard let self else { return }
            // 若到期瞬间已开启新会话，绝不误释放新会话的防休眠或误锁屏。
            guard self.workSessionManager.currentSnapshot() == nil else { return }
            let keepPowerHold = self.holdLock.withLock { !self.activePowerHoldOwners.isEmpty }
            if !keepPowerHold {
                _ = self.stopNoSleepHold()
            }
            // 计时中也能更改开关。只有明确传入的单次策略覆盖本机设置。
            if lockOverride ?? self.localPolicyStore.load().autoLockOnLeaseExpiry { _ = self.lockScreen() }
        }

        var data = holdResult.data ?? [:]
        data.merge(powerStatus) { _, new in new }
        data["session_id"] = wsSnapshot.sessionId
        data["lease_minutes"] = String(wsSnapshot.leaseMinutes)
        data["lease_remaining_sec"] = String(wsSnapshot.remainingSeconds)
        data["expires_at_ms"] = String(wsSnapshot.expiresAtMs)

        let message = isSleepGuardActive
            ? "将保持唤醒 \(leaseMinutes) 分钟"
            : "将保持唤醒 \(leaseMinutes) 分钟，防合盖未生效"
        return CommandExecutionResult(success: true, message: message, data: data)
    }

    private func stopWorkSession(params: [String: Any]) -> CommandExecutionResult {
        let disableShield = Self.boolParam(params, key: "disable_privacy_shield") ?? false
        workSessionManager.stop()
        let stopResult = releasePowerHold()
        var data = stopResult.data ?? [:]
        data.merge(powerStatus) { _, new in new }
        data["lease_remaining_sec"] = "0"
        var message = data["no_sleep_state"] == "active" ? "已结束手动唤醒，离席守护继续运行" : "已结束唤醒保护"
        if disableShield {
            // 先用被动客户端检查：若 Cicada.app 未运行或幕帘未开启，绝不静默冷启动桌面应用。
            let shieldActive = queryPassiveSentinelStatus(respectCircuitBreaker: false)?.status?.privacyShieldActive == true
            if shieldActive {
                let shieldResult = disablePrivacyShield()
                data["privacy_shield"] = shieldResult.success ? "inactive" : "unavailable"
                if !shieldResult.success {
                    return CommandExecutionResult(success: false, message: shieldResult.message, data: data)
                }
                message += "，幕帘已解除"
            } else {
                data["privacy_shield"] = "inactive"
            }
        }
        return CommandExecutionResult(
            success: stopResult.success,
            message: stopResult.success ? message : stopResult.message,
            data: data
        )
    }

    private func enablePrivacyShield(params: [String: Any]) -> CommandExecutionResult {
        let theme = Self.stringParam(params, key: "theme")
        return executeSentinelAction(.privacyShieldEnable, theme: theme)
    }

    private func disablePrivacyShield() -> CommandExecutionResult {
        executeSentinelAction(.privacyShieldDisable)
    }

    private static func stringParam(_ params: [String: Any], key: String) -> String? {
        guard let raw = params[key] as? String else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func intParam(_ params: [String: Any], key: String) -> Int? {
        if let num = params[key] as? NSNumber { return num.intValue }
        if let str = params[key] as? String { return Int(str) }
        return nil
    }

    private static func boolParam(_ params: [String: Any], key: String) -> Bool? {
        if let flag = params[key] as? Bool { return flag }
        if let num = params[key] as? NSNumber { return num.boolValue }
        if let str = params[key] as? String {
            switch str.lowercased() {
            case "true", "1", "yes": return true
            case "false", "0", "no": return false
            default: return nil
            }
        }
        return nil
    }

    private func executeSentinelAction(
        _ action: SentinelControlAction,
        theme: String? = nil
    ) -> CommandExecutionResult {
        // 显式启停守护立即重置被动熔断，确保随后的 status 轮询立刻获取最新状态。
        if action == .start || action == .stop {
            resetPassiveCircuitBreaker()
        }
        // 停止/查询/解锁/撤幕帘仅在 Cicada.app 已运行时生效，绝不反手冷启动桌面应用。
        let shouldAutoStart: Bool = (action == .start || action == .privacyShieldEnable)
        let client = shouldAutoStart ? sentinelControlClient : passiveSentinelClient
        do {
            let response = try client.request(SentinelControlRequest(action: action, theme: theme))
            resetPassiveCircuitBreaker()
            return CommandExecutionResult(
                success: response.ok,
                message: response.message,
                data: response.status.map(Self.sentinelStatusData)
            )
        } catch {
            if !shouldAutoStart {
                switch action {
                case .stop:
                    return CommandExecutionResult(success: true, message: "离席守护未在运行")
                case .status:
                    return CommandExecutionResult(
                        success: true,
                        message: "离席守护未在运行",
                        data: [
                            "state": "idle",
                            "activity_hint": "",
                            "recording_enabled": "false",
                            "sleep_hold_active": "false",
                            "sleep_hold_session_id": "",
                        ]
                    )
                case .unlock:
                    return CommandExecutionResult(success: true, message: "当前无运行中的离席告警")
                case .privacyShieldDisable:
                    return CommandExecutionResult(success: true, message: "隐私幕帘未开启")
                case .start, .privacyShieldEnable, .systemLockConfirmed:
                    break
                }
            }
            return CommandExecutionResult(
                success: false,
                message: "Sentinel 不可用: \(String(describing: error))"
            )
        }
    }

    private static func sentinelStatusData(_ status: SentinelStatusSnapshot) -> [String: String] {
        [
            "state": status.state,
            "activity_hint": status.activityHint,
            "recording_enabled": status.recordingEnabled ? "true" : "false",
            "sleep_hold_active": status.sleepHoldActive ? "true" : "false",
            "sleep_hold_session_id": status.sleepHoldSessionId,
        ]
    }

    private func batteryInfo() -> String {
        powerController.batteryDescription() ?? "未知"
    }

    private func formatDuration(_ uptimeSeconds: TimeInterval) -> String {
        let total = Int(uptimeSeconds)
        let days = total / 86_400
        let hours = (total % 86_400) / 3_600
        let minutes = (total % 3_600) / 60
        let seconds = total % 60

        if days > 0 {
            return "\(days)天\(hours)小时"
        }
        if hours > 0 {
            return "\(hours)小时\(minutes)分钟"
        }
        if minutes > 0 {
            return "\(minutes)分钟\(seconds)秒"
        }
        return "\(seconds)秒"
    }

    public func nativeCapabilitySnapshot() -> NativeCapabilitySnapshot {
        NativeCapabilitySnapshot(
            accessibilityTrusted: lockController.isAccessibilityTrusted(),
            noSleepAssertionActive: powerController.noSleepAssertionActive,
            sleepHoldActive: sleepHoldLeaseController.isActive
        )
    }
}
