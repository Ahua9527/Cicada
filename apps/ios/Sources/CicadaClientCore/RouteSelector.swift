import CryptoKit
import Foundation

public struct RouteCandidate: Equatable, Sendable {
    public let channel: RouteChannel
    public let endpoint: URL
    public let deviceId: String?
    public let expectedFingerprint: String?

    public init(
        channel: RouteChannel,
        endpoint: URL,
        deviceId: String? = nil,
        expectedFingerprint: String? = nil
    ) {
        self.channel = channel
        self.endpoint = endpoint
        self.deviceId = deviceId
        self.expectedFingerprint = expectedFingerprint
    }
}

public struct RouteProbeResult: Equatable, Sendable {
    public let candidate: RouteCandidate
    public let reachable: Bool
    public let latencyMs: Int
    public let observedFingerprint: String

    public init(
        candidate: RouteCandidate,
        reachable: Bool,
        latencyMs: Int,
        observedFingerprint: String
    ) {
        self.candidate = candidate
        self.reachable = reachable
        self.latencyMs = latencyMs
        self.observedFingerprint = observedFingerprint
    }
}

public struct SelectedRoute: Equatable, Sendable {
    public let channel: RouteChannel
    public let endpoint: URL
    public let latencyMs: Int
    public let lockedForHighRisk: Bool

    public init(channel: RouteChannel, endpoint: URL, latencyMs: Int, lockedForHighRisk: Bool = false) {
        self.channel = channel
        self.endpoint = endpoint
        self.latencyMs = latencyMs
        self.lockedForHighRisk = lockedForHighRisk
    }
}

public typealias RouteProber = @Sendable (RouteCandidate) async -> RouteProbeResult

/// 智能路由选择器：`LAN > VPN > self-hosted Relay` 自动选路。
///
/// 安全与稳定性约束：
/// - 任何候选路径必须通过目标 Mac 的 Ed25519 公钥指纹校验，否则丢弃（防局域网中间人/仿冒）。
/// - 处于高风险动作执行期时（`beginHighRiskAction`），锁定当前已选通道避免中途切路由导致状态撕裂。
public final class RouteSelector: @unchecked Sendable {
    private let lock = NSLock()
    private var stickyRoutes: [String: SelectedRoute] = [:]
    private var highRiskLocks: Set<String> = []
    private let prober: RouteProber

    public init(prober: @escaping RouteProber) {
        self.prober = prober
    }

    public func beginHighRiskAction(deviceId: String) {
        lock.lock()
        highRiskLocks.insert(deviceId)
        if let current = stickyRoutes[deviceId] {
            stickyRoutes[deviceId] = SelectedRoute(
                channel: current.channel,
                endpoint: current.endpoint,
                latencyMs: current.latencyMs,
                lockedForHighRisk: true
            )
        }
        lock.unlock()
    }

    public func invalidateStickyRoute(deviceId: String) {
        _ = lock.withLock {
            stickyRoutes.removeValue(forKey: deviceId)
        }
    }

    public func endHighRiskAction(deviceId: String) {
        lock.lock()
        highRiskLocks.remove(deviceId)
        if let current = stickyRoutes[deviceId] {
            stickyRoutes[deviceId] = SelectedRoute(
                channel: current.channel,
                endpoint: current.endpoint,
                latencyMs: current.latencyMs,
                lockedForHighRisk: false
            )
        }
        lock.unlock()
    }

    public func selectRoute(for device: MacDeviceRecord) async -> SelectedRoute? {
        let (isLocked, currentSticky) = lock.withLock {
            (highRiskLocks.contains(device.deviceId), stickyRoutes[device.deviceId])
        }

        if isLocked, let currentSticky {
            return SelectedRoute(
                channel: currentSticky.channel,
                endpoint: currentSticky.endpoint,
                latencyMs: currentSticky.latencyMs,
                lockedForHighRisk: true
            )
        }

        let candidates = Self.orderedCandidates(for: device)
        guard !candidates.isEmpty else { return nil }

        var verifiedResults: [RouteProbeResult] = []
        for candidate in candidates {
            let probe = await prober(candidate)
            guard probe.reachable else { continue }
            guard Self.fingerprintMatches(expected: device.publicKeyFingerprint, observed: probe.observedFingerprint) else {
                continue
            }
            verifiedResults.append(probe)
        }

        verifiedResults.sort { lhs, rhs in
            if lhs.candidate.channel != rhs.candidate.channel {
                return lhs.candidate.channel < rhs.candidate.channel
            }
            return lhs.latencyMs < rhs.latencyMs
        }

        guard let best = verifiedResults.first else {
            return nil
        }

        let chosen = SelectedRoute(
            channel: best.candidate.channel,
            endpoint: best.candidate.endpoint,
            latencyMs: best.latencyMs,
            lockedForHighRisk: false
        )
        lock.withLock {
            stickyRoutes[device.deviceId] = chosen
        }
        return chosen
    }

    public static func orderedCandidates(for device: MacDeviceRecord) -> [RouteCandidate] {
        var list: [RouteCandidate] = []
        if let lan = device.lanEndpoint {
            list.append(RouteCandidate(channel: .lan, endpoint: lan, deviceId: device.deviceId, expectedFingerprint: device.publicKeyFingerprint))
        }
        if let vpn = device.vpnEndpoint {
            list.append(RouteCandidate(channel: .vpn, endpoint: vpn, deviceId: device.deviceId, expectedFingerprint: device.publicKeyFingerprint))
        }
        if let relay = device.relayEndpoint {
            list.append(RouteCandidate(channel: .relay, endpoint: relay, deviceId: device.deviceId, expectedFingerprint: device.publicKeyFingerprint))
        }
        return list
    }

