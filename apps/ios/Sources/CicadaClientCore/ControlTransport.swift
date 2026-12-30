import CryptoKit
import Foundation

public struct ControlCommandRequest: Equatable, Sendable {
    public let deviceId: String
    public let command: String
    public let requestId: String
    public let params: [String: String]

    public init(
        deviceId: String,
        command: String,
        requestId: String = "ios_\(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(10).lowercased())",
        params: [String: String] = [:]
    ) {
        self.deviceId = deviceId
        self.command = command
        self.requestId = requestId
        self.params = params
    }
}

public struct ControlCommandResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let success: Bool?
    public let command: String?
    public let message: String?
    public let code: String?
    public let error: String?
    public let data: [String: String]?
    public let latencyMs: Int?

    enum CodingKeys: String, CodingKey {
        case ok, success, command, message, code, error, data
        case latencyMs = "latency_ms"
    }

    private struct ResilientStringValue: Decodable {
        let stringValue: String?

        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let str = try? c.decode(String.self) {
                self.stringValue = str
            } else if let bool = try? c.decode(Bool.self) {
                self.stringValue = bool ? "true" : "false"
            } else if let intVal = try? c.decode(Int64.self) {
                self.stringValue = String(intVal)
            } else if let doubleVal = try? c.decode(Double.self) {
                self.stringValue = String(doubleVal)
            } else {
                self.stringValue = nil
            }
        }
    }

    public init(
        ok: Bool,
        success: Bool? = nil,
        command: String? = nil,
        message: String? = nil,
        code: String? = nil,
        error: String? = nil,
        data: [String: String]? = nil,
        latencyMs: Int? = nil
    ) {
        self.ok = ok && (success ?? true)
        self.success = success
        self.command = command
        self.message = message
        self.code = code
        self.error = error
        self.data = data
        self.latencyMs = latencyMs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawOk = try c.decode(Bool.self, forKey: .ok)
        let decodedSuccess = try c.decodeIfPresent(Bool.self, forKey: .success)
        self.ok = rawOk && (decodedSuccess ?? true)
        self.success = decodedSuccess
        self.command = try c.decodeIfPresent(String.self, forKey: .command)
        self.message = try c.decodeIfPresent(String.self, forKey: .message)
        self.code = try c.decodeIfPresent(String.self, forKey: .code)
        self.error = try c.decodeIfPresent(String.self, forKey: .error)
        self.latencyMs = try c.decodeIfPresent(Int.self, forKey: .latencyMs)
        if let rawDict = try c.decodeIfPresent([String: ResilientStringValue].self, forKey: .data) {
            var mapped: [String: String] = [:]
            for (k, v) in rawDict {
                if let str = v.stringValue {
                    mapped[k] = str
                }
            }
            self.data = mapped
        } else {
            self.data = nil
        }
    }
}

public enum ControlTransportError: Error, Equatable {
    case unauthorizedDevice
    case commandNotAllowed(String?)
    case noAvailableRoute
    case agentUnavailable
    case commandTimeout
    case clockSkew
    case networkFailure(String)
    case invalidResponse

    public var localizedChineseDescription: String {
        switch self {
        case .unauthorizedDevice:
            return "连接已失效，请重新扫码配对"
        case .commandNotAllowed:
            return "当前配对无法执行这项操作，请重新配对"
        case .noAvailableRoute:
            return "无法连接，请确认电脑在线"
        case .agentUnavailable:
            return "电脑当前离线，请唤醒后再试"
        case .commandTimeout:
            return "电脑响应超时，请确认电脑在线后重试"
        case .clockSkew:
            return "手机与电脑时钟偏差过大，请校准系统时间后重试"
        case .networkFailure:
            return "网络连接异常，请稍后重试"
        case .invalidResponse:
            return "电脑返回数据异常，请重试"
        }
    }
}

public protocol HTTPPerforming: Sendable {
    func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public final class URLSessionHTTPPerformer: HTTPPerforming, @unchecked Sendable {
    public static let defaultSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpMaximumConnectionsPerHost = 24
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    private let session: URLSession

    public init(session: URLSession = URLSessionHTTPPerformer.defaultSession) {
        self.session = session
    }

    public func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ControlTransportError.invalidResponse
        }
        return (data, http)
    }
}

public protocol ControlTransporting: Sendable {
    var channel: RouteChannel { get }
    func send(
        _ command: ControlCommandRequest,
        endpoint: URL,
        grant: DeviceAuthorizationGrant
    ) async -> Result<ControlCommandResponse, ControlTransportError>
}

