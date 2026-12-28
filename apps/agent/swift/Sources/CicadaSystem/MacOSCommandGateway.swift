import Darwin
import Foundation
import CicadaCore
import CicadaIPC

public final class MacOSCommandGateway {
    private let lockController: any NativeLockControlling
    private let powerController: any NativePowerControlling
    private let displayController: any NativeDisplayControlling
    private let sleepHoldLeaseController: any SleepHoldLeasing
    private let sentinelControlClient: any SentinelControlClienting
    private let passiveSentinelClient: any SentinelControlClienting
    private let localPolicyStore: LocalPolicyStore
    public let workSessionManager: WorkSessionManager
    private let holdLock = NSLock()
    /// 按持有人隔离的独立电源防休眠租约集合（如 `"manual"` 与 `"sentry"`），避免离席守护解锁时误关用户的手动防合盖/常亮。
    private var activePowerHoldOwners: Set<String> = []

    public convenience init() {
        self.init(
            lockController: NativeLockController(),
            powerController: NativePowerController(),
            displayController: NativeDisplayController(),
            sleepHoldLeaseController: SleepHoldLeaseController(),
            sentinelControlClient: UdsSentinelControlClient(autoStart: true),
            passiveSentinelClient: UdsSentinelControlClient(autoStart: false),
            localPolicyStore: LocalPolicyStore(),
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
        localPolicyStore: LocalPolicyStore = LocalPolicyStore(),
        workSessionManager: WorkSessionManager = WorkSessionManager()
    ) {
        self.lockController = lockController
        self.powerController = powerController
        self.displayController = displayController
        self.sleepHoldLeaseController = sleepHoldLeaseController
        self.sentinelControlClient = sentinelControlClient
        self.passiveSentinelClient = passiveSentinelClient ?? sentinelControlClient
        self.localPolicyStore = localPolicyStore
        self.workSessionManager = workSessionManager
    }

    public func execute(command rawCommand: String) -> CommandExecutionResult {
        execute(command: rawCommand, params: [:])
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
            return sleepDisplays()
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

    private func lockScreen() -> CommandExecutionResult {
        switch lockController.lockScreen() {
        case .success:
            return CommandExecutionResult(success: true, message: "屏幕已锁定")
        case let .failure(error):
            return CommandExecutionResult(success: false, message: error.message)
        }
    }

    private func sleepDisplays() -> CommandExecutionResult {
        switch displayController.sleepDisplays() {
        case .success:
            return CommandExecutionResult(success: true, message: "显示器已休眠")
        case let .failure(error):
            return CommandExecutionResult(success: false, message: error.message)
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

    /// 独立电源防休眠租约（供离席守护 10s 心跳与本机常亮开关按持有人隔离使用，绝不互相覆盖或中止限时工作会话）。
    public func acquirePowerHold(holder: String = "manual") -> CommandExecutionResult {
        let normalizedHolder = holder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "manual" : holder
        let result = startNoSleepHold()
        if result.success {
            holdLock.withLock { _ = activePowerHoldOwners.insert(normalizedHolder) }
        }
        return result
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

        var data: [String: String] = [
            "uptime": uptime,
            "battery": battery,
            "lid_guard_active": (powerController.noSleepAssertionActive || sleepHoldLeaseController.isActive) ? "true" : "false",
        ]

        if let ws = workSessionManager.currentSnapshot() {
            data["work_session_id"] = ws.sessionId
            data["lease_minutes"] = String(ws.leaseMinutes)
            data["lease_remaining_sec"] = String(ws.remainingSeconds)
        } else {
            data["lease_remaining_sec"] = "0"
        }

        var awayMode = "awake"
        if let sentinelResp = try? passiveSentinelClient.request(SentinelControlRequest(action: .status)),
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
                awayMode = "system_lock"
            } else if lowerState.contains("running") || lowerState.contains("monitor") || lowerState.contains("守护") || lowerState.contains("布防") {
                sentryState = "running"
                awayMode = "system_lock"
            } else {
                sentryState = "idle"
            }
            data["sentry_state"] = sentryState
            if let shieldActive = snap.privacyShieldActive {
                data["shield_active"] = shieldActive ? "true" : "false"
                if shieldActive, awayMode == "awake" {
                    awayMode = "privacy_shield"
                }
            }
            if let theme = snap.privacyShieldTheme, !theme.isEmpty {
                data["shield_theme"] = theme
            }
        } else {
            data["sentry_state"] = "idle"
            data["shield_active"] = "false"
        }
        data["away_mode"] = awayMode

        return CommandExecutionResult(
            success: true,
            message: message,
            data: data
        )
    }

    private func startWorkSession(params: [String: Any]) -> CommandExecutionResult {
        let policy = localPolicyStore.load()
        let leaseMinutes = min(max(Self.intParam(params, key: "lease_minutes") ?? policy.defaultLeaseMinutes, 15), 480)
        let enableShield = Self.boolParam(params, key: "privacy_shield") ?? false
        let shieldTheme = Self.stringParam(params, key: "theme")
        let autoLock = Self.boolParam(params, key: "auto_lock") ?? policy.autoLockOnLeaseExpiry

        let holdResult = startNoSleepHold()
        guard holdResult.success else {
            return holdResult
        }

        let wsSnapshot = workSessionManager.start(
            leaseMinutes: leaseMinutes,
            autoLockOnExpiry: autoLock
        ) { [weak self] shouldLock in
            guard let self else { return }
            // 若到期瞬间已开启新会话，绝不误释放新会话的防休眠或误锁屏。
            guard self.workSessionManager.currentSnapshot() == nil else { return }
            let keepPowerHold = self.holdLock.withLock { !self.activePowerHoldOwners.isEmpty }
            if !keepPowerHold {
                _ = self.stopNoSleepHold()
            }
            let shieldActive = (try? self.passiveSentinelClient.request(SentinelControlRequest(action: .status)))?.status?.privacyShieldActive == true
            // 安全顺序：若隐私幕帘处于开启态或策略开启了到期锁屏，必须先锁屏并确认成功后再撤幕帘，严禁锁屏失败时暴露桌面。
            var lockSucceeded = true
            if shouldLock || shieldActive {
                lockSucceeded = self.lockScreen().success
            }
            if shieldActive && lockSucceeded {
                // 等待 loginwindow 完成锁屏覆盖后再撤幕帘，避免瞬间露底。
                usleep(300_000)
                _ = try? self.passiveSentinelClient.request(SentinelControlRequest(action: .privacyShieldDisable))
            }
        }

        var data = holdResult.data ?? [:]
        data["session_id"] = wsSnapshot.sessionId
        data["lease_minutes"] = String(wsSnapshot.leaseMinutes)
        data["lease_remaining_sec"] = String(wsSnapshot.remainingSeconds)
        data["expires_at_ms"] = String(wsSnapshot.expiresAtMs)

        if enableShield {
            let shieldResult = enablePrivacyShield(params: shieldTheme.map { ["theme": $0] } ?? [:])
            data["privacy_shield"] = shieldResult.success ? "active" : "unavailable"
            if !shieldResult.success {
                data["privacy_shield_error"] = shieldResult.message
            }
            return CommandExecutionResult(
                success: true,
                message: "工作会话已开启（租约 \(leaseMinutes) 分钟），\(shieldResult.message)",
                data: data
            )
        }

        data["privacy_shield"] = "inactive"
        return CommandExecutionResult(
            success: true,
            message: "工作会话已开启（租约 \(leaseMinutes) 分钟），\(holdResult.message)",
            data: data
        )
    }

    private func stopWorkSession(params: [String: Any]) -> CommandExecutionResult {
        let disableShield = Self.boolParam(params, key: "disable_privacy_shield") ?? true
        workSessionManager.stop()
        // 仅清理普通手动开关（若当前正处于 Sentry 离席守护，保留 sentry 持有的防休眠租约）。
        let remainingOwners: Set<String> = holdLock.withLock {
            activePowerHoldOwners.remove("manual")
            return activePowerHoldOwners
        }
        let stopResult: CommandExecutionResult
        if remainingOwners.isEmpty {
            stopResult = stopNoSleepHold()
        } else {
            stopResult = CommandExecutionResult(
                success: true,
                message: "工作会话已结束（离席守护防休眠仍保持运行）",
                data: [
                    "no_sleep_state": powerController.noSleepAssertionActive ? "active" : "not_running",
                    "sleep_hold_state": sleepHoldLeaseController.isActive ? "active" : "not_running",
                ]
            )
        }
        var data = stopResult.data ?? [:]
        data["lease_remaining_sec"] = "0"
        if disableShield {
            // 先用被动客户端检查：若 Cicada.app 未运行或幕帘未开启，绝不静默冷启动桌面应用。
            let shieldActive = (try? passiveSentinelClient.request(SentinelControlRequest(action: .status)))?.status?.privacyShieldActive == true
            if shieldActive {
                let shieldResult = disablePrivacyShield()
                data["privacy_shield"] = shieldResult.success ? "inactive" : "unavailable"
            } else {
                data["privacy_shield"] = "inactive"
            }
        }
        return CommandExecutionResult(
            success: stopResult.success,
            message: stopResult.success ? "工作会话已结束，\(stopResult.message)" : stopResult.message,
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
        // 停止/查询/解锁/撤幕帘仅在 Cicada.app 已运行时生效，绝不反手冷启动桌面应用。
        let shouldAutoStart: Bool = (action == .start || action == .privacyShieldEnable)
        let client = shouldAutoStart ? sentinelControlClient : passiveSentinelClient
        do {
            let response = try client.request(SentinelControlRequest(action: action, theme: theme))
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
                case .start, .privacyShieldEnable:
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
