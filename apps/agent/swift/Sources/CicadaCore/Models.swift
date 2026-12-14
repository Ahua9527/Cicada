import Foundation

public enum NotificationStyle: String, Codable {
    case dynamicIsland = "dynamic_island"
}

public enum NotificationLevel: String, Codable {
    case info
    case success
    case warning
    case error
}

public struct NotifyRequest: Codable {
    public let version: Int
    public let id: String
    public let source: String
    public let style: NotificationStyle
    public let level: NotificationLevel
    public let title: String
    public let message: String?
    public let durationMs: Int?
    public let timestamp: Int64

    public init(
        version: Int = 1,
        id: String,
        source: String,
        style: NotificationStyle = .dynamicIsland,
        level: NotificationLevel,
        title: String,
        message: String?,
        durationMs: Int?,
        timestamp: Int64
    ) {
        self.version = version
        self.id = id
        self.source = source
        self.style = style
        self.level = level
        self.title = title
        self.message = message
        self.durationMs = durationMs
        self.timestamp = timestamp
    }
}

public struct NotifyResponse: Codable {
    public let ok: Bool
    public let code: String?
    public let error: String?

    public init(ok: Bool, code: String? = nil, error: String? = nil) {
        self.ok = ok
        self.code = code
        self.error = error
    }
}

public enum RemoteCommand: String, CaseIterable {
    case lock
    case ping
    case sleepDisplays = "sleep_displays"
    case status
    case sentryStart = "sentry_start"
    case sentryStop = "sentry_stop"
    case sentryStatus = "sentry_status"
    case sentryUnlock = "sentry_unlock"
    case wake
    case workSessionStart = "work_session_start"
    case workSessionStop = "work_session_stop"
    case privacyShieldEnable = "privacy_shield_enable"
    case privacyShieldDisable = "privacy_shield_disable"
    case testRunStart = "test_run_start"
    case testRunStatus = "test_run_status"
    case testRunLogs = "test_run_logs"
    case testRunCancel = "test_run_cancel"
}

public enum ControlScope: String, Codable, CaseIterable, Sendable {
    case readStatus = "read:status"
    case controlWorkSession = "control:work_session"
    case controlPrivacyShield = "control:privacy_shield"
    case runTests = "run:tests"
    case readTestLogs = "read:test_logs"
    case systemHighRisk = "system:high_risk"
}

public enum HeadlessTestProfile: String, Codable, CaseIterable, Sendable {
    case swiftpm
    case xcodebuild
}

public enum HeadlessTestRunState: String, Codable, Equatable, Sendable {
    case queued
    case running
    case passed
    case failed
    case cancelled
}

public struct HeadlessTestSessionSnapshot: Codable, Equatable, Sendable {
    public let testSessionId: String
    public let profile: HeadlessTestProfile
    public let state: HeadlessTestRunState
    public let startedAtMs: Int64
    public let finishedAtMs: Int64?
    public let exitCode: Int32?
    public let totalLogLines: Int
    public let filter: String?

    public init(
        testSessionId: String,
        profile: HeadlessTestProfile,
        state: HeadlessTestRunState,
        startedAtMs: Int64,
        finishedAtMs: Int64? = nil,
        exitCode: Int32? = nil,
        totalLogLines: Int = 0,
        filter: String? = nil
    ) {
        self.testSessionId = testSessionId
        self.profile = profile
        self.state = state
        self.startedAtMs = startedAtMs
        self.finishedAtMs = finishedAtMs
        self.exitCode = exitCode
        self.totalLogLines = totalLogLines
        self.filter = filter
    }
}

public struct ControlRequest: Codable, Equatable, Sendable {
    public let requestId: String
    public let deviceId: String
    public let actorId: String
    public let actorKind: String
    public let action: String
    public let scopes: [ControlScope]
    public let timestampMs: Int64

    public init(
        requestId: String,
        deviceId: String,
        actorId: String,
        actorKind: String,
        action: String,
        scopes: [ControlScope],
        timestampMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) {
        self.requestId = requestId
        self.deviceId = deviceId
        self.actorId = actorId
        self.actorKind = actorKind
        self.action = action
        self.scopes = scopes
        self.timestampMs = timestampMs
    }
}

