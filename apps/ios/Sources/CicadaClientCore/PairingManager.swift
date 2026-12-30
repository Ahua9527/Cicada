import CryptoKit
import Foundation

/// Bonjour (`_cicada._tcp`) 在局域网中发现的候选 Mac。
///
/// 安全约束：发现仅代表「可见」，绝对不代表「已授权」。
public struct BonjourDiscoveredDevice: Equatable, Identifiable, Sendable {
    public var id: String { deviceId }
    public let deviceId: String
    public let displayName: String
    public let publicKeyFingerprint: String
    public let lanEndpoint: URL
    public let protocolVersion: Int

    public init(
        deviceId: String,
        displayName: String,
        publicKeyFingerprint: String,
        lanEndpoint: URL,
        protocolVersion: Int = 2
    ) {
        self.deviceId = deviceId
        self.displayName = displayName
        self.publicKeyFingerprint = publicKeyFingerprint
        self.lanEndpoint = lanEndpoint
        self.protocolVersion = protocolVersion
    }
}

/// 统一的 Relay URL 规范化器：
/// - 接受 `https://host[:port]`、`wss://host[:port]` 或裸主机名 `host[:port]`；
/// - 统一改写为纯 origin（`https://host[:port]`），剥离 `/health`、`/v1/control/command` 等多余路径与查询串；
/// - 拒绝非 HTTPS（受 iOS ATS 拦截）与 `example.com` / `*.example.com` 占位域名。
public enum RelayEndpointNormalizer {
    public static func normalize(_ raw: String?) -> URL? {
        guard var text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return nil
        }
        let lower = text.lowercased()
        if lower.hasPrefix("wss://") {
            text = "https://" + text.dropFirst("wss://".count)
        } else if !lower.contains("://") {
            text = "https://" + text
        }
        guard let parsed = URLComponents(string: text),
              parsed.scheme?.lowercased() == "https",
              let host = parsed.host?.trimmingCharacters(in: .whitespacesAndNewlines),
              !host.isEmpty
        else {
            return nil
        }
        let lowerHost = host.lowercased()
        if lowerHost == "example.com" || lowerHost.hasSuffix(".example.com") {
            return nil
        }
        var origin = URLComponents()
        origin.scheme = "https"
        origin.host = host
        origin.port = parsed.port
        return origin.url
    }

    /// 未签名或验签失败时维持现状，只有签过名的空地址才能关闭远程连接。
    struct SignedUpdate {
        let endpoint: URL?

        init?(_ fields: [String: Any], deviceId: String, requestId: String, fingerprint: String) {
            guard let address = fields["relay_url"] as? String,
                  let key = fields["relay_public_key"] as? String,
                  let signature = fields["relay_signature"] as? String,
                  fingerprint.count == 64,
                  HTTPHealthRouteProber.verifyMacSignature(
                      message: "cicada-relay-url-v1|\(deviceId)|\(requestId)|\(address)",
                      publicKeyBase64: key, expectedFingerprint: fingerprint, signatureBase64: signature
                  )
            else { return nil }
            endpoint = RelayEndpointNormalizer.normalize(address)
            guard address.isEmpty || endpoint != nil else { return nil }
        }
    }
}

/// 扫描 Mac 本机展示的二维码 / 粘贴短码得到的配对凭证载荷。
public struct PairingPassPayload: Equatable, Sendable {
    public let deviceId: String
    public let displayName: String
    public let formFactor: MacFormFactor
    public let publicKeyFingerprint: String
    public let pairingCode: String
    public let relayEndpoint: URL?
    public let lanEndpoint: URL?
    public let vpnEndpoint: URL?

    public init(
        deviceId: String,
        displayName: String,
        formFactor: MacFormFactor = .macBookPro,
        publicKeyFingerprint: String,
        pairingCode: String,
        relayEndpoint: URL? = nil,
        lanEndpoint: URL? = nil,
        vpnEndpoint: URL? = nil
    ) {
        self.deviceId = deviceId
        self.displayName = displayName
        self.formFactor = formFactor
        self.publicKeyFingerprint = publicKeyFingerprint
        self.pairingCode = pairingCode
        self.relayEndpoint = relayEndpoint
        self.lanEndpoint = lanEndpoint
        self.vpnEndpoint = vpnEndpoint
    }

