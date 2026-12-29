import CicadaCore
import CryptoKit
import Foundation
import Network

public enum LocalPairingError: Error, Equatable, Sendable {
    case message(String)
    case rateLimited(String)

    public var message: String {
        switch self {
        case let .message(value), let .rateLimited(value):
            return value
        }
    }
}

public enum PairingRequestDecision: Equatable, Sendable {
    case pending
    case approved(grantId: String, token: String, expiresAtMs: Int64, clientEphemeralPublicKey: String?)
    case rejected
    case notFound
}

/// Mac 本机一次性配对挑战与显式确认协调器。
public final class LocalPairingCoordinator: @unchecked Sendable {
    private struct ActiveChallenge {
        let normalizedCode: String
        let displayCode: String
        let expiresAtMs: Int64
        var failedAttempts: Int = 0
    }

    private struct RequestRecord {
        let request: PendingPairingRequest
        let normalizedCode: String
        var state: State

        enum State {
            case pending
            case approving
            case approved(grantId: String, oneTimeToken: String?, expiresAtMs: Int64)
            case rejected
        }
    }

    private struct PairingWaiter {
        let id: UUID
        let normalizedCode: String
        let timeoutItem: DispatchWorkItem
        let completion: @Sendable (PairingRequestDecision) -> Void
    }

    private static let maxFailedAttemptsPerChallenge = 5
    private static let maxPendingRequests = 5
    public static let maxConcurrentLongPollWaiters = 16
    public static let maxLongPollWaitMs = 20_000

    private let lock = NSLock()
    private let waiterQueue = DispatchQueue(label: "com.cicada.local.pairing.waiters", qos: .userInitiated)
    private var challenge: ActiveChallenge?
    private var requests: [String: RequestRecord] = [:]
    private var waiters: [String: [PairingWaiter]] = [:]
    private var totalWaiterCount = 0
    private let onPendingRequest: (@Sendable (PendingPairingRequest) -> Void)?

    public init(onPendingRequest: (@Sendable (PendingPairingRequest) -> Void)? = nil) {
        self.onPendingRequest = onPendingRequest
    }

    deinit {
        let pendingTimeoutItems: [DispatchWorkItem] = lock.withLock {
            let items = waiters.values.flatMap { $0.map(\.timeoutItem) }
            waiters.removeAll()
            totalWaiterCount = 0
            return items
        }
        for item in pendingTimeoutItems {
            item.cancel()
        }
    }

    /// 生成一个新的 6 位一次性配对短码（默认 3 分钟有效）。
    @discardableResult
    public func createChallenge(ttlSeconds: Int = 180, now: Date = Date()) -> (displayCode: String, expiresAtMs: Int64) {
        let a = Int.random(in: 100 ... 999)
        let b = Int.random(in: 100 ... 999)
        let display = "\(a) · \(b)"
        let normalized = "\(a)\(b)"
        let expiresAtMs = Int64(now.timeIntervalSince1970 * 1000) + Int64(max(30, ttlSeconds)) * 1000
        lock.withLock {
            challenge = ActiveChallenge(normalizedCode: normalized, displayCode: display, expiresAtMs: expiresAtMs)
        }
        return (display, expiresAtMs)
    }

    public func currentChallenge(now: Date = Date()) -> (displayCode: String, expiresAtMs: Int64)? {
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        return lock.withLock {
            guard let challenge, challenge.expiresAtMs > nowMs else { return nil }
            return (challenge.displayCode, challenge.expiresAtMs)
        }
    }

    /// 客户端提交 6 位配对码后进入「待 Mac 本机确认」队列，绝不直接签发令牌。
    public func submitPairingRequest(
        clientId: String,
        clientName: String,
        pairingCode: String,
        clientFingerprint: String,
        clientEphemeralPublicKey: String? = nil,
        now: Date = Date()
    ) -> Result<PendingPairingRequest, LocalPairingError> {
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        let normalizedInput = Self.normalizeCode(pairingCode)
        guard normalizedInput.count == 6 else {
            return .failure(.message("配对码格式无效"))
        }

        var displacedNotifications: [(PairingRequestDecision, @Sendable (PairingRequestDecision) -> Void)] = []
        let outcome: Result<(request: PendingPairingRequest, isNew: Bool), LocalPairingError> = lock.withLock {
            // 清理过期请求，防止内存无界增长（绝不驱逐正在审批中的 .approving 请求）。
            var evictedRequestIds: [String] = []
            requests = requests.filter { requestId, record in
                let keep: Bool
                switch record.state {
                case .pending:
                    keep = record.request.expiresAtMs > nowMs
                case .approving:
                    keep = true
                case .approved(_, let token, _):
                    keep = token != nil && record.request.expiresAtMs + 60_000 > nowMs
                case .rejected:
                    keep = record.request.expiresAtMs > nowMs
                }
                if !keep {
                    evictedRequestIds.append(requestId)
                }
                return keep
            }
            for evictedId in evictedRequestIds {
                displacedNotifications.append(contentsOf: detachWaitersLocked(for: evictedId, nowMs: nowMs))
            }

            guard var active = challenge, active.expiresAtMs > nowMs else {
                return .failure(.message("配对码无效或已过期"))
            }
            guard Self.constantTimeEqual(active.normalizedCode, normalizedInput) else {
                active.failedAttempts += 1
                if active.failedAttempts >= Self.maxFailedAttemptsPerChallenge {
                    challenge = nil
                    return .failure(.rateLimited("尝试次数过多，当前配对码已失效，请在电脑端重新生成"))
                }
                challenge = active
                return .failure(.message("配对码无效或已过期"))
            }

            let approvalDeadline = max(active.expiresAtMs, nowMs + 90_000)
            let displayName = clientName.isEmpty ? "iOS Client" : clientName

            // 仅复用完全相同的重试。重扫换了临时公钥后必须换请求 ID，旧卡片不能批准新接收方。
            if let existingEntry = requests.first(where: { _, record in
                if case .pending = record.state,
                   record.request.clientId == clientId,
                   record.request.expiresAtMs > nowMs
                {
                    return true
                }
                return false
            }) {
                let existing = existingEntry.value.request
                if existing.clientEphemeralPublicKey == clientEphemeralPublicKey,
                   existing.clientFingerprint == clientFingerprint,
                   existing.clientName == displayName,
                   existingEntry.value.normalizedCode == normalizedInput
                {
                    return .success((existing, false))
                }
                requests.removeValue(forKey: existingEntry.key)
                displacedNotifications.append(contentsOf: detachWaitersLocked(for: existingEntry.key, nowMs: nowMs))
            }

            let pendingCount = requests.values.filter { record in
                if case .pending = record.state, record.request.expiresAtMs > nowMs { return true }
                return false
            }.count
            if pendingCount >= Self.maxPendingRequests {
                return .failure(.rateLimited("当前待确认连接请求过多，请先在电脑端处理后再试"))
            }

            let req = PendingPairingRequest(
                requestId: "pair_\(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(10).lowercased())",
                clientId: clientId,
                clientName: displayName,
                clientFingerprint: clientFingerprint,
                clientEphemeralPublicKey: clientEphemeralPublicKey,
                createdAtMs: nowMs,
                expiresAtMs: approvalDeadline
            )
            requests[req.requestId] = RequestRecord(request: req, normalizedCode: normalizedInput, state: .pending)
            return .success((req, true))
        }

        notifyDetachedWaiters(displacedNotifications)

        switch outcome {
        case let .success(entry):
            if entry.isNew {
                onPendingRequest?(entry.request)
            }
            return .success(entry.request)
        case let .failure(error):
            return .failure(error)
        }
    }

    public func pendingRequests(now: Date = Date()) -> [PendingPairingRequest] {
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        return lock.withLock {
            requests.values.compactMap { record in
                guard case .pending = record.state, record.request.expiresAtMs > nowMs else { return nil }
                return record.request
            }
            .sorted { $0.createdAtMs > $1.createdAtMs }
        }
    }

