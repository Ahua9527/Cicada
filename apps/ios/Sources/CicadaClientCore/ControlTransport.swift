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
    public let command: String?
    public let message: String?
    public let code: String?
    public let error: String?
    public let data: [String: String]?
    public let latencyMs: Int?

    enum CodingKeys: String, CodingKey {
        case ok, command, message, code, error, data
        case latencyMs = "latency_ms"
    }

    public init(
        ok: Bool,
        command: String? = nil,
        message: String? = nil,
        code: String? = nil,
        error: String? = nil,
        data: [String: String]? = nil,
        latencyMs: Int? = nil
    ) {
        self.ok = ok
        self.command = command
        self.message = message
        self.code = code
        self.error = error
        self.data = data
        self.latencyMs = latencyMs
    }
}

public enum ControlTransportError: Error, Equatable {
    case unauthorizedDevice
    case noAvailableRoute
    case agentUnavailable
    case networkFailure(String)
    case invalidResponse

    public var localizedChineseDescription: String {
        switch self {
        case .unauthorizedDevice:
            return "连接已失效，请重新扫码配对"
        case .noAvailableRoute:
            return "无法连接，请确认电脑在线"
        case .agentUnavailable:
            return "电脑当前离线，请唤醒后再试"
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
    private let session: URLSession

    public init(session: URLSession = .shared) {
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
        request.timeoutInterval = 8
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
            if httpResponse.statusCode == 401 || httpResponse.statusCode == 403 {
                return .failure(.unauthorizedDevice)
            }
            let decoded = try JSONDecoder().decode(ControlCommandResponse.self, from: data)
            if !decoded.ok && decoded.code == "agent_unavailable" {
                return .failure(.agentUnavailable)
            }
            return .success(decoded)
        } catch let error as ControlTransportError {
            return .failure(error)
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
        let bodyHashHex = SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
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

        guard let route = await routeSelector.selectRoute(for: device),
              let transport = transports[route.channel]
        else {
            directory.update(deviceId: device.deviceId) { record in
                record.isOnline = false
                record.latencyMs = nil
            }
            return .failure(.noAvailableRoute)
        }

        let result = await transport.send(command, endpoint: route.endpoint, grant: grant)
        switch result {
        case let .success(response):
            directory.update(deviceId: device.deviceId) { record in
                record.isOnline = true
                record.authorizationExpired = false
                record.activeRoute = route.channel
                record.latencyMs = response.latencyMs ?? route.latencyMs
                record.lastSeenAt = Date()
                if let sessionId = response.data?["test_session_id"], !sessionId.isEmpty {
                    record.activeTestSessionId = sessionId
                    let state = response.data?["state"]
                    switch state {
                    case "passed":
                        record.testProgressFraction = 1.0
                    case "failed", "cancelled":
                        record.testProgressFraction = 0.0
                    default:
                        record.testProgressFraction = max(record.testProgressFraction, 0.25)
                    }
                }
                if command.command == "status", let data = response.data {
                    if let awayRaw = data["away_mode"], let mode = ProtectionVisualMode(rawValue: awayRaw) {
                        record.protectionMode = mode
                    }
                    if let themeRaw = data["shield_theme"], let theme = ShieldMaterialTheme(rawValue: themeRaw) {
                        record.shieldTheme = theme
                    }
                    if let lidRaw = data["lid_guard_active"] {
                        record.lidCloseGuardEnabled = (lidRaw == "true")
                    }
                    if let sentryRaw = data["sentry_state"] {
                        record.sentryArmed = (sentryRaw == "running" || sentryRaw == "warning")
                    }
                    if let remSecRaw = data["lease_remaining_sec"], let remSec = Int(remSecRaw), remSec > 0 {
                        record.leaseMinutes = max(15, Int(ceil(Double(remSec) / 60.0)))
                    }
                    if let activeTestId = data["active_test_session_id"], !activeTestId.isEmpty {
                        record.activeTestSessionId = activeTestId
                        let testState = data["active_test_state"]
                        if testState == "running" || testState == "queued" {
                            record.testProgressFraction = max(record.testProgressFraction, 0.35)
                        } else if testState == "passed" {
                            record.testProgressFraction = 1.0
                        }
                    }
                }
            }
            return .success(ControlExecutionOutput(response: response, route: route))
        case let .failure(error):
            if error == .unauthorizedDevice {
                directory.update(deviceId: device.deviceId) { record in
                    record.isOnline = false
                    record.authorizationExpired = true
                    record.latencyMs = nil
                }
            } else if error == .agentUnavailable || error == .noAvailableRoute {
                directory.update(deviceId: device.deviceId) { record in
                    record.isOnline = false
                    record.latencyMs = nil
                }
            }
            return .failure(error)
        }
    }
}