    /// 解析 `cicada://pair?device=MAC_...&name=...&fp=...&code=482-910&relay=...&model=macbook_pro`
    public static func parse(uri: String) -> PairingPassPayload? {
        guard let components = URLComponents(string: uri),
              components.scheme == "cicada",
              components.host == "pair"
        else {
            return nil
        }
        let items = Dictionary(
            (components.queryItems ?? []).compactMap { item -> (String, String)? in
                guard let value = item.value, !value.isEmpty else { return nil }
                return (item.name, value)
            },
            uniquingKeysWith: { _, last in last }
        )
        guard let deviceId = items["device"],
              BonjourDeviceBrowser.isValidMacDeviceId(deviceId),
              let fp = items["fp"], fp.count >= 8,
              let code = items["code"], code.count >= 6
        else {
            return nil
        }

        let name = items["name"] ?? "Mac"
        let formFactor = items["model"].flatMap(MacFormFactor.init(rawValue:)) ?? .macBookPro
        let relayURL = RelayEndpointNormalizer.normalize(items["relay"])
        let lanURL = items["lan"].flatMap(URL.init(string:))
        let vpnURL = items["vpn"].flatMap(URL.init(string:))

        return PairingPassPayload(
            deviceId: deviceId,
            displayName: name,
            formFactor: formFactor,
            publicKeyFingerprint: fp,
            pairingCode: code,
            relayEndpoint: relayURL,
            lanEndpoint: lanURL,
            vpnEndpoint: vpnURL
        )
    }
}

public enum PairingError: Error, Equatable {
    case invalidPairingURI
    case lanRequiredForFirstPairing
    case wrongPairingCode
    case rateLimited
    case networkUnreachable
    case fingerprintMismatch
    case confirmationRejected
    case approvalTimedOut
    case storageFailed

    public var localizedChineseDescription: String {
        switch self {
        case .invalidPairingURI:
            return "配对码无效，请重新扫码"
        case .lanRequiredForFirstPairing:
            return "首次配对需与电脑在同一 Wi-Fi，请确认网络后重新扫码"
        case .wrongPairingCode:
            return "配对码错误或已过期，请核对电脑端最新 6 位数字"
        case .rateLimited:
            return "尝试次数过多，请等待电脑端重新生成配对码后再试"
        case .networkUnreachable:
            return "无法连接到电脑，请确认手机与电脑在同一 Wi-Fi 且后台服务已开启"
        case .fingerprintMismatch:
            return "设备校验未通过，已停止连接"
        case .confirmationRejected:
            return "电脑端未通过本次连接请求，请在电脑上点「允许连接」"
        case .approvalTimedOut:
            return "等待电脑确认超时，请在电脑上点「允许连接」后重试"
        case .storageFailed:
            return "保存连接信息失败，请重试"
        }
    }
}

public struct PairingConfirmationOutcome: Equatable, Sendable {
    public let grant: DeviceAuthorizationGrant
    public let relayEndpoint: URL?
    public let relayManagedByMac: Bool
    public let formFactor: MacFormFactor?

    public init(
        grant: DeviceAuthorizationGrant,
        relayEndpoint: URL? = nil,
        relayManagedByMac: Bool = false,
        formFactor: MacFormFactor? = nil
    ) {
        self.grant = grant
        self.relayEndpoint = relayEndpoint
        self.relayManagedByMac = relayManagedByMac
        self.formFactor = formFactor
    }
}

public typealias PairingConfirmationHandler = @Sendable (PairingPassPayload) async -> Result<DeviceAuthorizationGrant, PairingError>
public typealias RichPairingConfirmationHandler = @Sendable (PairingPassPayload) async -> Result<PairingConfirmationOutcome, PairingError>