/// 统一 HTTP 控制传输基类（LAN / VPN / self-hosted Relay 均使用同一契约与 fail-fast 语义，绝不离线排队）。
public struct HTTPControlTransport: ControlTransporting {
    public let channel: RouteChannel
    private let path: String
    private let http: any HTTPPerforming

    public init(channel: RouteChannel, path: String = "/v1/control/command", http: any HTTPPerforming = URLSessionHTTPPerformer()) {
        self.channel = channel
        self.path = path
        self.http = http
    }

    public func send(
        _ command: ControlCommandRequest,
        endpoint: URL,
        grant: DeviceAuthorizationGrant
    ) async -> Result<ControlCommandResponse, ControlTransportError> {
        guard grant.isActive() else {
            return .failure(.unauthorizedDevice)
        }

        let trimmedPath = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let normalizedPath = "/" + trimmedPath
        let targetURL = endpoint.appendingPathComponent(trimmedPath)
        var request = URLRequest(url: targetURL)
        request.httpMethod = "POST"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        // LAN 断连应快速失败切换（避免离开 Wi-Fi 后卡死 16s）；Relay 保留 16s 以对齐 15s deadline。
        switch channel {
        case .lan:
            request.timeoutInterval = 4
        case .vpn:
            request.timeoutInterval = 8
        case .relay:
            request.timeoutInterval = 16
        }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        var payload: [String: Any] = [
            "device_id": command.deviceId,
            "client_id": "ios",
            "command": command.command,
            "action": command.command,
            "request_id": command.requestId,
            "deadline": Int64(Date().timeIntervalSince1970 * 1000) + 15_000,
        ]
        if !command.params.isEmpty {
            payload["params"] = command.params
            payload["arguments"] = command.params
        }
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else {
            return .failure(.invalidResponse)
        }
        request.httpBody = body

        // LAN / VPN 通道使用 HMAC-SHA256 签名鉴权（含时间戳与防重放 nonce），绝不在局域网发送明文 Bearer Token；
        // 自建 HTTPS Relay 通道使用标准 Bearer Token。
        if channel == .lan || channel == .vpn {
            let tsMs = Int64(Date().timeIntervalSince1970 * 1000)
            let nonce = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            let sig = Self.signLANRequest(
                bearerToken: grant.bearerToken,
                path: normalizedPath,
                timestampMs: tsMs,
                nonce: nonce,
                body: body
            )
            request.setValue(grant.grantId, forHTTPHeaderField: "X-Cicada-Grant-Id")
            request.setValue(String(tsMs), forHTTPHeaderField: "X-Cicada-Timestamp")
            request.setValue(nonce, forHTTPHeaderField: "X-Cicada-Nonce")
            request.setValue(sig, forHTTPHeaderField: "X-Cicada-Signature")
        } else {
            request.setValue("Bearer \(grant.bearerToken)", forHTTPHeaderField: "Authorization")
        }

        do {
            let (data, httpResponse) = try await http.perform(request)
            if httpResponse.statusCode == 503 {
                return .failure(.agentUnavailable)
            }
            if httpResponse.statusCode == 504 || httpResponse.statusCode == 408 {
                return .failure(.commandTimeout)
            }
            if httpResponse.statusCode == 401 {
                if let decodedErr = try? JSONDecoder().decode(ControlCommandResponse.self, from: data),
                   decodedErr.code == "signature_expired"
                {
                    return .failure(.clockSkew)
                }
                return .failure(.unauthorizedDevice)
            }
            if httpResponse.statusCode == 403 {
                if let decodedErr = try? JSONDecoder().decode(ControlCommandResponse.self, from: data),
                   let errCode = decodedErr.code,
                   errCode == "command_not_allowed" || errCode == "scope_denied" || errCode == "forbidden_command"
                {
                    return .failure(.commandNotAllowed(decodedErr.error ?? decodedErr.message))
                }
                return .failure(.unauthorizedDevice)
            }
            let decoded = try JSONDecoder().decode(ControlCommandResponse.self, from: data)
            if !decoded.ok && decoded.code == "agent_unavailable" {
                return .failure(.agentUnavailable)
            }
            if !decoded.ok && decoded.code == "command_timeout" {
                return .failure(.commandTimeout)
            }
            return .success(decoded)
        } catch let error as ControlTransportError {
            return .failure(error)
        } catch let urlError as URLError where urlError.code == .timedOut {
            return .failure(.commandTimeout)
        } catch is DecodingError {
            return .failure(.invalidResponse)
        } catch {
            return .failure(.networkFailure(error.localizedDescription))
        }
    }