    /// Mac 本机用户显式点击「确认授权」后签发持久化授权，并作废当前一次性短码。
    public func approve(
        requestId: String,
        now: Date = Date(),
        issueGrant: (PendingPairingRequest) throws -> ClientGrantCreateResult
    ) -> Result<ClientGrant, LocalPairingError> {
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        var expiredNotifications: [(PairingRequestDecision, @Sendable (PairingRequestDecision) -> Void)] = []
        let target: Result<PendingPairingRequest, LocalPairingError> = lock.withLock {
            guard var record = requests[requestId], case .pending = record.state else {
                return .failure(.message("未找到待确认的配对请求"))
            }
            guard record.request.expiresAtMs > nowMs else {
                record.state = .rejected
                requests[requestId] = record
                expiredNotifications = detachWaitersLocked(for: requestId, nowMs: nowMs)
                return .failure(.message("配对请求已过期，请在手机端重新发起连接"))
            }
            // 原子切换为 .approving，防止双击或并发 UDS 请求重复签发并吊销已有有效授权。
            record.state = .approving
            requests[requestId] = record
            return .success(record.request)
        }
        notifyDetachedWaiters(expiredNotifications)
        guard case let .success(pending) = target else {
            if case let .failure(err) = target { return .failure(err) }
            return .failure(.message("未找到待确认的配对请求"))
        }

        let created: ClientGrantCreateResult
        do {
            created = try issueGrant(pending)
        } catch {
            lock.withLock {
                if var record = requests[requestId], case .approving = record.state {
                    record.state = .pending
                    requests[requestId] = record
                }
            }
            return .failure(.message("签发配对授权失败: \(error.localizedDescription)"))
        }

        let approvedNotifications: [(PairingRequestDecision, @Sendable (PairingRequestDecision) -> Void)] = lock.withLock {
            if var record = requests[requestId] {
                record.state = .approved(
                    grantId: created.grant.grantId,
                    oneTimeToken: created.token,
                    expiresAtMs: created.grant.expiresAt
                )
                requests[requestId] = record
            }
            challenge = nil
            return detachWaitersLocked(for: requestId, nowMs: nowMs)
        }
        notifyDetachedWaiters(approvedNotifications)
        return .success(created.grant)
    }

    public func reject(requestId: String) -> Bool {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let (rejected, notifications): (Bool, [(PairingRequestDecision, @Sendable (PairingRequestDecision) -> Void)]) = lock.withLock {
            guard var record = requests[requestId], case .pending = record.state else { return (false, []) }
            record.state = .rejected
            requests[requestId] = record
            return (true, detachWaitersLocked(for: requestId, nowMs: nowMs))
        }
        notifyDetachedWaiters(notifications)
        return rejected
    }

    /// 客户端凭原始配对码轮询确认结果；已批准的令牌仅允许一次性取走。
    public func pollStatus(requestId: String, pairingCode: String, now: Date = Date()) -> PairingRequestDecision {
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        let normalizedInput = Self.normalizeCode(pairingCode)
        return lock.withLock {
            pollStatusLocked(requestId: requestId, normalizedInput: normalizedInput, nowMs: nowMs)
        }
    }

    /// 非阻塞长轮询：若当前处于 `.pending` 且 `waitMs > 0`，注册事件等待器在审批/拒绝/过期/超时时立刻唤醒。
    /// 返回取消闭包，供底层连接断开时立即注销等待器释放名额。
    @discardableResult
    public func pollOrWait(
        requestId: String,
        pairingCode: String,
        waitMs: Int,
        now: @escaping @Sendable () -> Date = { Date() },
        completion: @escaping @Sendable (PairingRequestDecision) -> Void
    ) -> (@Sendable () -> Void) {
        let clampedWaitMs = min(max(0, waitMs), Self.maxLongPollWaitMs)
        let nowMs = Int64(now().timeIntervalSince1970 * 1000)
        let normalizedInput = Self.normalizeCode(pairingCode)

        enum RegistrationResult {
            case immediate(PairingRequestDecision)
            case registered(waiterId: UUID, effectiveWaitMs: Int, timeoutItem: DispatchWorkItem)
        }

        let reg: RegistrationResult = lock.withLock {
            let decision = pollStatusLocked(requestId: requestId, normalizedInput: normalizedInput, nowMs: nowMs)
            guard case .pending = decision,
                  clampedWaitMs > 0,
                  totalWaiterCount < Self.maxConcurrentLongPollWaiters,
                  let record = requests[requestId]
            else {
                return .immediate(decision)
            }

            let remainingMs = max(1, record.request.expiresAtMs - nowMs)
            let effectiveWaitMs = Int(min(Int64(clampedWaitMs), remainingMs))
            let waiterId = UUID()
            let timeoutItem = DispatchWorkItem { [weak self] in
                self?.fireWaiterTimeout(requestId: requestId, waiterId: waiterId, now: now)
            }
            let waiter = PairingWaiter(
                id: waiterId,
                normalizedCode: normalizedInput,
                timeoutItem: timeoutItem,
                completion: completion
            )
            waiters[requestId, default: []].append(waiter)
            totalWaiterCount += 1
            return .registered(waiterId: waiterId, effectiveWaitMs: effectiveWaitMs, timeoutItem: timeoutItem)
        }

        switch reg {
        case let .immediate(decision):
            completion(decision)
            return {}
        case let .registered(waiterId, effectiveWaitMs, timeoutItem):
            waiterQueue.asyncAfter(deadline: .now() + .milliseconds(effectiveWaitMs), execute: timeoutItem)
            return { [weak self] in
                self?.cancelWaiter(requestId: requestId, waiterId: waiterId)
            }
        }
    }

    public var activeLongPollWaiterCount: Int {
        lock.withLock { totalWaiterCount }
    }

    private func pollStatusLocked(
        requestId: String,
        normalizedInput: String,
        nowMs: Int64
    ) -> PairingRequestDecision {
        guard var record = requests[requestId],
              Self.constantTimeEqual(record.normalizedCode, normalizedInput)
        else {
            return .notFound
        }
        switch record.state {
        case .pending, .approving:
            return record.request.expiresAtMs > nowMs ? .pending : .rejected
        case .rejected:
            return .rejected
        case let .approved(grantId, token, expiresAtMs):
            guard let token else {
                return .notFound
            }
            let eph = record.request.clientEphemeralPublicKey
            record.state = .approved(grantId: grantId, oneTimeToken: nil, expiresAtMs: expiresAtMs)
            requests[requestId] = record
            return .approved(grantId: grantId, token: token, expiresAtMs: expiresAtMs, clientEphemeralPublicKey: eph)
        }
    }

    private func detachWaitersLocked(
        for requestId: String,
        nowMs: Int64
    ) -> [(PairingRequestDecision, @Sendable (PairingRequestDecision) -> Void)] {
        guard let list = waiters.removeValue(forKey: requestId), !list.isEmpty else {
            return []
        }
        totalWaiterCount -= list.count
        var deliveries: [(PairingRequestDecision, @Sendable (PairingRequestDecision) -> Void)] = []
        deliveries.reserveCapacity(list.count)
        for waiter in list {
            waiter.timeoutItem.cancel()
            let decision = pollStatusLocked(
                requestId: requestId,
                normalizedInput: waiter.normalizedCode,
                nowMs: nowMs
            )
            deliveries.append((decision, waiter.completion))
        }
        return deliveries
    }

    private func notifyDetachedWaiters(
        _ deliveries: [(PairingRequestDecision, @Sendable (PairingRequestDecision) -> Void)]
    ) {
        guard !deliveries.isEmpty else { return }
        waiterQueue.async {
            for (decision, completion) in deliveries {
                completion(decision)
            }
        }
    }

    private func fireWaiterTimeout(requestId: String, waiterId: UUID, now: @Sendable () -> Date) {
        let nowMs = Int64(now().timeIntervalSince1970 * 1000)
        let delivery: (PairingRequestDecision, @Sendable (PairingRequestDecision) -> Void)? = lock.withLock {
            guard var list = waiters[requestId],
                  let idx = list.firstIndex(where: { $0.id == waiterId })
            else {
                return nil
            }
            let waiter = list.remove(at: idx)
            if list.isEmpty {
                waiters.removeValue(forKey: requestId)
            } else {
                waiters[requestId] = list
            }
            totalWaiterCount -= 1
            let decision = pollStatusLocked(
                requestId: requestId,
                normalizedInput: waiter.normalizedCode,
                nowMs: nowMs
            )
            return (decision, waiter.completion)
        }
        if let (decision, completion) = delivery {
            completion(decision)
        }
    }