/// 配对管理器：严格隔离「局域网发现」与「显式配对授权」。
public final class PairingManager: @unchecked Sendable {
    private let lock = NSLock()
    private let directory: DeviceDirectory
    private let authorizationStore: AuthorizationStore
    private var discovered: [String: BonjourDiscoveredDevice] = [:]
    private var sortedDiscoveredCache: [BonjourDiscoveredDevice]?

    public init(directory: DeviceDirectory, authorizationStore: AuthorizationStore) {
        self.directory = directory
        self.authorizationStore = authorizationStore
    }

    /// 记录 Bonjour 发现的局域网设备：绝不创建授权，也不会自动加入可控制设备列表。
    public func recordDiscoveredDevice(_ device: BonjourDiscoveredDevice) {
        lock.lock()
        if discovered[device.deviceId] != device {
            discovered[device.deviceId] = device
            sortedDiscoveredCache = nil
        }
        lock.unlock()
    }

    public func removeDiscoveredDevice(deviceId: String) {
        lock.lock()
        if discovered.removeValue(forKey: deviceId) != nil {
            sortedDiscoveredCache = nil
        }
        lock.unlock()
    }

    /// 单次加锁原子替换局域网发现列表；若内容未变则免重排并直接返回缓存快照。
    @discardableResult
    public func replaceDiscoveredDevices(
        _ devices: [BonjourDiscoveredDevice]
    ) -> (changed: Bool, devices: [BonjourDiscoveredDevice]) {
        var nextMap: [String: BonjourDiscoveredDevice] = Dictionary(minimumCapacity: devices.count)
        for device in devices {
            nextMap[device.deviceId] = device
        }
        return lock.withLock {
            if discovered == nextMap {
                if let cached = sortedDiscoveredCache {
                    return (false, cached)
                }
                let sorted = Self.sortDiscovered(discovered.values)
                sortedDiscoveredCache = sorted
                return (false, sorted)
            }
            discovered = nextMap
            let sorted = Self.sortDiscovered(nextMap.values)
            sortedDiscoveredCache = sorted
            return (true, sorted)
        }
    }

    public var discoveredDevices: [BonjourDiscoveredDevice] {
        lock.lock()
        defer { lock.unlock() }
        if let cached = sortedDiscoveredCache {
            return cached
        }
        let sorted = Self.sortDiscovered(discovered.values)
        sortedDiscoveredCache = sorted
        return sorted
    }

    private static func sortDiscovered(
        _ values: Dictionary<String, BonjourDiscoveredDevice>.Values
    ) -> [BonjourDiscoveredDevice] {
        values.sorted { lhs, rhs in
            if lhs.displayName != rhs.displayName {
                return lhs.displayName < rhs.displayName
            }
            return lhs.deviceId < rhs.deviceId
        }
    }

    public func isAuthorized(deviceId: String) -> Bool {
        // 必须同时具备有效 Keychain 授权与本机设备目录记录，避免卸装重装后残留 Keychain 导致雷达页误显示「已连接」。
        authorizationStore.activeGrant(for: deviceId) != nil && directory.device(for: deviceId) != nil
    }

    /// 只有经过短码/二维码 + Mac 侧确认返回有效 grant 后，才会写入 Keychain 与设备目录。
    public func completePairing(
        pass: PairingPassPayload,
        confirm: PairingConfirmationHandler
    ) async -> Result<MacDeviceRecord, PairingError> {
        await completePairingWithMetadata(pass: pass) { payload in
            let res = await confirm(payload)
            return res.map { PairingConfirmationOutcome(grant: $0) }
        }
    }