    public static func signLANRequest(
        bearerToken: String,
        path: String,
        timestampMs: Int64,
        nonce: String,
        body: Data
    ) -> String {
        let tokenDigest = Data(SHA256.hash(data: Data(bearerToken.utf8)))
        let tokenHash = tokenDigest.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let bodyHashHex = FastHex.lowercaseHex(SHA256.hash(data: body))
        let signingMessage = "POST\n\(path)\n\(timestampMs)\n\(nonce)\n\(bodyHashHex)"

        let ikm = SymmetricKey(data: Data(tokenHash.utf8))
        let derived = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: ikm,
            salt: Data("cicada-lan-v1".utf8),
            info: Data("cicada-lan-hmac-v1".utf8),
            outputByteCount: 32
        )
        let mac = HMAC<SHA256>.authenticationCode(for: Data(signingMessage.utf8), using: derived)
        return Data(mac).base64EncodedString()
    }
}

public struct ControlExecutionOutput: Equatable, Sendable {
    public let response: ControlCommandResponse
    public let route: SelectedRoute

    public init(response: ControlCommandResponse, route: SelectedRoute) {
        self.response = response
        self.route = route
    }
}

/// 顶层多设备控制客户端：串联 DeviceDirectory、AuthorizationStore、RouteSelector 与三通道传输层。
public final class CicadaControlClient: @unchecked Sendable {
    public let directory: DeviceDirectory
    public let authorizationStore: AuthorizationStore
    public let routeSelector: RouteSelector
    private let transports: [RouteChannel: any ControlTransporting]

    public init(
        directory: DeviceDirectory,
        authorizationStore: AuthorizationStore,
        routeSelector: RouteSelector,
        http: any HTTPPerforming = URLSessionHTTPPerformer()
    ) {
        self.directory = directory
        self.authorizationStore = authorizationStore
        self.routeSelector = routeSelector
        self.transports = [
            .lan: HTTPControlTransport(channel: .lan, path: "/v1/local/command", http: http),
            .vpn: HTTPControlTransport(channel: .vpn, path: "/v1/local/command", http: http),
            .relay: HTTPControlTransport(channel: .relay, path: "/v1/control/command", http: http),
        ]
    }