    private func cancelWaiter(requestId: String, waiterId: UUID) {
        let timeoutItem: DispatchWorkItem? = lock.withLock {
            guard var list = waiters[requestId],
                  let idx = list.firstIndex(where: { $0.id == waiterId })
            else {
                return nil
            }
            let waiter = list.remove(at: idx)
            if list.isEmpty {
                waiters.removeValue(forKey: requestId)
            } else {
                waiters[requestId] = list
            }
            totalWaiterCount -= 1
            return waiter.timeoutItem
        }
        timeoutItem?.cancel()
    }

    private static func normalizeCode(_ raw: String) -> String {
        raw.filter(\.isNumber)
    }

    private static func constantTimeEqual(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for i in 0 ..< a.count {
            diff |= a[i] ^ b[i]
        }
        return diff == 0
    }
}

public struct LocalControlHTTPRequest: Equatable, Sendable {
    public let method: String
    public let path: String
    public let query: [String: String]
    public let headers: [String: String]
    public let body: Data

    public init(
        method: String,
        path: String,
        query: [String: String] = [:],
        headers: [String: String] = [:],
        body: Data = Data()
    ) {
        self.method = method
        self.path = path
        self.query = query
        self.headers = Dictionary(uniqueKeysWithValues: headers.map { ($0.key.lowercased(), $0.value) })
        self.body = body
    }

    init(
        method: String,
        path: String,
        query: [String: String],
        lowercasedHeaders: [String: String],
        body: Data
    ) {
        self.method = method
        self.path = path
        self.query = query
        self.headers = lowercasedHeaders
        self.body = body
    }
}

public struct LocalControlHTTPResponse: Equatable, Sendable {
    public let status: Int
    public let body: Data

    public static func json(_ status: Int, object: [String: Any]) -> LocalControlHTTPResponse {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        return LocalControlHTTPResponse(status: status, body: data)
    }
}