    public func completePairingWithMetadata(
        pass: PairingPassPayload,
        confirm: RichPairingConfirmationHandler
    ) async -> Result<MacDeviceRecord, PairingError> {
        let result = await confirm(pass)
        switch result {
        case let .failure(error):
            return .failure(error)
        case let .success(outcome):
            let grant = outcome.grant
            guard grant.deviceId == pass.deviceId,
                  RouteSelector.fingerprintMatches(expected: pass.publicKeyFingerprint, observed: grant.publicKeyFingerprint)
            else {
                return .failure(.fingerprintMismatch)
            }
            do {
                try authorizationStore.save(grant)
            } catch {
                return .failure(.storageFailed)
            }

            let existing = directory.device(for: pass.deviceId)
            let discoveredLan = lock.withLock { discovered[pass.deviceId]?.lanEndpoint }
            let resolvedLan = pass.lanEndpoint ?? discoveredLan ?? existing?.lanEndpoint
            let resolvedVpn = pass.vpnEndpoint ?? existing?.vpnEndpoint
            let resolvedRelay = outcome.relayManagedByMac
                ? outcome.relayEndpoint
                : pass.relayEndpoint ?? outcome.relayEndpoint ?? existing?.relayEndpoint
            let resolvedFormFactor = outcome.formFactor ?? existing?.formFactor ?? pass.formFactor

            let record = MacDeviceRecord(
                deviceId: pass.deviceId,
                displayName: pass.displayName,
                formFactor: resolvedFormFactor,
                publicKeyFingerprint: grant.publicKeyFingerprint,
                lanEndpoint: resolvedLan,
                vpnEndpoint: resolvedVpn,
                relayEndpoint: resolvedRelay,
                relayManagedByMac: outcome.relayManagedByMac,
                isOnline: true,
                authorizationExpired: false,
                activeRoute: resolvedLan != nil ? .lan : (resolvedVpn != nil ? .vpn : .relay),
                protectionMode: existing?.protectionMode ?? .awake,
                shieldTheme: existing?.shieldTheme ?? .sheerSilk,
                leaseMinutes: existing?.leaseMinutes ?? 0,
                continuousProtection: existing?.continuousProtection ?? false,
                lidCloseGuardEnabled: existing?.lidCloseGuardEnabled ?? false,
                sentryArmed: existing?.sentryArmed ?? false,
                lastSeenAt: Date()
            )
            directory.upsertAndSelect(record)
            return .success(record)
        }
    }

    public func revokeDevice(deviceId: String) throws {
        try authorizationStore.revoke(deviceId: deviceId)
        directory.remove(deviceId: deviceId)
    }
}

/// 真实局域网两步配对握手客户端（对接 Mac `LocalControlServer` 的 `/v1/local/pair` 与 `/v1/local/pair/status`）。
public struct LocalHTTPPairingClient: Sendable {
    private static let persistentClientIdKey = "cicada.ios.pairing.clientId"

    /// 为当前手机安装实例生成并持久化唯一稳定 `clientId`，避免每次重配对在 Mac 端残留重复设备。
    public static func persistentClientId(userDefaults: UserDefaults = .standard) -> String {
        if let existing = userDefaults.string(forKey: persistentClientIdKey), !existing.isEmpty {
            return existing
        }
        let generated = "ios-\(UUID().uuidString.lowercased())"
        userDefaults.set(generated, forKey: persistentClientIdKey)
        return generated
    }

    private let http: any HTTPPerforming
    private let clientId: String
    private let clientName: String
    private let maxPollAttempts: Int
    private let pollIntervalNanoseconds: UInt64
    private let longPollWaitMs: Int

    public init(
        http: any HTTPPerforming = URLSessionHTTPPerformer(),
        clientId: String = LocalHTTPPairingClient.persistentClientId(),
        clientName: String = "iPhone",
        maxPollAttempts: Int = 90,
        pollIntervalNanoseconds: UInt64 = 1_000_000_000,
        longPollWaitMs: Int = 15_000
    ) {
        self.http = http
        self.clientId = clientId
        self.clientName = clientName
        self.maxPollAttempts = max(1, maxPollAttempts)
        self.pollIntervalNanoseconds = pollIntervalNanoseconds
        self.longPollWaitMs = max(0, longPollWaitMs)
    }

    public func confirm(pass: PairingPassPayload, fallbackEndpoint: URL? = nil) async -> Result<DeviceAuthorizationGrant, PairingError> {
        let outcome = await confirmWithMetadata(pass: pass, fallbackEndpoint: fallbackEndpoint)
        return outcome.map(\.grant)
    }