    public func execute(
        _ command: ControlCommandRequest,
        isHighRisk: Bool = false
    ) async -> Result<ControlExecutionOutput, ControlTransportError> {
        guard let device = directory.device(for: command.deviceId) else {
            return .failure(.unauthorizedDevice)
        }
        guard let grant = authorizationStore.activeGrant(for: command.deviceId) else {
            directory.update(deviceId: device.deviceId) { record in
                record.isOnline = false
                record.authorizationExpired = true
                record.latencyMs = nil
            }
            return .failure(.unauthorizedDevice)
        }

        if isHighRisk {
            routeSelector.beginHighRiskAction(deviceId: device.deviceId)
        }
        defer {
            if isHighRisk {
                routeSelector.endHighRiskAction(deviceId: device.deviceId)
            }
        }

        let selectedRoute = await routeSelector.selectRoute(for: device)
        guard !Task.isCancelled else { return .failure(.noAvailableRoute) }
        guard var route = selectedRoute, var transport = transports[route.channel]
        else {
            directory.update(deviceId: device.deviceId) { record in
                record.isOnline = false
                record.latencyMs = nil
            }
            return .failure(.noAvailableRoute)
        }

        var result = await transport.send(command, endpoint: route.endpoint, grant: grant)
        // 若当前缓存或高风险锁定通道突发网络不可达/超时（或 Relay 报离线但局域网可达），失效旧通道并尝试切换一次备用可达通道。
        let shouldAttemptFailover: Bool
        switch result {
        case .failure(.networkFailure), .failure(.commandTimeout), .failure(.invalidResponse):
            shouldAttemptFailover = true
        case .failure(.agentUnavailable):
            shouldAttemptFailover = (route.channel == .relay && (device.lanEndpoint != nil || device.vpnEndpoint != nil))
        case .failure(.clockSkew):
            shouldAttemptFailover = false
        default:
            shouldAttemptFailover = false
        }
        var failoverExhausted = false
        // 主动取消的旧查询不应引发通道切换或将设备标记为离线。
        if shouldAttemptFailover && !Task.isCancelled {
            routeSelector.recordRouteFailure(
                deviceId: device.deviceId,
                channel: route.channel,
                endpoint: route.endpoint
            )
            if let fallbackRoute = await routeSelector.selectRoute(
                for: device,
                forceReprobe: true,
                excluding: [route.channel]
            ),
               !Task.isCancelled,
               fallbackRoute.endpoint != route.endpoint || fallbackRoute.channel != route.channel,
               let fallbackTransport = transports[fallbackRoute.channel]
            {
                route = fallbackRoute
                transport = fallbackTransport
                result = await transport.send(command, endpoint: route.endpoint, grant: grant)
                if case .failure = result {
                    failoverExhausted = true
                }
            } else {
                failoverExhausted = true
            }
        }
        switch result {
        case let .success(response):
            if response.ok && !Task.isCancelled {
                directory.update(deviceId: device.deviceId) { record in
                    record.isOnline = true
                    record.authorizationExpired = false
                    record.activeRoute = route.channel
                    record.latencyMs = response.latencyMs ?? route.latencyMs
                    record.lastSeenAt = Date()
                    if let data = response.data, command.command == "status" ||
                        command.command == "work_session_start" || command.command == "work_session_stop" {
                        if let remSecRaw = data["lease_remaining_sec"], let remSec = Int(remSecRaw) {
                            record.leaseMinutes = remSec > 0 ? Int(ceil(Double(remSec) / 60.0)) : 0
                        }
                        if let contRaw = data["continuous"] {
                            record.continuousProtection = (contRaw == "true") && record.leaseMinutes == 0
                        } else if record.leaseMinutes > 0 || command.command == "work_session_stop" {
                            record.continuousProtection = false
                        }
                        if record.formFactor == .macBookPro, data["sleep_hold_state"] == "unavailable" {
                            record.lidCloseGuardEnabled = false
                            record.continuousProtection = false
                        } else if let lidRaw = data["lid_guard_active"] {
                            // 只有守护在保持唤醒时，用户的独立开关仍应显示为关。
                            record.lidCloseGuardEnabled = lidRaw == "true" &&
                                (data["continuous"] != "false" || record.leaseMinutes > 0)
                            if !record.lidCloseGuardEnabled {
                                record.continuousProtection = false
                            }
                        }
                    }
                    if (command.command == "status" || command.command == "sleep_displays"), let data = response.data {
                        if command.command == "status",
                           route.channel != .relay,
                           let update = RelayEndpointNormalizer.SignedUpdate(
                               data, deviceId: device.deviceId, requestId: command.requestId,
                               fingerprint: grant.publicKeyFingerprint
                           ) {
                            record.relayEndpoint = update.endpoint
                            record.relayManagedByMac = true
                        }
                        if let awayRaw = data["away_mode"], let mode = ProtectionVisualMode(rawValue: awayRaw) {
                            record.protectionMode = mode
                        }
                        if let themeRaw = data["shield_theme"], let theme = ShieldMaterialTheme(rawValue: themeRaw) {
                            record.shieldTheme = theme
                        }
                        if let sentryRaw = data["sentry_state"] {
                            record.sentryArmed = (sentryRaw == "running" || sentryRaw == "warning")
                            record.sentryAlarming = (sentryRaw == "warning")
                        }
                    }
                }
            }
            return .success(ControlExecutionOutput(response: response, route: route))
        case let .failure(error):
            guard !Task.isCancelled else { return .failure(error) }
            switch error {
            case .unauthorizedDevice:
                directory.update(deviceId: device.deviceId) { record in
                    record.isOnline = false
                    record.authorizationExpired = true
                    record.latencyMs = nil
                }
            case .commandNotAllowed:
                // 仅单个指令缺少权限，设备本身在线且授权仍有效，绝不能误标为授权失效或离线。
                directory.update(deviceId: device.deviceId) { record in
                    record.isOnline = true
                    record.authorizationExpired = false
                }
            case .agentUnavailable, .noAvailableRoute:
                directory.update(deviceId: device.deviceId) { record in
                    record.isOnline = false
                    record.latencyMs = nil
                }
            case .networkFailure, .commandTimeout:
                if failoverExhausted {
                    directory.update(deviceId: device.deviceId) { record in
                        record.isOnline = false
                        record.latencyMs = nil
                    }
                }
            case .clockSkew, .invalidResponse:
                break
            }
            return .failure(error)
        }
    }
}
