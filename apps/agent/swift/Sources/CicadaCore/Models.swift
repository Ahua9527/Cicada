import Foundation

public enum RelayURLNormalizer {
    public static let placeholderRelayURL = "https://example.com"
    public static let defaultReleaseRelayURL = "https://cicada-relay.ahua.space"

    /// 规范化用户输入的远程服务地址：
    /// - 去除首尾空白；空输入返回空字符串；
    /// - `wss://` 自动转为 `https://`，`ws://` 自动转为 `http://`；
    /// - 缺少 scheme 且非其他 URI scheme（如 `cicada-relay.ahua.space`、`localhost:8787`）时自动补齐 `https://`；
    /// - 保留已有路径（如 `/api`），仅剥离根路径多余尾斜杠（`https://host/` -> `https://host`）；
    /// - 保留非法 scheme（如 `ftp://...`）或非法格式，交由校验层报错。
    public static func normalize(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }

        let lower = text.lowercased()
        if lower.hasPrefix("wss://") {
            text = "https://" + text.dropFirst("wss://".count)
        } else if lower.hasPrefix("ws://") {
            text = "http://" + text.dropFirst("ws://".count)
        } else if !text.contains("://") {
            let looksLikeOtherScheme: Bool = {
                guard let colon = text.firstIndex(of: ":") else { return false }
                let before = text[..<colon]
                let after = text[text.index(after: colon)...]
                guard let first = before.first, first.isASCII, first.isLetter,
                      before.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+.-".contains($0)) })
                else { return false }
                let portPart = after.prefix { $0 != "/" && $0 != "?" && $0 != "#" }
                let isPort = !portPart.isEmpty && portPart.allSatisfy(\.isNumber)
                return !isPort
            }()
            if !looksLikeOtherScheme {
                text = "https://" + text
            }
        }

        guard var components = URLComponents(string: text),
              let scheme = components.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              let host = components.host,
              !host.isEmpty
        else {
            return text
        }
        components.scheme = scheme
        components.host = host.lowercased()
        if components.path == "/" && components.query == nil && components.fragment == nil {
            components.path = ""
        }
        return components.string ?? text
    }

    /// 读取发布构建（Info.plist `CicadaDefaultRelayURL`）或环境变量 `CICADA_DEFAULT_RELAY_URL` 指定的默认中继地址。
    public static func configuredDefaultRelayURL(
        infoDictionary: [String: Any]? = Bundle.main.infoDictionary,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String? {
        let candidate = environment["CICADA_DEFAULT_RELAY_URL"]
            ?? (infoDictionary?["CicadaDefaultRelayURL"] as? String)
        guard let candidate else { return nil }
        let normalized = normalize(candidate)
        guard !normalized.isEmpty,
              let url = URL(string: normalized),
              let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              let host = url.host?.lowercased(),
              !host.isEmpty,
              host != "example.com"
        else {
            return nil
        }
        return normalized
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
    /// continuous=true 持续开启，否则按 lease_minutes 计时。停止时仅显式要求才撤帘。
    case workSessionStart = "work_session_start"
    case workSessionStop = "work_session_stop"
    case privacyShieldEnable = "privacy_shield_enable"
    case privacyShieldDisable = "privacy_shield_disable"
}

public enum ControlScope: String, Codable, CaseIterable, Sendable {
    case readStatus = "read:status"
    case controlWorkSession = "control:work_session"
    case controlPrivacyShield = "control:privacy_shield"
    case systemHighRisk = "system:high_risk"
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
    public var enableAutoReconnect: Bool
    public var reconnectInterval: Int
    public var heartbeatInterval: Int
    public var connectionTimeout: Int

    public init(
        relayURL: String,
        deviceId: String,
        autoConnect: Bool,
        enableAutoReconnect: Bool,
        reconnectInterval: Int,
        heartbeatInterval: Int,
        connectionTimeout: Int
    ) {
        self.relayURL = relayURL
        self.deviceId = deviceId
        self.autoConnect = autoConnect
        self.enableAutoReconnect = enableAutoReconnect
        self.reconnectInterval = reconnectInterval
        self.heartbeatInterval = heartbeatInterval
        self.connectionTimeout = connectionTimeout
    }

    public static func defaultConfig() -> CicadaConfig {
        CicadaConfig(
            relayURL: RelayURLNormalizer.placeholderRelayURL,
            deviceId: Self.generateDeviceId(),
            autoConnect: true,
            enableAutoReconnect: true,
            reconnectInterval: 5000,
            heartbeatInterval: 30000,
            connectionTimeout: 10000
        )
    }

    /// 是否为未配置的占位 Relay 地址（空值或 example.com），避免后台无效重连与二维码泄露占位域名。
    public var isPlaceholderRelayURL: Bool {
        let trimmed = relayURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let host = url.host?.lowercased(),
              !host.isEmpty
        else {
            return true
        }
        return host == "example.com"
    }

    public var activeRelayURL: String? {
        autoConnect && !isPlaceholderRelayURL ? relayURL : nil
    }

    public static func generateDeviceId() -> String {
        let raw = UUID().uuidString.replacingOccurrences(of: "-", with: "").uppercased()
        return "MAC_\(raw)"
    }

    public func validate() throws {
        guard let url = URL(string: relayURL), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil, url.fragment == nil else {
            throw CicadaError.validation("请填写完整的远程服务地址，例如 https://cicada-relay.ahua.space")
        }
        let normalizedDeviceId = deviceId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedDeviceId.isEmpty else {
            throw CicadaError.validation("deviceId 不能为空")
        }
        guard Self.isValidDeviceId(normalizedDeviceId) else {
            throw CicadaError.validation("deviceId 必须匹配 MAC_[32位十六进制]")
        }
        guard reconnectInterval > 0 else {
            throw CicadaError.validation("reconnectInterval 必须大于 0")
        }
        guard heartbeatInterval > 0 else {
            throw CicadaError.validation("heartbeatInterval 必须大于 0")
        }
        guard connectionTimeout > 0 else {
            throw CicadaError.validation("connectionTimeout 必须大于 0")
        }
    }

    private static func isValidDeviceId(_ value: String) -> Bool {
        var copy = value
        return copy.withUTF8 { buf in
            guard buf.count == 36 else { return false }
            guard buf[0] == 0x4D, buf[1] == 0x41, buf[2] == 0x43, buf[3] == 0x5F else {
                return false
            }
            for i in 4 ..< 36 {
                let b = buf[i]
                let isDigit = b >= 0x30 && b <= 0x39
                let isUpperHex = b >= 0x41 && b <= 0x46
                let isLowerHex = b >= 0x61 && b <= 0x66
                if !isDigit && !isUpperHex && !isLowerHex {
                    return false
                }
            }
            return true
        }
    }
}