    public func confirmWithMetadata(
        pass: PairingPassPayload,
        fallbackEndpoint: URL? = nil
    ) async -> Result<PairingConfirmationOutcome, PairingError> {
        guard let baseURL = pass.lanEndpoint ?? pass.vpnEndpoint ?? fallbackEndpoint else {
            return .failure(.lanRequiredForFirstPairing)
        }

        let ephemeralPrivateKey = Curve25519.KeyAgreement.PrivateKey()
        var submitReq = URLRequest(url: baseURL.appendingPathComponent("v1/local/pair"))
        submitReq.httpMethod = "POST"
        submitReq.timeoutInterval = 6
        submitReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let submitBody: [String: Any] = [
            "client_id": clientId,
            "client_name": clientName,
            "pairing_code": pass.pairingCode,
            "client_ephemeral_public_key": ephemeralPrivateKey.publicKey.rawRepresentation.base64EncodedString(),
        ]
        guard let encoded = try? JSONSerialization.data(withJSONObject: submitBody) else {
            return .failure(.invalidPairingURI)
        }
        submitReq.httpBody = encoded

        let requestId: String
        do {
            let (data, response) = try await http.perform(submitReq)
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            if response.statusCode == 429 || (obj?["code"] as? String) == "pairing_rate_limited" {
                return .failure(.rateLimited)
            }
            if response.statusCode == 403 || (obj?["code"] as? String) == "pairing_code_invalid" {
                return .failure(.wrongPairingCode)
            }
            guard (200 ... 202).contains(response.statusCode),
                  let obj,
                  let id = obj["pairing_request_id"] as? String, !id.isEmpty
            else {
                return .failure(.confirmationRejected)
            }
            if let observedFp = obj["public_key_fingerprint"] as? String,
               !RouteSelector.fingerprintMatches(expected: pass.publicKeyFingerprint, observed: observedFp)
            {
                return .failure(.fingerprintMismatch)
            }
            requestId = id
        } catch {
            return .failure(.networkUnreachable)
        }

        let normalizedCode = pass.pairingCode.filter(\.isNumber)
        let effectivePairingCode = normalizedCode.isEmpty ? pass.pairingCode : normalizedCode
        var consecutiveNetworkErrors = 0

        let pollTimeout: TimeInterval = longPollWaitMs > 0
            ? max(20.0, Double(longPollWaitMs) / 1000.0 + 5.0)
            : 5.0
        let overallDeadline: Date? = pollIntervalNanoseconds > 0
            ? Date().addingTimeInterval(
                max(
                    Double(maxPollAttempts) * (Double(pollIntervalNanoseconds) / 1_000_000_000.0),
                    pollTimeout
                )
            )
            : nil

        // Poll Mac local confirmation until approved, rejected, or timed out.
        // 支持 `wait_ms` 长轮询（新版 Mac 即刻唤醒），同时完全兼容旧版 Mac 立即返回 `202 pending` 的退避轮询。
        for attempt in 0 ..< maxPollAttempts {
            if Task.isCancelled {
                return .failure(.confirmationRejected)
            }
            if let overallDeadline, attempt > 0, Date() >= overallDeadline {
                return .failure(.approvalTimedOut)
            }
            var components = URLComponents(url: baseURL.appendingPathComponent("v1/local/pair/status"), resolvingAgainstBaseURL: false)
            var queryItems = [URLQueryItem(name: "request_id", value: requestId)]
            if longPollWaitMs > 0 {
                queryItems.append(URLQueryItem(name: "wait_ms", value: String(longPollWaitMs)))
            }
            components?.queryItems = queryItems
            guard let pollURL = components?.url else { return .failure(.invalidPairingURI) }

            var pollReq = URLRequest(url: pollURL)
            pollReq.httpMethod = "GET"
            pollReq.cachePolicy = .reloadIgnoringLocalCacheData
            pollReq.timeoutInterval = pollTimeout
            pollReq.setValue(effectivePairingCode, forHTTPHeaderField: "X-Pairing-Code")

            let pollStarted = Date()
            do {
                let (data, response) = try await http.perform(pollReq)
                consecutiveNetworkErrors = 0
                if response.statusCode == 202 {
                    if let overallDeadline, Date() >= overallDeadline {
                        return .failure(.approvalTimedOut)
                    }
                    let serverHeldLongPoll = longPollWaitMs > 0 && Date().timeIntervalSince(pollStarted) >= 0.5
                    if attempt + 1 < maxPollAttempts, pollIntervalNanoseconds > 0, !serverHeldLongPoll {
                        try? await Task.sleep(nanoseconds: pollIntervalNanoseconds)
                    }
                    continue
                }
                if response.statusCode == 200,
                   let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                   obj["status"] as? String == "approved",
                   let grantId = obj["grant_id"] as? String,
                   let observedFp = obj["public_key_fingerprint"] as? String
                {
                    guard RouteSelector.fingerprintMatches(expected: pass.publicKeyFingerprint, observed: observedFp) else {
                        return .failure(.fingerprintMismatch)
                    }
                    let resolvedToken: String?
                    if let encryptedB64 = obj["encrypted_token"] as? String,
                       let serverEphB64 = obj["server_ephemeral_public_key"] as? String
                    {
                        resolvedToken = Self.decryptToken(
                            sealedBoxBase64: encryptedB64,
                            serverEphemeralPublicKeyBase64: serverEphB64,
                            clientPrivateKey: ephemeralPrivateKey,
                            pairingCode: pass.pairingCode
                        )
                    } else {
                        resolvedToken = obj["token"] as? String
                    }

                    guard let token = resolvedToken, !token.isEmpty else {
                        return .failure(.confirmationRejected)
                    }
                    let expiresMs = (obj["expires_at"] as? NSNumber)?.doubleValue ?? (Date().timeIntervalSince1970 * 1000 + 30 * 86_400_000)
                    let grant = DeviceAuthorizationGrant(
                        grantId: grantId,
                        deviceId: pass.deviceId,
                        publicKeyFingerprint: observedFp,
                        bearerToken: token,
                        scopes: ClientScope.allCases,
                        expiresAt: Date(timeIntervalSince1970: expiresMs / 1000.0)
                    )
                    // Bonjour 只广播前缀。上面已核对前缀，此处用配对响应里的完整指纹验签。
                    let update = RelayEndpointNormalizer.SignedUpdate(
                        obj, deviceId: pass.deviceId, requestId: requestId, fingerprint: observedFp
                    )
                    let serverModel = (obj["model"] as? String).flatMap(MacFormFactor.init(rawValue:))
                    return .success(PairingConfirmationOutcome(
                        grant: grant,
                        relayEndpoint: update?.endpoint,
                        relayManagedByMac: update != nil,
                        formFactor: serverModel
                    ))
                }
                return .failure(.confirmationRejected)
            } catch {
                if Task.isCancelled {
                    return .failure(.confirmationRejected)
                }
                consecutiveNetworkErrors += 1
                if consecutiveNetworkErrors >= 3 {
                    return .failure(.networkUnreachable)
                }
                if attempt + 1 < maxPollAttempts, pollIntervalNanoseconds > 0 {
                    try? await Task.sleep(nanoseconds: pollIntervalNanoseconds)
                }
            }
        }
        return .failure(.approvalTimedOut)
    }

    public static func decryptToken(
        sealedBoxBase64: String,
        serverEphemeralPublicKeyBase64: String,
        clientPrivateKey: Curve25519.KeyAgreement.PrivateKey,
        pairingCode: String
    ) -> String? {
        guard let combined = Data(base64Encoded: sealedBoxBase64),
              let serverRaw = Data(base64Encoded: serverEphemeralPublicKeyBase64),
              let serverPub = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: serverRaw),
              let shared = try? clientPrivateKey.sharedSecretFromKeyAgreement(with: serverPub),
              let box = try? AES.GCM.SealedBox(combined: combined)
        else { return nil }

        let normalizedCode = pairingCode.filter(\.isNumber)
        let symKey = shared.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: Data(normalizedCode.utf8),
            sharedInfo: Data("cicada-pair-token-v1".utf8),
            outputByteCount: 32
        )
        guard let plain = try? AES.GCM.open(box, using: symKey) else { return nil }
        return String(data: plain, encoding: .utf8)
    }
}
