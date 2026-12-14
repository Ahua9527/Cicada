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
    private let headlessTestRunner: any HeadlessTestRunning
    private let localPolicyStore: LocalPolicyStore
    public let workSessionManager: WorkSessionManager

    public convenience init() {
        self.init(
            lockController: NativeLockController(),
            powerController: NativePowerController(),
            displayController: NativeDisplayController(),
            sleepHoldLeaseController: SleepHoldLeaseController(),
            sentinelControlClient: UdsSentinelControlClient(autoStart: true),
            headlessTestRunner: HeadlessTestRunner(),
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
        headlessTestRunner: any HeadlessTestRunning = HeadlessTestRunner(),
        localPolicyStore: LocalPolicyStore = LocalPolicyStore(),
        workSessionManager: WorkSessionManager = WorkSessionManager()
    ) {
        self.lockController = lockController
        self.powerController = powerController
        self.displayController = displayController
        self.sleepHoldLeaseController = sleepHoldLeaseController
        self.sentinelControlClient = sentinelControlClient
        self.headlessTestRunner = headlessTestRunner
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
        case .testRunStart:
            return startTestRun(params: params)
        case .testRunStatus:
            return testRunStatus(params: params)
        case .testRunLogs:
            return testRunLogs(params: params)
        case .testRunCancel:
            return cancelTestRun(params: params)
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
        if let sentinelResp = try? sentinelControlClient.request(SentinelControlRequest(action: .status)),
           let snap = sentinelResp.status
        {
            let lowerState = snap.state.lowercased()
            let sentryState: String
            if lowerState.contains("alarm") || lowerState.contains("warning") || lowerState.contains("告警") {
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

        if let latestTest = headlessTestRunner.latestSession() {
            data["active_test_session_id"] = latestTest.testSessionId
            data["active_test_state"] = latestTest.state.rawValue
            data["active_test_profile"] = latestTest.profile.rawValue
        }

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
            _ = self.stopNoSleepHold()
            _ = self.disablePrivacyShield()
            if shouldLock {
                _ = self.lockScreen()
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
        let stopResult = stopNoSleepHold()
        var data = stopResult.data ?? [:]
        data["lease_remaining_sec"] = "0"
        if disableShield {
            let shieldResult = disablePrivacyShield()
            data["privacy_shield"] = shieldResult.success ? "inactive" : "unavailable"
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

    private func startTestRun(params: [String: Any]) -> CommandExecutionResult {
        guard let rawProfile = Self.stringParam(params, key: "profile"),
              let profile = HeadlessTestProfile(rawValue: rawProfile)
        else {
            return CommandExecutionResult(
                success: false,
                message: "test_run_start 需要合法的 params.profile（swiftpm 或 xcodebuild）"
            )
        }
        let policy = localPolicyStore.load()
        guard policy.isTestProfileAllowed(profile) else {
            return CommandExecutionResult(
                success: false,
                message: "本机策略未开放 \(profile.rawValue) 测试配置，请在 Mac 控制仪开启后重试"
            )
        }
        let filter = Self.stringParam(params, key: "filter")
        let workspace = Self.stringParam(params, key: "workspace")
        let profileConfig = policy.profileConfig(for: profile)

        switch headlessTestRunner.start(profile: profile, filter: filter, workspacePath: workspace, profileConfig: profileConfig) {
        case let .success(snapshot):
            return CommandExecutionResult(
                success: true,
                message: "测试已启动（\(profile.rawValue) · \(snapshot.testSessionId)）",
                data: Self.testSessionData(snapshot)
            )
        case let .failure(error):
            return CommandExecutionResult(success: false, message: error.message)
        }
    }

    private func testRunStatus(params: [String: Any]) -> CommandExecutionResult {
        guard let sessionId = Self.stringParam(params, key: "test_session_id") else {
            return CommandExecutionResult(success: false, message: "test_run_status 需要 params.test_session_id")
        }
        switch headlessTestRunner.status(sessionId: sessionId) {
        case let .success(snapshot):
            return CommandExecutionResult(
                success: true,
                message: "测试状态：\(snapshot.state.rawValue)",
                data: Self.testSessionData(snapshot)
            )
        case let .failure(error):
            return CommandExecutionResult(success: false, message: error.message)
        }
    }

    private func testRunLogs(params: [String: Any]) -> CommandExecutionResult {
        guard let sessionId = Self.stringParam(params, key: "test_session_id") else {
            return CommandExecutionResult(success: false, message: "test_run_logs 需要 params.test_session_id")
        }
        let cursor = max(0, Self.intParam(params, key: "cursor") ?? 0)
        let limit = min(max(1, Self.intParam(params, key: "limit") ?? 80), 500)
        switch headlessTestRunner.logs(sessionId: sessionId, cursor: cursor, limit: limit) {
        case let .success(page):
            return CommandExecutionResult(
                success: true,
                message: "已返回 \(page.lines.count) 行日志",
                data: [
                    "test_session_id": page.testSessionId,
                    "state": page.state.rawValue,
                    "cursor": String(page.cursor),
                    "next_cursor": String(page.nextCursor),
                    "has_more": page.hasMore ? "true" : "false",
                    "logs": page.lines.joined(separator: "\n"),
                ]
            )
        case let .failure(error):
            return CommandExecutionResult(success: false, message: error.message)
        }
    }

    private func cancelTestRun(params: [String: Any]) -> CommandExecutionResult {
        guard let sessionId = Self.stringParam(params, key: "test_session_id") else {
            return CommandExecutionResult(success: false, message: "test_run_cancel 需要 params.test_session_id")
        }
        switch headlessTestRunner.cancel(sessionId: sessionId) {
        case let .success(snapshot):
            return CommandExecutionResult(
                success: true,
                message: "测试已取消（\(snapshot.testSessionId)）",
                data: Self.testSessionData(snapshot)
            )
        case let .failure(error):
            return CommandExecutionResult(success: false, message: error.message)
        }
    }

    private static func testSessionData(_ snapshot: HeadlessTestSessionSnapshot) -> [String: String] {
        var data: [String: String] = [
            "test_session_id": snapshot.testSessionId,
            "profile": snapshot.profile.rawValue,
            "state": snapshot.state.rawValue,
            "started_at_ms": String(snapshot.startedAtMs),
            "total_log_lines": String(snapshot.totalLogLines),
        ]
        if let finishedAtMs = snapshot.finishedAtMs {
            data["finished_at_ms"] = String(finishedAtMs)
        }
        if let exitCode = snapshot.exitCode {
            data["exit_code"] = String(exitCode)
        }
        if let filter = snapshot.filter {
            data["filter"] = filter
        }
        return data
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
        do {
            let response = try sentinelControlClient.request(SentinelControlRequest(action: action, theme: theme))
            return CommandExecutionResult(
                success: response.ok,
                message: response.message,
                data: response.status.map(Self.sentinelStatusData)
            )
        } catch {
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