/// 原生局域网/VPN 直连 HTTP 控制与配对服务（基于 Apple Network.framework，零外部二进制）。
///
/// 端点：
/// - `GET /v1/local/health`：公开设备 ID、展示名与 Ed25519 公钥指纹，供 iOS RouteSelector 健康探测与指纹钉扎。
/// - `POST /v1/local/pair` & `GET /v1/local/pair/status`：核对 6 位短码并等待 Mac 本机显式确认。
/// - `POST /v1/local/command`：强制校验 Bearer 令牌哈希、设备绑定与本地策略后执行命令。
public final class LocalControlServer: @unchecked Sendable {
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "com.cicada.local.control.server")
    private let requestQueue = DispatchQueue(label: "com.cicada.local.control.requests", qos: .userInitiated, attributes: .concurrent)
    private let metadata: BonjourAdvertisementMetadata
    private let identity: RelayIdentity?
    private let grantStore: ClientGrantStore
    public let pairingCoordinator: LocalPairingCoordinator
    private let relayURLProvider: (@Sendable () -> String?)?
    private let modelTag: String?
    private let commandExecutor: @Sendable (_ command: String, _ params: [String: String]) -> CommandExecutionResult

    private struct ActiveConnectionEntry {
        let connection: NWConnection
        let peerKey: String
    }

    private var listener: NWListener?
    private var activePort: UInt16?
    private var pathMonitor: NWPathMonitor?
    private var lastAdvertisedHost: String?
    private var failureRetryCount = 0
    private var advertiseBonjourEnabled = true
    private var activeConnections: [ObjectIdentifier: ActiveConnectionEntry] = [:]
    private var activeConnectionsByPeer: [String: Int] = [:]
    private var seenNonces: [String: Int64] = [:]
    private var lastNoncePruneMs: Int64 = 0

    public init(
        metadata: BonjourAdvertisementMetadata,
        identity: RelayIdentity? = nil,
        grantStore: ClientGrantStore = ClientGrantStore(),
        pairingCoordinator: LocalPairingCoordinator = LocalPairingCoordinator(),
        relayURLProvider: (@Sendable () -> String?)? = nil,
        modelTag: String? = nil,
        commandExecutor: @escaping @Sendable (_ command: String, _ params: [String: String]) -> CommandExecutionResult
    ) {
        self.metadata = metadata
        self.identity = identity
        self.grantStore = grantStore
        self.pairingCoordinator = pairingCoordinator
        self.relayURLProvider = relayURLProvider
        self.modelTag = modelTag
        self.commandExecutor = commandExecutor
    }

    public var isRunning: Bool {
        lock.withLock { listener != nil }
    }

    public var listeningPort: UInt16? {
        lock.withLock { activePort }
    }

    public func start(advertiseBonjour: Bool = true, port: UInt16? = nil) throws {
        stop()
        lock.withLock { advertiseBonjourEnabled = advertiseBonjour }

        let params = NWParameters.tcp
        params.includePeerToPeer = false
        params.allowLocalEndpointReuse = true
        let newListener: NWListener
        if let port, let nwPort = NWEndpoint.Port(rawValue: port) {
            newListener = try NWListener(using: params, on: nwPort)
        } else {
            newListener = try NWListener(using: params)
        }

        if advertiseBonjour {
            let resolvedHost = Self.resolveLocalLANHost()
            lock.withLock { lastAdvertisedHost = resolvedHost }
            var txtDict = metadata.makeTXTDictionary()
            if let port {
                txtDict["port"] = String(port)
            }
            if let host = resolvedHost {
                txtDict["host"] = host
            }
            newListener.service = NWListener.Service(
                name: metadata.displayName,
                type: BonjourAdvertisementMetadata.serviceType,
                txtRecord: NWTXTRecord(txtDict)
            )
        }

        newListener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                let boundPort = newListener.port?.rawValue
                let resolvedHost = Self.resolveLocalLANHost()
                self.lock.withLock {
                    self.activePort = boundPort
                    self.lastAdvertisedHost = resolvedHost
                    self.failureRetryCount = 0
                }
                if advertiseBonjour, let boundPort {
                    self.updateBonjourServiceRecord(listener: newListener, port: boundPort, host: resolvedHost)
                }
            case .failed:
                let shouldRetry: Bool = self.lock.withLock {
                    guard self.listener === newListener else { return false }
                    self.listener = nil
                    self.activePort = nil
                    if port != nil {
                        return true
                    }
                    guard self.failureRetryCount < 5 else { return false }
                    self.failureRetryCount += 1
                    return true
                }
                if shouldRetry {
                    if port != nil {
                        try? self.start(advertiseBonjour: advertiseBonjour, port: nil)
                    } else {
                        self.queue.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                            guard let self, !self.isRunning else { return }
                            try? self.start(advertiseBonjour: advertiseBonjour, port: nil)
                        }
                    }
                }
            default:
                break
            }
        }

        newListener.newConnectionHandler = { [weak self] connection in
            self?.handleConnection(connection)
        }

        lock.withLock {
            listener = newListener
        }
        newListener.start(queue: queue)

        if advertiseBonjour {
            startNetworkPathMonitor()
        }
    }

    private func updateBonjourServiceRecord(listener: NWListener, port: UInt16, host: String?) {
        var txtDict = metadata.makeTXTDictionary()
        txtDict["port"] = String(port)
        if let host, !host.isEmpty {
            txtDict["host"] = host
        }
        listener.service = NWListener.Service(
            name: metadata.displayName,
            type: BonjourAdvertisementMetadata.serviceType,
            txtRecord: NWTXTRecord(txtDict)
        )
    }

    private func startNetworkPathMonitor() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self, path.status == .satisfied else { return }
            let resolvedHost = Self.resolveLocalLANHost()
            enum Action {
                case refresh(NWListener, UInt16)
                case revive(Bool)
                case none
            }
            let action: Action = self.lock.withLock {
                if let currentListener = self.listener {
                    // 监听器仍在启动或等待本地网络权限弹窗时 activePort 暂为 nil，切勿误判为已死亡而循环重启。
                    guard let currentPort = self.activePort else { return .none }
                    guard resolvedHost != self.lastAdvertisedHost else { return .none }
                    self.lastAdvertisedHost = resolvedHost
                    return .refresh(currentListener, currentPort)
                }
                // 仅当 listener 彻底停止（nil）时，在网络恢复后自动复活。
                self.failureRetryCount = 0
                return .revive(self.advertiseBonjourEnabled)
            }
            switch action {
            case let .refresh(targetListener, targetPort):
                self.updateBonjourServiceRecord(listener: targetListener, port: targetPort, host: resolvedHost)
            case let .revive(bonjour):
                try? self.start(advertiseBonjour: bonjour, port: 18787)
            case .none:
                break
            }
        }
        lock.withLock {
            pathMonitor?.cancel()
            pathMonitor = monitor
        }
        monitor.start(queue: queue)
    }

    public func stop() {
        let (active, monitor, connections): (NWListener?, NWPathMonitor?, [NWConnection]) = lock.withLock {
            let current = listener
            let currentMonitor = pathMonitor
            let conns = activeConnections.values.map(\.connection)
            listener = nil
            pathMonitor = nil
            activePort = nil
            lastAdvertisedHost = nil
            activeConnections.removeAll()
            activeConnectionsByPeer.removeAll()
            return (current, currentMonitor, conns)
        }
        monitor?.cancel()
        active?.cancel()
        for conn in connections {
            conn.cancel()
        }
    }

    /// 纯请求处理器：便于在单元测试与真实 NWConnection 中共用同一套安全边界逻辑。
    public func handleHTTPRequest(_ request: LocalControlHTTPRequest) -> LocalControlHTTPResponse {
        switch (request.method.uppercased(), request.path) {
        case ("GET", "/v1/local/health"):
            return handleHealth(request)

        case ("POST", "/v1/local/pair"):
            return handlePairSubmit(request)

        case ("GET", "/v1/local/pair/status"):
            return handlePairStatus(request)

        case ("POST", "/v1/local/command"):
            return handleLocalCommand(request)

        default:
            return LocalControlHTTPResponse.json(404, object: [
                "ok": false,
                "code": "not_found",
                "error": "Endpoint not found.",
            ])
        }
    }

    private func handleHealth(_ request: LocalControlHTTPRequest) -> LocalControlHTTPResponse {
        var payload: [String: Any] = [
            "ok": true,
            "device_id": metadata.deviceId,
            "display_name": metadata.displayName,
            "public_key_fingerprint": metadata.publicKeyFingerprint,
            "protocol_version": metadata.protocolVersion,
            "auth_required": true,
        ]
        if let identity {
            let nonce = (request.query["nonce"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let tsMs = Int64(Date().timeIntervalSince1970 * 1000)
            let challenge = "cicada-local-health-v1|\(metadata.deviceId)|\(nonce)|\(tsMs)"
            if let sig = try? identity.signBase64(Data(challenge.utf8)) {
                payload["public_key"] = identity.signingPublicKeyBase64
                payload["nonce"] = nonce
                payload["timestamp_ms"] = tsMs
                payload["signature"] = sig
            }
        }
        return LocalControlHTTPResponse.json(200, object: payload)
    }

    private func handlePairSubmit(_ request: LocalControlHTTPRequest) -> LocalControlHTTPResponse {
        guard let obj = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any],
              let clientId = obj["client_id"] as? String, !clientId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let pairingCode = obj["pairing_code"] as? String
        else {
            return LocalControlHTTPResponse.json(400, object: [
                "ok": false,
                "code": "invalid_pairing_request",
                "error": "client_id and pairing_code are required.",
            ])
        }

        let clientName = (obj["client_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "iOS Client"
        let clientFingerprint = (obj["client_fingerprint"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let clientEphemeral = (obj["client_ephemeral_public_key"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)

        switch pairingCoordinator.submitPairingRequest(
            clientId: clientId.trimmingCharacters(in: .whitespacesAndNewlines),
            clientName: clientName,
            pairingCode: pairingCode,
            clientFingerprint: clientFingerprint,
            clientEphemeralPublicKey: (clientEphemeral?.isEmpty == false) ? clientEphemeral : nil
        ) {
        case let .success(pending):
            return LocalControlHTTPResponse.json(202, object: [
                "ok": true,
                "status": "pending_confirmation",
                "pairing_request_id": pending.requestId,
                "device_id": metadata.deviceId,
                "public_key_fingerprint": metadata.publicKeyFingerprint,
                "expires_at": pending.expiresAtMs,
            ])
        case let .failure(.rateLimited(msg)):
            return LocalControlHTTPResponse.json(429, object: [
                "ok": false,
                "code": "pairing_rate_limited",
                "error": msg,
            ])
        case let .failure(.message(msg)):
            return LocalControlHTTPResponse.json(403, object: [
                "ok": false,
                "code": "pairing_code_invalid",
                "error": msg,
            ])
        }
    }

    private func handlePairStatus(_ request: LocalControlHTTPRequest) -> LocalControlHTTPResponse {
        guard let requestId = request.query["request_id"], !requestId.isEmpty,
              let pairingCode = request.headers["x-pairing-code"], !pairingCode.isEmpty
        else {
            return LocalControlHTTPResponse.json(400, object: [
                "ok": false,
                "code": "missing_pairing_proof",
                "error": "request_id and X-Pairing-Code are required.",
            ])
        }

        let decision = pairingCoordinator.pollStatus(requestId: requestId, pairingCode: pairingCode)
        return formatPairStatusResponse(decision: decision, requestId: requestId, pairingCode: pairingCode)
    }

    private func formatPairStatusResponse(
        decision: PairingRequestDecision,
        requestId: String,
        pairingCode: String
    ) -> LocalControlHTTPResponse {
        switch decision {
        case .pending:
            return LocalControlHTTPResponse.json(202, object: [
                "ok": true,
                "status": "pending_confirmation",
            ])
        case let .approved(grantId, token, expiresAtMs, clientEphemeralPublicKey):
            var payload: [String: Any] = [
                "ok": true,
                "status": "approved",
                "device_id": metadata.deviceId,
                "grant_id": grantId,
                "expires_at": expiresAtMs,
                "public_key_fingerprint": metadata.publicKeyFingerprint,
            ]
            payload.merge(relayMetadata(requestId: requestId)) { _, value in value }
            if let modelTag, !modelTag.isEmpty {
                payload["model"] = modelTag
            }
            if let clientEphB64 = clientEphemeralPublicKey,
               let sealed = Self.encryptTokenForClient(
                   token: token,
                   pairingCode: pairingCode,
                   clientEphemeralPublicKeyBase64: clientEphB64
               )
            {
                payload["encrypted_token"] = sealed.sealedBoxBase64
                payload["server_ephemeral_public_key"] = sealed.serverEphemeralPublicKeyBase64
            } else {
                payload["token"] = token
            }
            return LocalControlHTTPResponse.json(200, object: payload)
        case .rejected:
            return LocalControlHTTPResponse.json(403, object: [
                "ok": false,
                "status": "rejected",
                "code": "pairing_rejected",
                "error": "Pairing request was rejected on Mac.",
            ])
        case .notFound:
            return LocalControlHTTPResponse.json(404, object: [
                "ok": false,
                "code": "pairing_not_found",
                "error": "Pairing request not found or token already claimed.",
            ])
        }
    }

    /// 只在配对获批或已授权的状态查询中下发。空地址表示 Mac 已关闭远程连接。
    private func relayMetadata(requestId: String) -> [String: String] {
        guard let identity, let relayURLProvider else { return [:] }
        let address = relayURLProvider() ?? ""
        let message = "cicada-relay-url-v1|\(metadata.deviceId)|\(requestId)|\(address)"
        guard let signature = try? identity.signBase64(Data(message.utf8)) else { return [:] }
        return [
            "relay_url": address,
            "relay_public_key": identity.signingPublicKeyBase64,
            "relay_signature": signature,
        ]
    }

    private func handleLocalCommand(_ request: LocalControlHTTPRequest) -> LocalControlHTTPResponse {
        guard let obj = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any] else {
            return LocalControlHTTPResponse.json(400, object: [
                "ok": false,
                "code": "invalid_json",
                "error": "Request body must be valid JSON.",
            ])
        }

        let targetDeviceId = (obj["device_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard targetDeviceId == metadata.deviceId else {
            return LocalControlHTTPResponse.json(403, object: [
                "ok": false,
                "code": "device_mismatch",
                "error": "Target device_id does not match this Mac.",
            ])
        }

        let command = ((obj["command"] as? String) ?? (obj["action"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty else {
            return LocalControlHTTPResponse.json(400, object: [
                "ok": false,
                "code": "invalid_command",
                "error": "command is required.",
            ])
        }

        // Primary LAN auth: HMAC-SHA256 signed headers (never sends plaintext Bearer token over LAN).
        let auth: ClientGrantAuthorization
        if let grantId = request.headers["x-cicada-grant-id"],
           let tsText = request.headers["x-cicada-timestamp"],
           let nonce = request.headers["x-cicada-nonce"],
           let sig = request.headers["x-cicada-signature"]
        {
            guard let tsMs = Int64(tsText), nonce.count >= 8, nonce.count <= 128 else {
                return LocalControlHTTPResponse.json(401, object: [
                    "ok": false,
                    "command": command,
                    "code": "invalid_signature_headers",
                    "error": "Invalid LAN signature timestamp or nonce.",
                ])
            }
            let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
            guard abs(nowMs - tsMs) <= 60_000 else {
                return LocalControlHTTPResponse.json(401, object: [
                    "ok": false,
                    "command": command,
                    "code": "signature_expired",
                    "error": "LAN request timestamp is outside the ±60s window.",
                ])
            }
            let bodyHashHex = Self.sha256Hex(request.body)
            let signingMessage = "POST\n\(request.path)\n\(tsMs)\n\(nonce)\n\(bodyHashHex)"
            auth = grantStore.authorizeHMAC(
                grantId: grantId,
                deviceId: metadata.deviceId,
                command: command,
                signingMessage: signingMessage,
                signatureBase64: sig
            )
            // 先完成 HMAC 验签再登记防重放 nonce，避免未授权流量灌爆内存表。
            if auth.allowed {
                guard recordUniqueNonce(nonce, nowMs: nowMs) else {
                    return LocalControlHTTPResponse.json(401, object: [
                        "ok": false,
                        "command": command,
                        "code": "signature_replayed",
                        "error": "LAN request nonce was already used.",
                    ])
                }
            }
        } else {
            let authHeader = request.headers["authorization"] ?? ""
            guard authHeader.hasPrefix("Bearer ") else {
                return LocalControlHTTPResponse.json(401, object: [
                    "ok": false,
                    "code": "invalid_token",
                    "error": "Signed LAN auth headers (or Bearer token) are required.",
                ])
            }
            let token = String(authHeader.dropFirst("Bearer ".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            auth = grantStore.authorizeToken(token, deviceId: metadata.deviceId, command: command)
        }

        guard auth.allowed else {
            let status = (auth.code == "invalid_token" || auth.code == "invalid_signature") ? 401 : 403
            return LocalControlHTTPResponse.json(status, object: [
                "ok": false,
                "command": command,
                "code": auth.code ?? "unauthorized",
                "error": auth.error ?? "Unauthorized.",
            ])
        }

        var params: [String: String] = [:]
        let rawParams = (obj["params"] as? [String: Any]) ?? (obj["arguments"] as? [String: Any]) ?? [:]
        for (key, value) in rawParams {
            if let str = value as? String {
                params[key] = str
            } else if let num = value as? NSNumber {
                params[key] = num.stringValue
            }
        }

        guard let authorizedParams = MacOSCommandGateway.authorizedParameters(
            command: command, params: params, authorization: auth
        ) else {
            return LocalControlHTTPResponse.json(403, object: [
                "ok": false, "command": command, "code": "command_not_allowed", "error": "未获此操作的控制权",
            ])
        }
        let started = Date()
        let result = commandExecutor(command, authorizedParams)
        let latencyMs = max(1, Int((Date().timeIntervalSince(started) * 1000.0).rounded()))

        var payload: [String: Any] = [
            "ok": result.success,
            "command": command,
            "message": result.message,
            "latency_ms": latencyMs,
        ]
        if command == "status", result.success, let requestId = obj["request_id"] as? String, !requestId.isEmpty {
            payload["data"] = (result.data ?? [:]).merging(relayMetadata(requestId: requestId)) { _, value in value }
        } else if let data = result.data {
            payload["data"] = data
        }
        return LocalControlHTTPResponse.json(result.success ? 200 : 400, object: payload)
    }

    private static let hexDigits: [UInt8] = Array("0123456789abcdef".utf8)
    private static let nonceTTLMs: Int64 = 120_000
    private static let noncePruneIntervalMs: Int64 = 30_000
    private static let maxSeenNonces = 4096

    static func sha256Hex(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return String(unsafeUninitializedCapacity: 64) { buffer in
            var idx = 0
            for byte in digest {
                buffer[idx] = hexDigits[Int(byte >> 4)]
                buffer[idx + 1] = hexDigits[Int(byte & 0x0F)]
                idx += 2
            }
            return 64
        }
    }

    private func recordUniqueNonce(_ nonce: String, nowMs: Int64) -> Bool {
        lock.withLock {
            let cutoff = nowMs - Self.nonceTTLMs
            if let existing = seenNonces[nonce], existing >= cutoff {
                return false
            }
            let shouldSweep = seenNonces.count >= Self.maxSeenNonces
                || (seenNonces.count > 256 && nowMs - lastNoncePruneMs >= Self.noncePruneIntervalMs)
            if shouldSweep {
                seenNonces = seenNonces.filter { $0.value >= cutoff }
                lastNoncePruneMs = nowMs
                if seenNonces.count >= Self.maxSeenNonces,
                   let oldestKey = seenNonces.min(by: { $0.value < $1.value })?.key
                {
                    seenNonces.removeValue(forKey: oldestKey)
                }
            }
            seenNonces[nonce] = nowMs
            return true
        }
    }

    static func encryptTokenForClient(
        token: String,
        pairingCode: String,
        clientEphemeralPublicKeyBase64: String
    ) -> (sealedBoxBase64: String, serverEphemeralPublicKeyBase64: String)? {
        guard let clientRaw = Data(base64Encoded: clientEphemeralPublicKeyBase64),
              let clientPub = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: clientRaw)
        else { return nil }

        let serverPriv = Curve25519.KeyAgreement.PrivateKey()
        guard let shared = try? serverPriv.sharedSecretFromKeyAgreement(with: clientPub) else { return nil }
        let normalizedCode = pairingCode.filter(\.isNumber)
        let symKey = shared.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: Data(normalizedCode.utf8),
            sharedInfo: Data("cicada-pair-token-v1".utf8),
            outputByteCount: 32
        )
        guard let sealed = try? AES.GCM.seal(Data(token.utf8), using: symKey),
              let combined = sealed.combined
        else { return nil }

        return (
            sealedBoxBase64: combined.base64EncodedString(),
            serverEphemeralPublicKeyBase64: serverPriv.publicKey.rawRepresentation.base64EncodedString()
        )
    }

    // MARK: - Bounded Incremental HTTP/1.1 Transport over NWConnection

    static let maxHTTPRequestBytes = 65_536
    static let maxHTTPHeaderBytes = 16_384
    static let maxConcurrentConnections = 128
    static let maxConnectionsPerNonLoopbackIP = 24
    static let maxConnectionsPerLoopbackIP = 96
    static let maxRequestsPerKeepAliveConnection = 100
    static let headerReadTimeoutSeconds: TimeInterval = 2.0
    static let bodyReadTimeoutSeconds: TimeInterval = 5.0
    static let keepAliveIdleTimeoutSeconds: TimeInterval = 12.0
    static let writeTimeoutSeconds: TimeInterval = 3.0

    var headerReadTimeout: TimeInterval = LocalControlServer.headerReadTimeoutSeconds
    var bodyReadTimeout: TimeInterval = LocalControlServer.bodyReadTimeoutSeconds
    var keepAliveIdleTimeout: TimeInterval = LocalControlServer.keepAliveIdleTimeoutSeconds
    var writeTimeout: TimeInterval = LocalControlServer.writeTimeoutSeconds

    var activeConnectionCount: Int {
        lock.withLock { activeConnections.count }
    }

    struct ParsedHTTPHead {
        let method: String
        let path: String
        let query: [String: String]
        let headers: [String: String]
        let contentLength: Int
        let bodyStartOffset: Int
        let keepAlive: Bool
    }

    enum HTTPFrameStatus {
        case needMoreData
        case complete(request: LocalControlHTTPRequest, keepAlive: Bool)
        case payloadTooLarge
        case malformed
    }

    /// Per-connection incremental mutable framing buffer.
    /// Accessed exclusively on `LocalControlServer.queue` so `storage` mutates in-place without CoW copies,
    /// scans only newly appended bytes for `\r\n\r\n`, and parses headers exactly once per request.
    final class HTTPConnectionBuffer {
        private var storage = Data()
        private var headerScanOffset = 0
        private var parsedHead: ParsedHTTPHead?
        private let maxRequestBytes: Int
        private let maxHeaderBytes: Int

        init(
            maxRequestBytes: Int = LocalControlServer.maxHTTPRequestBytes,
            maxHeaderBytes: Int = LocalControlServer.maxHTTPHeaderBytes
        ) {
            self.maxRequestBytes = maxRequestBytes
            self.maxHeaderBytes = maxHeaderBytes
            self.storage.reserveCapacity(4096)
        }

        var isEmpty: Bool {
            storage.isEmpty && parsedHead == nil
        }

        var hasParsedHead: Bool {
            parsedHead != nil
        }

        var hasBufferedBytes: Bool {
            !storage.isEmpty
        }

        func append(_ chunk: Data) -> HTTPFrameStatus {
            if !chunk.isEmpty {
                if parsedHead == nil && storage.count + chunk.count > maxRequestBytes {
                    return .payloadTooLarge
                }
                if let head = parsedHead {
                    let expectedTotal = head.bodyStartOffset + head.contentLength
                    if expectedTotal > maxRequestBytes {
                        return .payloadTooLarge
                    }
                    if storage.count + chunk.count > maxRequestBytes && storage.count < expectedTotal {
                        // Allow pipelined bytes only within a single bounded buffer budget.
                        let needed = expectedTotal - storage.count
                        if chunk.count > needed && storage.count + chunk.count > maxRequestBytes * 2 {
                            return .payloadTooLarge
                        }
                    }
                }
                storage.append(chunk)
            }
            return tryExtractRequest()
        }

        func tryExtractRequest() -> HTTPFrameStatus {
            if parsedHead == nil {
                let searchStart = max(0, headerScanOffset - 3)
                guard let sepOffset = Self.findHeaderTerminator(in: storage, startingAt: searchStart) else {
                    headerScanOffset = storage.count
                    if storage.count > maxHeaderBytes || storage.count > maxRequestBytes {
                        return .payloadTooLarge
                    }
                    return .needMoreData
                }
                if sepOffset > maxHeaderBytes {
                    return .payloadTooLarge
                }
                let headStart = storage.startIndex
                let headEnd = storage.index(headStart, offsetBy: sepOffset)
                guard let head = LocalControlServer.parseHTTPHead(storage[headStart ..< headEnd], bodyStartOffset: sepOffset + 4) else {
                    return .malformed
                }
                if head.bodyStartOffset + head.contentLength > maxRequestBytes {
                    return .payloadTooLarge
                }
                let expectedTotal = head.bodyStartOffset + head.contentLength
                if expectedTotal > storage.count {
                    storage.reserveCapacity(expectedTotal)
                }
                parsedHead = head
            }

            guard let head = parsedHead else {
                return .needMoreData
            }
            let totalNeeded = head.bodyStartOffset + head.contentLength
            guard storage.count >= totalNeeded else {
                return .needMoreData
            }

            let base = storage.startIndex
            let body: Data
            if head.contentLength > 0 {
                let bodyStart = storage.index(base, offsetBy: head.bodyStartOffset)
                let bodyEnd = storage.index(base, offsetBy: totalNeeded)
                body = Data(storage[bodyStart ..< bodyEnd])
            } else {
                body = Data()
            }

            if totalNeeded == storage.count {
                storage.removeAll(keepingCapacity: true)
            } else {
                let remainderStart = storage.index(base, offsetBy: totalNeeded)
                storage = Data(storage[remainderStart...])
            }
            headerScanOffset = 0
            parsedHead = nil

            let request = LocalControlHTTPRequest(
                method: head.method,
                path: head.path,
                query: head.query,
                lowercasedHeaders: head.headers,
                body: body
            )
            return .complete(request: request, keepAlive: head.keepAlive)
        }

        static func findHeaderTerminator(in data: Data, startingAt start: Int) -> Int? {
            let count = data.count
            guard count >= 4, start <= count - 4 else { return nil }
            return data.withUnsafeBytes { raw -> Int? in
                guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return nil }
                var i = start
                let limit = count - 3
                while i < limit {
                    if base[i] == 0x0D, base[i + 1] == 0x0A, base[i + 2] == 0x0D, base[i + 3] == 0x0A {
                        return i
                    }
                    i += 1
                }
                return nil
            }
        }
    }

    private final class ConnectionState: @unchecked Sendable {
        let buffer = HTTPConnectionBuffer()
        var requestsHandled = 0
        var activeTimer: DispatchWorkItem?
        var activeTimerKind: TimerKind = .none
        var cancelLongPoll: (@Sendable () -> Void)?
        var closed = false

        enum TimerKind {
            case none
            case keepAliveIdle
            case headerRead
            case bodyRead
            case write
        }

        func cancelTimer() {
            activeTimer?.cancel()
            activeTimer = nil
            activeTimerKind = .none
        }

        func cancelPendingWaiter() {
            let cancel = cancelLongPoll
            cancelLongPoll = nil
            cancel?()
        }
    }

    static func classifyPeer(endpoint: NWEndpoint) -> (peerKey: String, isLoopback: Bool) {
        guard case let .hostPort(host, _) = endpoint else {
            return ("unknown", false)
        }
        switch host {
        case let .ipv4(addr):
            let bytes = addr.rawValue
            let isLoopback = bytes.count == 4 && bytes[bytes.startIndex] == 127
            let ip = bytes.map(String.init).joined(separator: ".")
            return ("v4:\(ip)", isLoopback)
        case let .ipv6(addr):
            let bytes = addr.rawValue
            var isLoopback = false
            if bytes.count == 16 {
                let b = Array(bytes)
                let isV6Loopback = b[0 ..< 15].allSatisfy { $0 == 0 } && b[15] == 1
                let isV4MappedLoopback = b[0 ..< 10].allSatisfy { $0 == 0 }
                    && b[10] == 0xFF && b[11] == 0xFF
                    && b[12] == 127
                isLoopback = isV6Loopback || isV4MappedLoopback
            }
            let rawText = String(describing: addr)
            let stripped = rawText.split(separator: "%", maxSplits: 1).first.map(String.init) ?? rawText
            return ("v6:\(stripped)", isLoopback)
        case let .name(name, _):
            let lower = name.lowercased()
            let isLoopback = lower == "localhost" || lower == "127.0.0.1" || lower == "::1"
            return ("host:\(lower)", isLoopback)
        @unknown default:
            return ("unknown", false)
        }
    }

    static func shouldAdmitConnection(
        totalActive: Int,
        peerActive: Int,
        isLoopback: Bool,
        maxTotal: Int = maxConcurrentConnections,
        maxPerNonLoopbackIP: Int = maxConnectionsPerNonLoopbackIP,
        maxPerLoopbackIP: Int = maxConnectionsPerLoopbackIP
    ) -> Bool {
        guard totalActive < maxTotal else { return false }
        let peerLimit = isLoopback ? maxPerLoopbackIP : maxPerNonLoopbackIP
        return peerActive < peerLimit
    }

    private func handleConnection(_ connection: NWConnection) {
        let key = ObjectIdentifier(connection)
        let peer = Self.classifyPeer(endpoint: connection.endpoint)
        let accepted: Bool = lock.withLock {
            let currentPeerCount = activeConnectionsByPeer[peer.peerKey, default: 0]
            guard Self.shouldAdmitConnection(
                totalActive: activeConnections.count,
                peerActive: currentPeerCount,
                isLoopback: peer.isLoopback
            ) else {
                return false
            }
            activeConnections[key] = ActiveConnectionEntry(connection: connection, peerKey: peer.peerKey)
            activeConnectionsByPeer[peer.peerKey] = currentPeerCount + 1
            return true
        }
        guard accepted else {
            connection.cancel()
            return
        }

        let connState = ConnectionState()
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            switch state {
            case .cancelled, .failed:
                connState.closed = true
                connState.cancelTimer()
                connState.cancelPendingWaiter()
                if let connection {
                    self?.releaseConnection(connection)
                }
            default:
                break
            }
        }

        connection.start(queue: queue)
        armConnectionTimer(on: connection, state: connState, kind: .headerRead, timeout: headerReadTimeout)
        receiveHTTPFrames(on: connection, state: connState)
    }

    private func releaseConnection(_ connection: NWConnection) {
        let key = ObjectIdentifier(connection)
        lock.withLock {
            guard let removed = activeConnections.removeValue(forKey: key) else { return }
            let remaining = (activeConnectionsByPeer[removed.peerKey] ?? 1) - 1
            if remaining <= 0 {
                activeConnectionsByPeer.removeValue(forKey: removed.peerKey)
            } else {
                activeConnectionsByPeer[removed.peerKey] = remaining
            }
        }
    }

    private func closeConnection(_ connection: NWConnection, state: ConnectionState) {
        guard !state.closed else { return }
        state.closed = true
        state.cancelTimer()
        state.cancelPendingWaiter()
        releaseConnection(connection)
        connection.cancel()
    }

    private func armConnectionTimer(
        on connection: NWConnection,
        state: ConnectionState,
        kind: ConnectionState.TimerKind,
        timeout: TimeInterval
    ) {
        state.cancelTimer()
        guard !state.closed else { return }
        let workItem = DispatchWorkItem { [weak self, weak connection] in
            guard let self, let connection else { return }
            self.closeConnection(connection, state: state)
        }
        state.activeTimer = workItem
        state.activeTimerKind = kind
        queue.asyncAfter(deadline: .now() + timeout, execute: workItem)
    }

    private func receiveHTTPFrames(on connection: NWConnection, state: ConnectionState) {
        guard !state.closed else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, isComplete, error in
            guard let self else {
                state.cancelTimer()
                state.cancelPendingWaiter()
                connection.cancel()
                return
            }
            guard !state.closed else { return }
            if error != nil {
                self.closeConnection(connection, state: state)
                return
            }

            let chunk = data ?? Data()
            if chunk.isEmpty && isComplete {
                if state.buffer.isEmpty {
                    // Clean EOF on idle keep-alive or empty connection.
                    self.closeConnection(connection, state: state)
                    return
                }
                let bad = LocalControlHTTPResponse.json(400, object: [
                    "ok": false,
                    "code": "bad_request",
                    "error": "Malformed HTTP request.",
                ])
                self.sendResponse(bad, keepAlive: false, on: connection, state: state)
                return
            }

            let hadHeadBefore = state.buffer.hasParsedHead
            let status = state.buffer.append(chunk)
            self.handleFrameStatus(
                status,
                hadHeadBefore: hadHeadBefore,
                isEOF: isComplete,
                on: connection,
                state: state
            )
        }
    }

    private func handleFrameStatus(
        _ status: HTTPFrameStatus,
        hadHeadBefore: Bool,
        isEOF: Bool,
        on connection: NWConnection,
        state: ConnectionState
    ) {
        switch status {
        case .payloadTooLarge:
            let tooLarge = LocalControlHTTPResponse.json(400, object: [
                "ok": false,
                "code": "payload_too_large",
                "error": "HTTP request exceeds 64 KiB limit.",
            ])
            sendResponse(tooLarge, keepAlive: false, on: connection, state: state)

        case .malformed:
            let bad = LocalControlHTTPResponse.json(400, object: [
                "ok": false,
                "code": "bad_request",
                "error": "Malformed HTTP request.",
            ])
            sendResponse(bad, keepAlive: false, on: connection, state: state)

        case .needMoreData:
            if isEOF {
                let bad = LocalControlHTTPResponse.json(400, object: [
                    "ok": false,
                    "code": "bad_request",
                    "error": "Malformed HTTP request.",
                ])
                sendResponse(bad, keepAlive: false, on: connection, state: state)
                return
            }
            if state.buffer.hasParsedHead {
                if !hadHeadBefore || state.activeTimerKind != .bodyRead {
                    armConnectionTimer(on: connection, state: state, kind: .bodyRead, timeout: bodyReadTimeout)
                }
            } else if state.activeTimerKind == .keepAliveIdle || state.activeTimerKind == .none {
                // First byte of a new request arrived on an idle keep-alive socket: tighten to header timeout.
                armConnectionTimer(on: connection, state: state, kind: .headerRead, timeout: headerReadTimeout)
            }
            receiveHTTPFrames(on: connection, state: state)

        case let .complete(parsed, requestedKeepAlive):
            state.cancelTimer()
            state.requestsHandled += 1
            let shouldKeepAlive = requestedKeepAlive
                && !isEOF
                && state.requestsHandled < Self.maxRequestsPerKeepAliveConnection
            dispatchParsedRequest(parsed, keepAlive: shouldKeepAlive, on: connection, state: state)
        }
    }

    private func dispatchParsedRequest(
        _ request: LocalControlHTTPRequest,
        keepAlive: Bool,
        on connection: NWConnection,
        state: ConnectionState
    ) {
        // Optional non-blocking long-poll on GET /v1/local/pair/status?request_id=...&wait_ms=...
        if request.method.uppercased() == "GET",
           request.path == "/v1/local/pair/status",
           let rawWait = request.query["wait_ms"],
           let parsedWaitMs = Int(rawWait),
           parsedWaitMs > 0
        {
            guard let requestId = request.query["request_id"], !requestId.isEmpty,
                  let pairingCode = request.headers["x-pairing-code"], !pairingCode.isEmpty
            else {
                let bad = LocalControlHTTPResponse.json(400, object: [
                    "ok": false,
                    "code": "missing_pairing_proof",
                    "error": "request_id and X-Pairing-Code are required.",
                ])
                sendResponse(bad, keepAlive: keepAlive, on: connection, state: state)
                return
            }

            let cancel = pairingCoordinator.pollOrWait(
                requestId: requestId,
                pairingCode: pairingCode,
                waitMs: parsedWaitMs
            ) { [weak self, weak connection] decision in
                guard let self, let connection else { return }
                let response = self.formatPairStatusResponse(
                    decision: decision,
                    requestId: requestId,
                    pairingCode: pairingCode
                )
                self.queue.async { [weak self, weak connection] in
                    guard let self, let connection, !state.closed else { return }
                    state.cancelLongPoll = nil
                    self.sendResponse(response, keepAlive: keepAlive, on: connection, state: state)
                }
            }
            // If pollOrWait completed synchronously and closed/replied already, cancel is a no-op;
            // otherwise store cancel so connection drop frees the waiter slot immediately.
            if !state.closed {
                state.cancelLongPoll = cancel
            } else {
                cancel()
            }
            return
        }

        requestQueue.async { [weak self, weak connection] in
            guard let self, let connection else { return }
            let response = self.handleHTTPRequest(request)
            self.queue.async { [weak self, weak connection] in
                guard let self, let connection, !state.closed else { return }
                self.sendResponse(response, keepAlive: keepAlive, on: connection, state: state)
            }
        }
    }

    static func isCompleteHTTPRequest(_ raw: Data) -> Bool {
        guard let sepOffset = HTTPConnectionBuffer.findHeaderTerminator(in: raw, startingAt: 0) else {
            return false
        }
        let bodyCount = raw.count - (sepOffset + 4)
        let headEnd = raw.index(raw.startIndex, offsetBy: sepOffset)
        guard let headText = String(data: raw[..<headEnd], encoding: .utf8)
            ?? String(data: raw[..<headEnd], encoding: .isoLatin1)
        else {
            return false
        }
        for line in headText.split(separator: "\r\n").dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                if key == "content-length" {
                    let rawLen = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                    if let expected = Int(rawLen), expected > 0 {
                        return bodyCount >= expected
                    }
                }
            }
        }
        return true
    }

    private func sendResponse(
        _ response: LocalControlHTTPResponse,
        keepAlive: Bool,
        on connection: NWConnection,
        state: ConnectionState
    ) {
        guard !state.closed else { return }
        let reason: String
        switch response.status {
        case 200: reason = "OK"
        case 202: reason = "Accepted"
        case 400: reason = "Bad Request"
        case 401: reason = "Unauthorized"
        case 403: reason = "Forbidden"
        case 404: reason = "Not Found"
        case 429: reason = "Too Many Requests"
        default: reason = "Error"
        }
        let connectionHeader = keepAlive
            ? "Connection: keep-alive\r\nKeep-Alive: timeout=\(Int(keepAliveIdleTimeout)), max=\(Self.maxRequestsPerKeepAliveConnection)"
            : "Connection: close"
        let header = "HTTP/1.1 \(response.status) \(reason)\r\nContent-Type: application/json\r\nContent-Length: \(response.body.count)\r\n\(connectionHeader)\r\n\r\n"
        var wire = Data()
        wire.reserveCapacity(header.utf8.count + response.body.count)
        wire.append(contentsOf: header.utf8)
        wire.append(response.body)

        armConnectionTimer(on: connection, state: state, kind: .write, timeout: writeTimeout)
        connection.send(content: wire, completion: .contentProcessed { [weak self, weak connection] sendError in
            guard let self, let connection else { return }
            guard !state.closed else { return }
            state.cancelTimer()
            if sendError != nil || !keepAlive {
                self.closeConnection(connection, state: state)
                return
            }
            if state.buffer.hasBufferedBytes {
                self.armConnectionTimer(on: connection, state: state, kind: .headerRead, timeout: self.headerReadTimeout)
                let nextStatus = state.buffer.tryExtractRequest()
                self.handleFrameStatus(nextStatus, hadHeadBefore: false, isEOF: false, on: connection, state: state)
            } else {
                self.armConnectionTimer(on: connection, state: state, kind: .keepAliveIdle, timeout: self.keepAliveIdleTimeout)
                self.receiveHTTPFrames(on: connection, state: state)
            }
        })
    }

    static func parseHTTPHead(_ headData: Data, bodyStartOffset: Int) -> ParsedHTTPHead? {
        guard let headText = String(data: headData, encoding: .utf8) ?? String(data: headData, encoding: .isoLatin1) else {
            return nil
        }
        let lines = headText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { return nil }
        let method = String(parts[0])
        let target = String(parts[1])
        let version = parts.count >= 3 ? String(parts[2]).uppercased() : "HTTP/1.1"

        let path: String
        var query: [String: String] = [:]
        if !target.contains("?") && !target.contains("%") {
            path = target
        } else {
            let components = URLComponents(string: "http://localhost" + target)
            path = components?.path ?? target
            for item in components?.queryItems ?? [] {
                if let value = item.value {
                    query[item.name] = value
                }
            }
        }

        var headers: [String: String] = [:]
        headers.reserveCapacity(max(4, lines.count - 1))
        for line in lines.dropFirst() where !line.isEmpty {
            if let colon = line.firstIndex(of: ":") {
                let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                headers[key] = value
            }
        }

        let contentLength: Int
        if let contentLengthRaw = headers["content-length"] {
            guard let parsed = Int(contentLengthRaw), parsed >= 0 else {
                return nil
            }
            contentLength = parsed
        } else {
            contentLength = 0
        }

        let connectionTokens = (headers["connection"] ?? "")
            .lowercased()
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
        let keepAlive: Bool
        if version == "HTTP/1.0" {
            keepAlive = connectionTokens.contains("keep-alive") && !connectionTokens.contains("close")
        } else {
            keepAlive = !connectionTokens.contains("close")
        }

        return ParsedHTTPHead(
            method: method,
            path: path,
            query: query,
            headers: headers,
            contentLength: contentLength,
            bodyStartOffset: bodyStartOffset,
            keepAlive: keepAlive
        )
    }

    static func parseHTTPRequest(_ raw: Data) -> LocalControlHTTPRequest? {
        guard let sepOffset = HTTPConnectionBuffer.findHeaderTerminator(in: raw, startingAt: 0) else {
            return nil
        }
        let headEnd = raw.index(raw.startIndex, offsetBy: sepOffset)
        guard let head = parseHTTPHead(raw[..<headEnd], bodyStartOffset: sepOffset + 4) else {
            return nil
        }
        let bodyStart = raw.index(raw.startIndex, offsetBy: head.bodyStartOffset)
        var trimmedBody = Data(raw[bodyStart...])
        if head.headers["content-length"] != nil, trimmedBody.count > head.contentLength {
            trimmedBody = trimmedBody.prefix(head.contentLength)
        }
        return LocalControlHTTPRequest(
            method: head.method,
            path: head.path,
            query: head.query,
            lowercasedHeaders: head.headers,
            body: trimmedBody
        )
    }

    static func resolveLocalLANHost() -> String? {
        var ifaddrPointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPointer) == 0, let first = ifaddrPointer else {
            return ProcessInfo.processInfo.hostName
        }
        defer { freeifaddrs(ifaddrPointer) }

        var preferred: [(priority: Int, ip: String)] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let iface = cursor?.pointee {
            defer { cursor = iface.ifa_next }
            let flags = Int32(iface.ifa_flags)
            guard (flags & IFF_UP) != 0,
                  (flags & IFF_RUNNING) != 0,
                  (flags & IFF_LOOPBACK) == 0,
                  let addr = iface.ifa_addr,
                  addr.pointee.sa_family == UInt8(AF_INET)
            else { continue }

            var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let result = getnameinfo(
                addr,
                socklen_t(addr.pointee.sa_len),
                &hostBuffer,
                socklen_t(hostBuffer.count),
                nil,
                0,
                NI_NUMERICHOST
            )
            guard result == 0 else { continue }
            let ip = String(cString: hostBuffer)
            // 排除回环、链路本地及 Surge/Clash 增强模式 Fake-IP 虚拟段 (198.18.0.0/15)。
            if ip.hasPrefix("169.254.") || ip.hasPrefix("127.") || ip.hasPrefix("198.18.") || ip.hasPrefix("198.19.") {
                continue
            }
            let name = String(cString: iface.ifa_name)
            // 排除仅本机虚拟网桥与点对点接口，避免向局域网广播不可路由 IP。
            if name.hasPrefix("bridge")
                || name.hasPrefix("vmenet")
                || name.hasPrefix("anpi")
                || name.hasPrefix("awdl")
                || name.hasPrefix("llw")
                || name.hasPrefix("ap")
            {
                continue
            }
            let priority: Int
            if name == "en0" { priority = 0 }
            else if name == "en1" { priority = 1 }
            else if name.hasPrefix("en") { priority = 2 }
            else if name.hasPrefix("utun") { priority = 3 }
            else { priority = 4 }
            preferred.append((priority, ip))
        }
        return preferred.sorted { $0.priority < $1.priority }.first?.ip ?? ProcessInfo.processInfo.hostName
    }
}