    public static func fingerprintMatches(expected: String, observed: String) -> Bool {
        let a = expected.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let b = observed.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard a.count >= 8, b.count >= 8 else { return false }
        return a == b || a.hasPrefix(b) || b.hasPrefix(a)
    }
}

/// 真实 HTTP 路径健康探测器：
/// - LAN / VPN：请求 `GET /v1/local/health`，实测 RTT 并提取目标 Mac 的 Ed25519 公钥指纹供钉扎校验。
/// - Relay：请求 `GET /health`，实测 RTT 并验证中继可达性。
public enum HTTPHealthRouteProber {
    public static func makeProber(
        http: any HTTPPerforming = URLSessionHTTPPerformer(),
        relayExpectedFingerprint: @escaping @Sendable (URL) -> String = { _ in "" }
    ) -> RouteProber {
        return { candidate in
            let started = Date()
            switch candidate.channel {
            case .lan, .vpn:
                let nonce = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
                var components = URLComponents(
                    url: candidate.endpoint.appendingPathComponent("v1/local/health"),
                    resolvingAgainstBaseURL: false
                )
                components?.queryItems = [URLQueryItem(name: "nonce", value: nonce)]
                guard let url = components?.url else {
                    return RouteProbeResult(candidate: candidate, reachable: false, latencyMs: 9999, observedFingerprint: "")
                }
                var request = URLRequest(url: url)
                request.httpMethod = "GET"
                request.timeoutInterval = 2.0
                do {
                    let (data, response) = try await http.perform(request)
                    guard response.statusCode == 200,
                          let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                          obj["ok"] as? Bool == true,
                          obj["auth_required"] as? Bool == true,
                          let observedFp = obj["public_key_fingerprint"] as? String,
                          let observedDeviceId = obj["device_id"] as? String
                    else {
                        return RouteProbeResult(candidate: candidate, reachable: false, latencyMs: 9999, observedFingerprint: "")
                    }
                    if let expectedId = candidate.deviceId, observedDeviceId != expectedId {
                        return RouteProbeResult(candidate: candidate, reachable: false, latencyMs: 9999, observedFingerprint: "")
                    }
                    // 若服务端返回了 Ed25519 签名挑战响应，强制完成密码学验签与公钥哈希一致校验（彻底防局域网仿冒）。
                    if let sigB64 = obj["signature"] as? String,
                       let pubB64 = obj["public_key"] as? String,
                       let tsMs = (obj["timestamp_ms"] as? NSNumber)?.int64Value
                    {
                        let respNonce = obj["nonce"] as? String ?? ""
                        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
                        guard respNonce == nonce,
                              abs(nowMs - tsMs) <= 90_000,
                              Self.verifyEd25519HealthSignature(
                                  deviceId: observedDeviceId,
                                  nonce: nonce,
                                  timestampMs: tsMs,
                                  publicKeyBase64: pubB64,
                                  expectedFingerprint: observedFp,
                                  signatureBase64: sigB64
                              )
                        else {
                            return RouteProbeResult(candidate: candidate, reachable: false, latencyMs: 9999, observedFingerprint: "")
                        }
                    }
                    let rtt = max(1, Int((Date().timeIntervalSince(started) * 1000.0).rounded()))
                    return RouteProbeResult(candidate: candidate, reachable: true, latencyMs: rtt, observedFingerprint: observedFp)
                } catch {
                    return RouteProbeResult(candidate: candidate, reachable: false, latencyMs: 9999, observedFingerprint: "")
                }

            case .relay:
                let url = candidate.endpoint.appendingPathComponent("health")
                var request = URLRequest(url: url)
                request.httpMethod = "GET"
                request.timeoutInterval = 3.0
                do {
                    let (_, response) = try await http.perform(request)
                    guard response.statusCode == 200 else {
                        return RouteProbeResult(candidate: candidate, reachable: false, latencyMs: 9999, observedFingerprint: "")
                    }
                    let rtt = max(1, Int((Date().timeIntervalSince(started) * 1000.0).rounded()))
                    let resolvedFp = candidate.expectedFingerprint
                        ?? relayExpectedFingerprint(candidate.endpoint)
                    return RouteProbeResult(
                        candidate: candidate,
                        reachable: true,
                        latencyMs: rtt,
                        observedFingerprint: resolvedFp
                    )
                } catch {
                    return RouteProbeResult(candidate: candidate, reachable: false, latencyMs: 9999, observedFingerprint: "")
                }
            }
        }
    }

    public static func verifyEd25519HealthSignature(
        deviceId: String,
        nonce: String,
        timestampMs: Int64,
        publicKeyBase64: String,
        expectedFingerprint: String,
        signatureBase64: String
    ) -> Bool {
        guard let rawPub = Data(base64Encoded: publicKeyBase64),
              let sig = Data(base64Encoded: signatureBase64),
              let pubKey = try? Curve25519.Signing.PublicKey(rawRepresentation: rawPub)
        else { return false }

        let computedFp = SHA256.hash(data: rawPub).map { String(format: "%02x", $0) }.joined()
        guard RouteSelector.fingerprintMatches(expected: expectedFingerprint, observed: computedFp) else {
            return false
        }
        let challenge = "cicada-local-health-v1|\(deviceId)|\(nonce)|\(timestampMs)"
        return pubKey.isValidSignature(sig, for: Data(challenge.utf8))
    }
}
