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

enum FastHex {
    private static let lut: [UInt8] = [
        0x30, 0x31, 0x32, 0x33, 0x34, 0x35, 0x36, 0x37,
        0x38, 0x39, 0x61, 0x62, 0x63, 0x64, 0x65, 0x66,
    ]

    @inline(__always)
    static func lowercaseHex(_ digest: SHA256.Digest) -> String {
        String(unsafeUninitializedCapacity: 64) { buffer in
            var index = 0
            for byte in digest {
                buffer[index] = lut[Int(byte >> 4)]
                buffer[index + 1] = lut[Int(byte & 0x0F)]
                index += 2
            }
            return 64
        }
    }
}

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

    private struct NegativeCacheEntry {
        let expiresAt: Date
        let pathSignature: String?
    }

    private enum WaiterState {
        case pending
        case waiting(CheckedContinuation<SelectedRoute?, Never>)
        case cancelled
    }

    private final class InFlightProbe: @unchecked Sendable {
        let key: String
        let deviceId: String
        private let lock = NSLock()
        private var nextWaiterId: UInt64 = 1
        private var waiters: [UInt64: WaiterState] = [:]
        private var activeWaiters = 0
        private var finished = false
        private var result: SelectedRoute?
        private var task: Task<Void, Never>?

        init(key: String, deviceId: String) {
            self.key = key
            self.deviceId = deviceId
        }

        func attachTask(_ task: Task<Void, Never>) {
            let shouldCancel: Bool = lock.withLock {
                self.task = task
                return finished
            }
            if shouldCancel {
                task.cancel()
            }
        }

        /// Reserves a waiter slot before releasing the selector lock so concurrent cancellations cannot prematurely cancel the flight.
        /// Returns `nil` if the flight has already completed.
        func reserveWaiter() -> UInt64? {
            lock.withLock {
                guard !finished else { return nil }
                let id = nextWaiterId
                nextWaiterId &+= 1
                waiters[id] = .pending
                activeWaiters += 1
                return id
            }
        }

        func registerWaiter(id: UInt64, continuation: CheckedContinuation<SelectedRoute?, Never>) {
            let immediate: (Bool, SelectedRoute?) = lock.withLock {
                if case .cancelled = waiters[id] {
                    waiters.removeValue(forKey: id)
                    return (true, nil)
                }
                if finished {
                    waiters.removeValue(forKey: id)
                    return (true, result)
                }
                waiters[id] = .waiting(continuation)
                return (false, nil)
            }
            if immediate.0 {
                continuation.resume(returning: immediate.1)
            }
        }

        /// Cancels a single waiter; returns `true` if all waiters have left and the underlying probe was cancelled.
        func cancelWaiter(id: UInt64) -> Bool {
            let (cont, shouldCancelTask, taskToCancel): (CheckedContinuation<SelectedRoute?, Never>?, Bool, Task<Void, Never>?) = lock.withLock {
                if finished {
                    return (nil, false, nil)
                }
                switch waiters[id] {
                case let .waiting(c):
                    waiters.removeValue(forKey: id)
                    activeWaiters = max(0, activeWaiters - 1)
                    if activeWaiters == 0 {
                        finished = true
                        return (c, true, task)
                    }
                    return (c, false, nil)
                case .pending:
                    waiters[id] = .cancelled
                    activeWaiters = max(0, activeWaiters - 1)
                    if activeWaiters == 0 {
                        finished = true
                        return (nil, true, task)
                    }
                    return (nil, false, nil)
                case .cancelled, .none:
                    return (nil, false, nil)
                }
            }
            cont?.resume(returning: nil)
            if shouldCancelTask {
                taskToCancel?.cancel()
            }
            return shouldCancelTask
        }

        func complete(with route: SelectedRoute?) {
            let continuations: [CheckedContinuation<SelectedRoute?, Never>] = lock.withLock {
                guard !finished else { return [] }
                finished = true
                result = route
                activeWaiters = 0
                var list: [CheckedContinuation<SelectedRoute?, Never>] = []
                list.reserveCapacity(waiters.count)
                for state in waiters.values {
                    if case let .waiting(cont) = state {
                        list.append(cont)
                    }
                }
                waiters.removeAll()
                return list
            }
            for cont in continuations {
                cont.resume(returning: route)
            }
        }
    }

    private enum ProbeEvent: Sendable {
        case finished(RouteProbeResult, verified: Bool)
        case lanHeadStartExpired
        case vpnGraceExpired
    }

    private let lock = NSLock()
    private var stickyRoutes: [String: SelectedRoute] = [:]
    private var cachedRoutes: [String: CachedRouteEntry] = [:]
    private var negativeCache: [String: NegativeCacheEntry] = [:]
    private var inFlightProbes: [String: InFlightProbe] = [:]
    private var highRiskLockCounts: [String: Int] = [:]
    private let cacheTTL: TimeInterval
    private let negativeCacheTTL: TimeInterval
    private let lanHeadStartNs: UInt64
    private let vpnGraceNs: UInt64
    private let prober: RouteProber
    private var pathMonitor: NWPathMonitor?
    private let pathQueue = DispatchQueue(label: "com.cicada.ios.route.path-monitor", qos: .utility)
    private var isCellularOnly = false
    private var lastPathSignature: String?

    public init(
        cacheTTL: TimeInterval = 20,
        monitorNetworkChanges: Bool = false,
        negativeCacheTTL: TimeInterval = 60,
        lanHeadStart: TimeInterval = 0.12,
        vpnGracePeriod: TimeInterval = 0.12,
        prober: @escaping RouteProber
    ) {
        self.cacheTTL = max(0, cacheTTL)
        self.negativeCacheTTL = max(0, negativeCacheTTL)
        self.lanHeadStartNs = UInt64(max(0, lanHeadStart) * 1_000_000_000.0)
        self.vpnGraceNs = UInt64(max(0, vpnGracePeriod) * 1_000_000_000.0)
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
            let cellularOnly = (path.status == .satisfied && !usesWiFiOrWired && usesCellular)
            self.handleNetworkPathChange(isCellularOnly: cellularOnly, signature: sig)
        }
        pathMonitor = monitor
        monitor.start(queue: pathQueue)
    }

    func handleNetworkPathChange(isCellularOnly: Bool, signature: String) {
        lock.withLock {
            self.isCellularOnly = isCellularOnly
            if self.lastPathSignature != nil && self.lastPathSignature != signature {
                self.stickyRoutes.removeAll()
                self.cachedRoutes.removeAll()
                self.negativeCache.removeAll()
                self.inFlightProbes.removeAll()
            }
            self.lastPathSignature = signature
        }
    }

    public func invalidateAllRoutes() {
        lock.withLock {
            stickyRoutes.removeAll()
            cachedRoutes.removeAll()
            negativeCache.removeAll()
            inFlightProbes.removeAll()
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
            clearNegativeCacheLocked(forDeviceId: deviceId)
            removeInFlightProbesLocked(forDeviceId: deviceId)
        }
    }

    /// 传输失败后清除当前粘性/缓存路由，并将失败的 LAN/VPN 端点记入当前网络签名下的负缓存，保留其它通道状态。
    public func recordRouteFailure(deviceId: String, channel: RouteChannel, endpoint: URL) {
        lock.withLock {
            stickyRoutes.removeValue(forKey: deviceId)
            cachedRoutes.removeValue(forKey: deviceId)
            removeInFlightProbesLocked(forDeviceId: deviceId)
            if negativeCacheTTL > 0 && (channel == .lan || channel == .vpn) {
                let key = Self.negativeCacheKey(deviceId: deviceId, channel: channel, endpoint: endpoint)
                negativeCache[key] = NegativeCacheEntry(
                    expiresAt: Date().addingTimeInterval(negativeCacheTTL),
                    pathSignature: lastPathSignature
                )
            }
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

    public func selectRoute(
        for device: MacDeviceRecord,
        forceReprobe: Bool = false,
        excluding: Set<RouteChannel> = []
    ) async -> SelectedRoute? {
        let allCandidates = Self.orderedCandidates(for: device)
        let eligibleCandidates = excluding.isEmpty
            ? allCandidates
            : allCandidates.filter { !excluding.contains($0.channel) }
        guard !eligibleCandidates.isEmpty else { return nil }

        let candidateSet = Set(eligibleCandidates.map { "\($0.channel.rawValue)|\($0.endpoint.absoluteString)" })

        let (isLocked, currentSticky, cachedEntry, skipLanOnCellular) = lock.withLock {
            () -> (Bool, SelectedRoute?, CachedRouteEntry?, Bool) in
            if forceReprobe && excluding.isEmpty {
                clearNegativeCacheLocked(forDeviceId: device.deviceId)
            }
            return (
                (highRiskLockCounts[device.deviceId] ?? 0) > 0,
                stickyRoutes[device.deviceId],
                cachedRoutes[device.deviceId],
                isCellularOnly
            )
        }

        if isLocked, !forceReprobe, excluding.isEmpty, let currentSticky,
           candidateSet.contains("\(currentSticky.channel.rawValue)|\(currentSticky.endpoint.absoluteString)")
        {
            return SelectedRoute(
                channel: currentSticky.channel,
                endpoint: currentSticky.endpoint,
                latencyMs: currentSticky.latencyMs,
                lockedForHighRisk: true
            )
        }

        if !forceReprobe, excluding.isEmpty, cacheTTL > 0, let cachedEntry,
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

        // Single-flight deduplication: coalesce concurrent non-forced, non-excluding probes for the same device/candidates.
        if !forceReprobe && excluding.isEmpty {
            let flightKey = Self.singleFlightKey(deviceId: device.deviceId, candidates: eligibleCandidates)
            let (flight, waiterId, isOwner): (InFlightProbe, UInt64, Bool) = lock.withLock {
                if let existing = inFlightProbes[flightKey], let id = existing.reserveWaiter() {
                    return (existing, id, false)
                }
                let created = InFlightProbe(key: flightKey, deviceId: device.deviceId)
                let id = created.reserveWaiter()!
                inFlightProbes[flightKey] = created
                return (created, id, true)
            }

            if isOwner {
                let ownerTask = Task<Void, Never> { [weak self] in
                    guard let self else {
                        flight.complete(with: nil)
                        return
                    }
                    let probed = await self.performProbe(
                        for: device,
                        eligibleCandidates: eligibleCandidates,
                        skipLanOnCellular: skipLanOnCellular
                    )
                    self.lock.withLock {
                        if self.inFlightProbes[flightKey] === flight {
                            self.inFlightProbes.removeValue(forKey: flightKey)
                        }
                    }
                    flight.complete(with: probed)
                }
                flight.attachTask(ownerTask)
            }

            let sharedRoute = await withTaskCancellationHandler {
                await withCheckedContinuation { (continuation: CheckedContinuation<SelectedRoute?, Never>) in
                    flight.registerWaiter(id: waiterId, continuation: continuation)
                }
            } onCancel: { [weak self] in
                if flight.cancelWaiter(id: waiterId) {
                    self?.lock.withLock {
                        if self?.inFlightProbes[flightKey] === flight {
                            self?.inFlightProbes.removeValue(forKey: flightKey)
                        }
                    }
                }
            }

            guard let sharedRoute else { return nil }
            let lockedNow = lock.withLock { (highRiskLockCounts[device.deviceId] ?? 0) > 0 }
            return SelectedRoute(
                channel: sharedRoute.channel,
                endpoint: sharedRoute.endpoint,
                latencyMs: sharedRoute.latencyMs,
                lockedForHighRisk: lockedNow
            )
        }

        return await performProbe(
            for: device,
            eligibleCandidates: eligibleCandidates,
            skipLanOnCellular: skipLanOnCellular
        )
    }

    private func performProbe(
        for device: MacDeviceRecord,
        eligibleCandidates: [RouteCandidate],
        skipLanOnCellular: Bool
    ) async -> SelectedRoute? {
        let now = Date()
        var primaryCandidates: [RouteCandidate] = []
        var negativeSkipped: [RouteCandidate] = []

        lock.withLock {
            for candidate in eligibleCandidates {
                if candidate.channel == .lan && skipLanOnCellular && eligibleCandidates.count > 1 {
                    continue
                }
                if isNegativelyCachedLocked(deviceId: device.deviceId, candidate: candidate, now: now) {
                    negativeSkipped.append(candidate)
                    continue
                }
                primaryCandidates.append(candidate)
            }
        }

        let candidatesToProbe: [RouteCandidate]
        let fallbackToNegativeSkipped: [RouteCandidate]
        if primaryCandidates.isEmpty {
            candidatesToProbe = eligibleCandidates
            fallbackToNegativeSkipped = []
        } else {
            candidatesToProbe = primaryCandidates
            fallbackToNegativeSkipped = negativeSkipped
        }

        var winner = await probeCandidatesStaggered(candidatesToProbe, device: device)
        if winner == nil && !fallbackToNegativeSkipped.isEmpty && !Task.isCancelled {
            winner = await probeCandidatesStaggered(fallbackToNegativeSkipped, device: device)
        }

        guard let best = winner, !Task.isCancelled else {
            return nil
        }

        let chosen: SelectedRoute = lock.withLock {
            let isLocked = (highRiskLockCounts[device.deviceId] ?? 0) > 0
            let selected = SelectedRoute(
                channel: best.candidate.channel,
                endpoint: best.candidate.endpoint,
                latencyMs: best.latencyMs,
                lockedForHighRisk: isLocked
            )
            stickyRoutes[device.deviceId] = selected
            cachedRoutes[device.deviceId] = CachedRouteEntry(route: selected, cachedAt: Date())
            if best.candidate.channel == .lan || best.candidate.channel == .vpn {
                let negKey = Self.negativeCacheKey(
                    deviceId: device.deviceId,
                    channel: best.candidate.channel,
                    endpoint: best.candidate.endpoint
                )
                negativeCache.removeValue(forKey: negKey)
            }
            return selected
        }
        return chosen
    }

    private func probeCandidatesStaggered(
        _ candidates: [RouteCandidate],
        device: MacDeviceRecord
    ) async -> RouteProbeResult? {
        guard !candidates.isEmpty else { return nil }

        let prober = self.prober
        let expectedFingerprint = device.publicKeyFingerprint

        // Single-candidate fast path: no task group or timers needed.
        if candidates.count == 1 {
            let only = candidates[0]
            let probe = await prober(only)
            if probe.reachable,
               Self.fingerprintMatches(expected: expectedFingerprint, observed: probe.observedFingerprint)
            {
                return probe
            }
            if !probe.reachable && !Task.isCancelled {
                recordNegativeCache(deviceId: device.deviceId, candidate: only)
            }
            return nil
        }

        let hasLan = candidates.first?.channel == .lan
        let lanCandidate = hasLan ? candidates.first : nil
        let fallbackCandidates = hasLan ? Array(candidates.dropFirst()) : candidates
        let lanHeadStartNs = self.lanHeadStartNs
        let vpnGraceNs = self.vpnGraceNs

        return await withTaskGroup(of: ProbeEvent.self) { group in
            var pendingByChannel: [RouteChannel: RouteCandidate] = [:]
            var launchedFallback = false
            var lanHeadStartHasExpired = !hasLan
            var vpnGraceHasExpired = false
            var bestResult: RouteProbeResult?

            func launchFallbackIfNeeded() {
                guard !launchedFallback, !fallbackCandidates.isEmpty else { return }
                launchedFallback = true
                var hasVpn = false
                var hasRelay = false
                for candidate in fallbackCandidates {
                    pendingByChannel[candidate.channel] = candidate
                    if candidate.channel == .vpn { hasVpn = true }
                    if candidate.channel == .relay { hasRelay = true }
                    group.addTask {
                        let probe = await prober(candidate)
                        let verified = probe.reachable && Self.fingerprintMatches(
                            expected: expectedFingerprint,
                            observed: probe.observedFingerprint
                        )
                        return .finished(probe, verified: verified)
                    }
                }
                if hasVpn && hasRelay {
                    group.addTask {
                        if vpnGraceNs > 0 {
                            try? await Task.sleep(nanoseconds: vpnGraceNs)
                        }
                        return .vpnGraceExpired
                    }
                } else if !hasVpn {
                    vpnGraceHasExpired = true
                }
            }

            func shouldReturnBestNow() -> Bool {
                guard let best = bestResult else { return false }
                switch best.candidate.channel {
                case .lan:
                    return true
                case .vpn:
                    return pendingByChannel[.lan] == nil || lanHeadStartHasExpired
                case .relay:
                    if pendingByChannel[.lan] != nil && !lanHeadStartHasExpired {
                        return false
                    }
                    if pendingByChannel[.vpn] != nil && !vpnGraceHasExpired {
                        return false
                    }
                    return true
                }
            }

            func finalizeBest() -> RouteProbeResult? {
                for (channel, candidate) in pendingByChannel {
                    if channel == .lan && lanHeadStartHasExpired {
                        self.recordNegativeCache(deviceId: device.deviceId, candidate: candidate)
                    } else if channel == .vpn && vpnGraceHasExpired {
                        self.recordNegativeCache(deviceId: device.deviceId, candidate: candidate)
                    }
                }
                group.cancelAll()
                return bestResult
            }

            if let lan = lanCandidate {
                pendingByChannel[.lan] = lan
                group.addTask {
                    let probe = await prober(lan)
                    let verified = probe.reachable && Self.fingerprintMatches(
                        expected: expectedFingerprint,
                        observed: probe.observedFingerprint
                    )
                    return .finished(probe, verified: verified)
                }
                group.addTask {
                    if lanHeadStartNs > 0 {
                        try? await Task.sleep(nanoseconds: lanHeadStartNs)
                    }
                    return .lanHeadStartExpired
                }
            } else {
                launchFallbackIfNeeded()
            }

            for await event in group {
                switch event {
                case .lanHeadStartExpired:
                    if Task.isCancelled { continue }
                    lanHeadStartHasExpired = true
                    launchFallbackIfNeeded()
                    if shouldReturnBestNow() {
                        return finalizeBest()
                    }

                case .vpnGraceExpired:
                    if Task.isCancelled { continue }
                    vpnGraceHasExpired = true
                    if shouldReturnBestNow() {
                        return finalizeBest()
                    }

                case let .finished(probe, verified):
                    pendingByChannel.removeValue(forKey: probe.candidate.channel)
                    if verified {
                        if let current = bestResult {
                            if probe.candidate.channel < current.candidate.channel ||
                                (probe.candidate.channel == current.candidate.channel && probe.latencyMs < current.latencyMs)
                            {
                                bestResult = probe
                            }
                        } else {
                            bestResult = probe
                        }
                    } else {
                        if !probe.reachable && !Task.isCancelled {
                            self.recordNegativeCache(deviceId: device.deviceId, candidate: probe.candidate)
                        }
                        if probe.candidate.channel == .lan {
                            lanHeadStartHasExpired = true
                            launchFallbackIfNeeded()
                        }
                    }

                    if shouldReturnBestNow() {
                        return finalizeBest()
                    }
                    if launchedFallback && pendingByChannel.isEmpty {
                        group.cancelAll()
                        return bestResult
                    }
                }
            }

            return bestResult
        }
    }

    private func recordNegativeCache(deviceId: String, candidate: RouteCandidate) {
        guard negativeCacheTTL > 0, candidate.channel == .lan || candidate.channel == .vpn else { return }
        let key = Self.negativeCacheKey(deviceId: deviceId, channel: candidate.channel, endpoint: candidate.endpoint)
        let expiresAt = Date().addingTimeInterval(negativeCacheTTL)
        lock.withLock {
            negativeCache[key] = NegativeCacheEntry(expiresAt: expiresAt, pathSignature: lastPathSignature)
        }
    }

    private func isNegativelyCachedLocked(deviceId: String, candidate: RouteCandidate, now: Date) -> Bool {
        guard negativeCacheTTL > 0, candidate.channel == .lan || candidate.channel == .vpn else { return false }
        let key = Self.negativeCacheKey(deviceId: deviceId, channel: candidate.channel, endpoint: candidate.endpoint)
        guard let entry = negativeCache[key] else { return false }
        if entry.pathSignature != lastPathSignature || entry.expiresAt <= now {
            negativeCache.removeValue(forKey: key)
            return false
        }
        return true
    }

    private func clearNegativeCacheLocked(forDeviceId deviceId: String) {
        let prefix = "\(deviceId)|"
        negativeCache = negativeCache.filter { !$0.key.hasPrefix(prefix) }
    }

    private func removeInFlightProbesLocked(forDeviceId deviceId: String) {
        inFlightProbes = inFlightProbes.filter { $0.value.deviceId != deviceId }
    }

    private static func negativeCacheKey(deviceId: String, channel: RouteChannel, endpoint: URL) -> String {
        "\(deviceId)|\(channel.rawValue)|\(endpoint.absoluteString)"
    }

    private static func singleFlightKey(deviceId: String, candidates: [RouteCandidate]) -> String {
        var key = deviceId
        for c in candidates {
            key.append("|")
            key.append(c.channel.rawValue)
            key.append(":")
            key.append(c.endpoint.absoluteString)
        }
        return key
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

        let computedFp = FastHex.lowercaseHex(SHA256.hash(data: rawPub))
        guard RouteSelector.fingerprintMatches(expected: expectedFingerprint, observed: computedFp) else {
            return false
        }
        return pubKey.isValidSignature(sig, for: Data(message.utf8))
    }
}