public extension RemoteCommand {
    /// `--commands all` 不包含高风险命令，需要逐个点名授权；须与 shared 的 HIGH_RISK_COMMANDS 一致。
    var isHighRisk: Bool {
        switch self {
        case .sentryStop, .sentryUnlock:
            return true
        default:
            return false
        }
    }

    var isSentryCommand: Bool {
        switch self {
        case .sentryStart, .sentryStop, .sentryStatus, .sentryUnlock:
            return true
        default:
            return false
        }
    }
}

public struct CommandExecutionResult: Codable, Equatable {
    public let success: Bool
    public let message: String
    public let data: [String: String]?

    public init(success: Bool, message: String, data: [String: String]? = nil) {
        self.success = success
        self.message = message
        self.data = data
    }
}

public struct CicadaConfig: Codable {
    public var relayURL: String
    public var deviceId: String
    public var autoConnect: Bool
    public var showNotifications: Bool
    public var enableAutoReconnect: Bool
    public var reconnectInterval: Int
    public var maxReconnectAttempts: Int
    public var heartbeatInterval: Int
    public var connectionTimeout: Int

    public init(
        relayURL: String,
        deviceId: String,
        autoConnect: Bool,
        showNotifications: Bool,
        enableAutoReconnect: Bool,
        reconnectInterval: Int,
        maxReconnectAttempts: Int,
        heartbeatInterval: Int,
        connectionTimeout: Int
    ) {
        self.relayURL = relayURL
        self.deviceId = deviceId
        self.autoConnect = autoConnect
        self.showNotifications = showNotifications
        self.enableAutoReconnect = enableAutoReconnect
        self.reconnectInterval = reconnectInterval
        self.maxReconnectAttempts = maxReconnectAttempts
        self.heartbeatInterval = heartbeatInterval
        self.connectionTimeout = connectionTimeout
    }

    public static func defaultConfig() -> CicadaConfig {
        CicadaConfig(
            relayURL: "https://example.com",
            deviceId: Self.generateDeviceId(),
            autoConnect: true,
            showNotifications: true,
            enableAutoReconnect: true,
            reconnectInterval: 5000,
            maxReconnectAttempts: 10,
            heartbeatInterval: 30000,
            connectionTimeout: 10000
        )
    }

    public static func generateDeviceId() -> String {
        let raw = UUID().uuidString.replacingOccurrences(of: "-", with: "").uppercased()
        return "MAC_\(raw)"
    }

    public func validate() throws {
        guard let url = URL(string: relayURL), let scheme = url.scheme, ["http", "https"].contains(scheme) else {
            throw CicadaError.validation("relayURL 必须是 http/https URL")
        }
        let normalizedDeviceId = deviceId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedDeviceId.isEmpty else {
            throw CicadaError.validation("deviceId 不能为空")
        }
        guard normalizedDeviceId.range(of: #"^MAC_[A-Fa-f0-9]{32}$"#, options: .regularExpression) != nil else {
            throw CicadaError.validation("deviceId 必须匹配 MAC_[32位十六进制]")
        }
        guard reconnectInterval > 0 else {
            throw CicadaError.validation("reconnectInterval 必须大于 0")
        }
        guard maxReconnectAttempts >= 0 else {
            throw CicadaError.validation("maxReconnectAttempts 不能小于 0")
        }
        guard heartbeatInterval > 0 else {
            throw CicadaError.validation("heartbeatInterval 必须大于 0")
        }
        guard connectionTimeout > 0 else {
            throw CicadaError.validation("connectionTimeout 必须大于 0")
        }
    }
}

public extension NotifyRequest {
    static func quick(
        source: String,
        level: NotificationLevel,
        title: String,
        message: String? = nil,
        durationMs: Int? = 2500
    ) -> NotifyRequest {
        NotifyRequest(
            id: "ntf_\(Int(Date().timeIntervalSince1970 * 1000))_\(Int.random(in: 1000 ... 9999))",
            source: source,
            level: level,
            title: title,
            message: message,
            durationMs: durationMs,
            timestamp: Int64(Date().timeIntervalSince1970 * 1000)
        )
    }
}
