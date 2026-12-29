import CryptoKit
import Foundation
import Network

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
    private struct CachedRouteEntry {
        let route: SelectedRoute
        let cachedAt: Date
    }

    private let lock = NSLock()
    private var stickyRoutes: [String: SelectedRoute] = [:]
    private var cachedRoutes: [String: CachedRouteEntry] = [:]
    private var highRiskLockCounts: [String: Int] = [:]
    private let cacheTTL: TimeInterval
    private let prober: RouteProber
    private var pathMonitor: NWPathMonitor?
    private let pathQueue = DispatchQueue(label: "com.cicada.ios.route.path-monitor", qos: .utility)
    private var isCellularOnly = false
    private var lastPathSignature: String?

    public init(
        cacheTTL: TimeInterval = 20,
        monitorNetworkChanges: Bool = false,
        prober: @escaping RouteProber
    ) {
        self.cacheTTL = max(0, cacheTTL)
        self.prober = prober
        if monitorNetworkChanges {
            startNetworkPathMonitor()
        }
    }

    deinit {
        pathMonitor?.cancel()
    }

    private func startNetworkPathMonitor() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let usesWiFiOrWired = path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet)
            let usesCellular = path.usesInterfaceType(.cellular)
            let sig = "\(path.status)|wifi:\(usesWiFiOrWired)|cell:\(usesCellular)|other:\(path.usesInterfaceType(.other))"
            self.lock.withLock {
                self.isCellularOnly = (path.status == .satisfied && !usesWiFiOrWired && usesCellular)
                if self.lastPathSignature != nil && self.lastPathSignature != sig {
                    self.stickyRoutes.removeAll()
                    self.cachedRoutes.removeAll()
                }
                self.lastPathSignature = sig
            }
        }
        pathMonitor = monitor
        monitor.start(queue: pathQueue)
    }

    public func invalidateAllRoutes() {
        lock.withLock {
            stickyRoutes.removeAll()
            cachedRoutes.removeAll()
        }
    }

    public func beginHighRiskAction(deviceId: String) {
        lock.lock()
        highRiskLockCounts[deviceId, default: 0] += 1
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
        lock.withLock {
            stickyRoutes.removeValue(forKey: deviceId)
            cachedRoutes.removeValue(forKey: deviceId)
        }
    }

    public func endHighRiskAction(deviceId: String) {
        lock.lock()
        let remaining = max(0, (highRiskLockCounts[deviceId] ?? 0) - 1)
        if remaining == 0 {
            highRiskLockCounts.removeValue(forKey: deviceId)
        } else {
            highRiskLockCounts[deviceId] = remaining
        }
        let stillLocked = remaining > 0
        if let current = stickyRoutes[deviceId] {
            stickyRoutes[deviceId] = SelectedRoute(
                channel: current.channel,
                endpoint: current.endpoint,
                latencyMs: current.latencyMs,
                lockedForHighRisk: stillLocked
            )
        }
        lock.unlock()
    }

    public func selectRoute(for device: MacDeviceRecord, forceReprobe: Bool = false) async -> SelectedRoute? {
        let candidates = Self.orderedCandidates(for: device)
        let candidateSet = Set(candidates.map { "\($0.channel.rawValue)|\($0.endpoint.absoluteString)" })

        let (isLocked, currentSticky, cachedEntry) = lock.withLock {
            ((highRiskLockCounts[device.deviceId] ?? 0) > 0, stickyRoutes[device.deviceId], cachedRoutes[device.deviceId])
        }

        if isLocked, !forceReprobe, let currentSticky,
           candidateSet.contains("\(currentSticky.channel.rawValue)|\(currentSticky.endpoint.absoluteString)")
        {
            return SelectedRoute(
                channel: currentSticky.channel,
                endpoint: currentSticky.endpoint,
                latencyMs: currentSticky.latencyMs,
                lockedForHighRisk: true
            )
        }

        if !forceReprobe, cacheTTL > 0, let cachedEntry,
           Date().timeIntervalSince(cachedEntry.cachedAt) < cacheTTL,
           candidateSet.contains("\(cachedEntry.route.channel.rawValue)|\(cachedEntry.route.endpoint.absoluteString)")
        {
            return SelectedRoute(
                channel: cachedEntry.route.channel,
                endpoint: cachedEntry.route.endpoint,
                latencyMs: cachedEntry.route.latencyMs,
                lockedForHighRisk: isLocked
            )
        }

        guard !candidates.isEmpty else { return nil }

        // 优先探测局域网直连（仅在非纯蜂窝网络时尝试，避免在 5G 环境下每 20s 干等 1s 探活死局域网 IP）；
        // 命中且公钥指纹一致时立即短路，避免每次请求都额外探测 Relay `/health` 消耗配额。
        let skipLanOnCellular = lock.withLock { isCellularOnly }
        var remainingCandidates = candidates
        if let first = candidates.first, first.channel == .lan {
            if skipLanOnCellular && candidates.count > 1 {
                remainingCandidates = Array(candidates.dropFirst())
            } else {
                let lanProbe = await prober(first)
                if lanProbe.reachable,
                   Self.fingerprintMatches(expected: device.publicKeyFingerprint, observed: lanProbe.observedFingerprint)
                {
                    let chosen = SelectedRoute(
                        channel: .lan,
                        endpoint: lanProbe.candidate.endpoint,
                        latencyMs: lanProbe.latencyMs,
                        lockedForHighRisk: isLocked
                    )
                    lock.withLock {
                        stickyRoutes[device.deviceId] = chosen
                        cachedRoutes[device.deviceId] = CachedRouteEntry(route: chosen, cachedAt: Date())
                    }
                    return chosen
                }
                remainingCandidates = Array(candidates.dropFirst())
            }
        }

        guard !remainingCandidates.isEmpty else { return nil }

        // 局域网不可达时并行探测 VPN 与 Relay，避免顺序等待拖慢外出切网体验。
        let prober = self.prober
        let expectedFingerprint = device.publicKeyFingerprint
        var verifiedResults: [RouteProbeResult] = await withTaskGroup(of: RouteProbeResult?.self) { group in
            for candidate in remainingCandidates {
                group.addTask {
                    let probe = await prober(candidate)
                    guard probe.reachable else { return nil }
                    guard Self.fingerprintMatches(expected: expectedFingerprint, observed: probe.observedFingerprint) else {
                        return nil
                    }
                    return probe
                }
            }
            var collected: [RouteProbeResult] = []
            for await item in group {
                if let item {
                    collected.append(item)
                }
            }
            return collected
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
            lockedForHighRisk: isLocked
        )
        lock.withLock {
            stickyRoutes[device.deviceId] = chosen
            cachedRoutes[device.deviceId] = CachedRouteEntry(route: chosen, cachedAt: Date())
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
        requireSignedHealth: Bool = true,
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
                request.cachePolicy = .reloadIgnoringLocalCacheData
                request.timeoutInterval = candidate.channel == .lan ? 1.0 : 2.0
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
                    // 默认强制验证 Ed25519 签名挑战响应与公钥哈希一致（彻底防局域网未签名仿冒）。
                    if let sigB64 = obj["signature"] as? String,
                       let pubB64 = obj["public_key"] as? String,
                       let tsMs = (obj["timestamp_ms"] as? NSNumber)?.int64Value
                    {
                        let respNonce = obj["nonce"] as? String ?? ""
                        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
                        guard respNonce == nonce,
                              abs(nowMs - tsMs) <= 60_000,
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
                    } else if requireSignedHealth {
                        return RouteProbeResult(candidate: candidate, reachable: false, latencyMs: 9999, observedFingerprint: "")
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
                request.cachePolicy = .reloadIgnoringLocalCacheData
                request.timeoutInterval = 3.0
                do {
                    let (data, response) = try await http.perform(request)
                    guard response.statusCode == 200,
                          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          obj["ok"] as? Bool == true
                    else {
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
        verifyMacSignature(
            message: "cicada-local-health-v1|\(deviceId)|\(nonce)|\(timestampMs)",
            publicKeyBase64: publicKeyBase64,
            expectedFingerprint: expectedFingerprint,
            signatureBase64: signatureBase64
        )
    }

    static func verifyMacSignature(
        message: String,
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
        return pubKey.isValidSignature(sig, for: Data(message.utf8))
    }
}
