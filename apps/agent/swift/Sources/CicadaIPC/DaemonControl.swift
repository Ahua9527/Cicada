import Darwin
import Foundation
import CicadaCore

public enum DaemonControlAction: String, Codable {
    case grantCreate = "grant_create"
    case grantList = "grant_list"
    case grantRevoke = "grant_revoke"
    case powerAssertionStart = "power_assertion_start"
    case powerAssertionStop = "power_assertion_stop"
    case sentryStart = "sentry_start"
    case sentryStop = "sentry_stop"
    case sentryStatus = "sentry_status"
    case sentryUnlock = "sentry_unlock"
    case localPolicyGet = "local_policy_get"
    case localPolicySet = "local_policy_set"
    case pairingChallengeCreate = "pairing_challenge_create"
    case pairingPendingList = "pairing_pending_list"
    case pairingApprove = "pairing_approve"
    case pairingReject = "pairing_reject"
    case workSessionStart = "work_session_start"
    case workSessionStop = "work_session_stop"
    case workSessionStatus = "work_session_status"
    case relayConfigReload = "relay_config_reload"
    case uiSnapshot = "ui_snapshot"
}

public struct PairingCodeState: Codable, Equatable, Sendable {
    public let code: String
    public let expiresAtMs: Int64?

    public init(code: String, expiresAtMs: Int64? = nil) {
        self.code = code
        self.expiresAtMs = expiresAtMs
    }
}

public struct DaemonWorkSessionSnapshot: Codable, Equatable, Sendable {
    public let remainingSeconds: Int
    public let sessionId: String?
    public let leaseMinutes: Int?
    public let noSleepActive: Bool
    public let sleepHoldActive: Bool
    public let continuous: Bool

    public init(
        remainingSeconds: Int = 0,
        sessionId: String? = nil,
        leaseMinutes: Int? = nil,
        noSleepActive: Bool = false,
        sleepHoldActive: Bool = false,
        continuous: Bool = false
    ) {
        self.remainingSeconds = remainingSeconds
        self.sessionId = sessionId
        self.leaseMinutes = leaseMinutes
        self.noSleepActive = noSleepActive
        self.sleepHoldActive = sleepHoldActive
        self.continuous = continuous
    }
}

public struct DaemonRuntimeSnapshot: Codable, Equatable, Sendable {
    public let mode: String?
    public let connectionState: String
    public let updatedAt: Int64?
    public let lastRttMs: Int?
    public let lastHttpStatus: Int?
    public let lastError: String?
    public let publicKeyFingerprint: String?

    public init(
        mode: String? = nil,
        connectionState: String,
        updatedAt: Int64? = nil,
        lastRttMs: Int? = nil,
        lastHttpStatus: Int? = nil,
        lastError: String? = nil,
        publicKeyFingerprint: String? = nil
    ) {
        self.mode = mode
        self.connectionState = connectionState
        self.updatedAt = updatedAt
        self.lastRttMs = lastRttMs
        self.lastHttpStatus = lastHttpStatus
        self.lastError = lastError
        self.publicKeyFingerprint = publicKeyFingerprint
    }
}

public struct DaemonUISnapshotPayload: Codable, Equatable, Sendable {
    public let localPolicy: LocalPolicy
    public let localControlPort: UInt16?
    public let activeGrants: [ClientGrant]
    public let pendingRequests: [PendingPairingRequest]
    public let pairingCode: PairingCodeState?
    public let workSession: DaemonWorkSessionSnapshot
    public let runtimeState: DaemonRuntimeSnapshot?

    public init(
        localPolicy: LocalPolicy,
        localControlPort: UInt16? = nil,
        activeGrants: [ClientGrant],
        pendingRequests: [PendingPairingRequest],
        pairingCode: PairingCodeState? = nil,
        workSession: DaemonWorkSessionSnapshot,
        runtimeState: DaemonRuntimeSnapshot? = nil
    ) {
        self.localPolicy = localPolicy
        self.localControlPort = localControlPort
        self.activeGrants = activeGrants
        self.pendingRequests = pendingRequests
        self.pairingCode = pairingCode
        self.workSession = workSession
        self.runtimeState = runtimeState
    }
}

public struct DaemonControlRequest: Codable {
    public let action: DaemonControlAction
    public let name: String?
    public let commands: [String]?
    public let ttlMs: Int64?
    public let grantId: String?
    public let localPolicy: LocalPolicy?
    public let pairingRequestId: String?
    // 旧版 Mac 界面可能显式限制本次批准的范围。新版只发送配对请求 ID。
    private let pairingScopes: [ControlScope]?
    public var approvedPairingCommands: [String] {
        let scopes = pairingScopes ?? ControlScope.iosDefaultScopes
        return scopes.isEmpty ? [] : ControlScope.commands(for: scopes)
    }
    public let leaseMinutes: Int?
    public let enrollmentCode: String?
    public let existingToken: String?
    public let holder: String?
    public let params: [String: String]?

    public init(
        action: DaemonControlAction,
        name: String? = nil,
        commands: [String]? = nil,
        ttlMs: Int64? = nil,
        grantId: String? = nil,
        localPolicy: LocalPolicy? = nil,
        pairingRequestId: String? = nil,
        leaseMinutes: Int? = nil,
        enrollmentCode: String? = nil,
        existingToken: String? = nil,
        holder: String? = nil,
        params: [String: String]? = nil
    ) {
        self.action = action
        self.name = name
        self.commands = commands
        self.ttlMs = ttlMs
        self.grantId = grantId
        self.localPolicy = localPolicy
        self.pairingRequestId = pairingRequestId
        self.pairingScopes = nil
        self.leaseMinutes = leaseMinutes
        self.enrollmentCode = enrollmentCode
        self.existingToken = existingToken
        self.holder = holder
        self.params = params
    }
}

public struct DaemonControlResponse: Codable {
    public let ok: Bool
    public let code: String?
    public let error: String?
    public let clientToken: String?
    public let clientGrant: ClientGrant?
    public let clientGrants: [ClientGrant]?
    public let commandResult: CommandExecutionResult?
    public let localPolicy: LocalPolicy?
    public let pairingCode: String?
    public let pairingExpiresAtMs: Int64?
    public let pendingPairingRequests: [PendingPairingRequest]?
    public let localControlPort: UInt16?
    public let workSessionRemainingSeconds: Int?
    public let uiSnapshot: DaemonUISnapshotPayload?

    public init(
        ok: Bool,
        code: String? = nil,
        error: String? = nil,
        clientToken: String? = nil,
        clientGrant: ClientGrant? = nil,
        clientGrants: [ClientGrant]? = nil,
        commandResult: CommandExecutionResult? = nil,
        localPolicy: LocalPolicy? = nil,
        pairingCode: String? = nil,
        pairingExpiresAtMs: Int64? = nil,
        pendingPairingRequests: [PendingPairingRequest]? = nil,
        localControlPort: UInt16? = nil,
        workSessionRemainingSeconds: Int? = nil,
        uiSnapshot: DaemonUISnapshotPayload? = nil
    ) {
        self.ok = ok
        self.code = code
        self.error = error
        self.clientToken = clientToken
        self.clientGrant = clientGrant
        self.clientGrants = clientGrants
        self.commandResult = commandResult
        self.localPolicy = localPolicy
        self.pairingCode = pairingCode
        self.pairingExpiresAtMs = pairingExpiresAtMs
        self.pendingPairingRequests = pendingPairingRequests
        self.localControlPort = localControlPort
        self.workSessionRemainingSeconds = workSessionRemainingSeconds
        self.uiSnapshot = uiSnapshot
    }
}

public enum DaemonControlError: Error, CustomStringConvertible, Equatable {
    case unavailable(String)
    case invalidPayload
    case socketPathTooLong
    case unsupportedAction(String)
    case rejected(code: String?, message: String)

    public var description: String {
        switch self {
        case let .unavailable(message):
            return message
        case .invalidPayload:
            return "invalid daemon control payload"
        case .socketPathTooLong:
            return "daemon control socket path is too long"
        case let .unsupportedAction(code):
            return "daemon control action unsupported (\(code))"
        case let .rejected(code, message):
            if let code, !code.isEmpty {
                return "\(code): \(message)"
            }
            return message
        }
    }
}

private final class JSONCodecPool: @unchecked Sendable {
    private let lock = NSLock()
    private var encoders: [JSONEncoder] = []
    private var decoders: [JSONDecoder] = []
    private let maxIdle = 8

    func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder: JSONEncoder = lock.withLock {
            encoders.popLast() ?? JSONEncoder()
        }
        defer {
            lock.withLock {
                if encoders.count < maxIdle {
                    encoders.append(encoder)
                }
            }
        }
        return try encoder.encode(value)
    }

    func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let decoder: JSONDecoder = lock.withLock {
            decoders.popLast() ?? JSONDecoder()
        }
        defer {
            lock.withLock {
                if decoders.count < maxIdle {
                    decoders.append(decoder)
                }
            }
        }
        return try decoder.decode(type, from: data)
    }
}

private let daemonControlCodecPool = JSONCodecPool()

/// `@unchecked Sendable`：实例字段 `socketPath`/`timeoutMs` 均为 `let` 不可变；
/// `request(_:)` 每次调用新建独立 fd，POSIX socket 调用本身线程安全，
/// 无实例可变状态，故可安全跨 `Task.detached` 逃逸。
public final class UdsDaemonControlClient: @unchecked Sendable {
    private let socketPath: String
    private let timeoutMs: Int

    public init(socketPath: String = RuntimePaths.daemonSocketPath, timeoutMs: Int = 3000) {
        self.socketPath = socketPath
        self.timeoutMs = timeoutMs
    }

    public func grantCreate(
        name: String,
        commands: [String],
        ttlMs: Int64,
        existingToken: String? = nil
    ) throws -> DaemonControlResponse {
        try request(
            DaemonControlRequest(
                action: .grantCreate,
                name: name,
                commands: commands,
                ttlMs: ttlMs,
                existingToken: existingToken
            )
        )
    }

    public func grantList() throws -> DaemonControlResponse {
        try request(DaemonControlRequest(action: .grantList))
    }

    public func grantRevoke(grantId: String) throws -> DaemonControlResponse {
        try request(DaemonControlRequest(action: .grantRevoke, grantId: grantId))
    }

    public func powerAssertionStart() throws -> DaemonControlResponse {
        try powerAssertionStart(holder: nil)
    }

    public func powerAssertionStart(holder: String?) throws -> DaemonControlResponse {
        try request(DaemonControlRequest(action: .powerAssertionStart, holder: holder))
    }

    public func powerAssertionStop() throws -> DaemonControlResponse {
        try powerAssertionStop(holder: nil)
    }

    public func powerAssertionStop(holder: String?) throws -> DaemonControlResponse {
        try request(DaemonControlRequest(action: .powerAssertionStop, holder: holder))
    }

    public func sentryStart() throws -> DaemonControlResponse {
        try request(DaemonControlRequest(action: .sentryStart), timeoutOverrideMs: max(timeoutMs, 10_000))
    }

    public func sentryStop() throws -> DaemonControlResponse {
        try request(DaemonControlRequest(action: .sentryStop))
    }

    public func sentryStatus() throws -> DaemonControlResponse {
        try request(DaemonControlRequest(action: .sentryStatus))
    }

    public func sentryUnlock() throws -> DaemonControlResponse {
        try request(DaemonControlRequest(action: .sentryUnlock))
    }

    public func localPolicyGet() throws -> DaemonControlResponse {
        try request(DaemonControlRequest(action: .localPolicyGet))
    }

    public func localPolicySet(_ policy: LocalPolicy) throws -> DaemonControlResponse {
        try request(DaemonControlRequest(action: .localPolicySet, localPolicy: policy))
    }

    public func pairingChallengeCreate() throws -> DaemonControlResponse {
        try request(DaemonControlRequest(action: .pairingChallengeCreate))
    }

    public func pairingPendingList() throws -> DaemonControlResponse {
        try request(DaemonControlRequest(action: .pairingPendingList))
    }

    public func pairingApprove(requestId: String) throws -> DaemonControlResponse {
        try request(DaemonControlRequest(action: .pairingApprove, pairingRequestId: requestId))
    }

    public func pairingReject(requestId: String) throws -> DaemonControlResponse {
        try request(DaemonControlRequest(action: .pairingReject, pairingRequestId: requestId))
    }

    public func workSessionStart(leaseMinutes: Int) throws -> DaemonControlResponse {
        try workSessionStart(leaseMinutes: leaseMinutes, params: nil)
    }

    public func workSessionStart(leaseMinutes: Int, params: [String: String]?) throws -> DaemonControlResponse {
        try request(DaemonControlRequest(action: .workSessionStart, leaseMinutes: leaseMinutes, params: params))
    }

    public func workSessionStop() throws -> DaemonControlResponse {
        try workSessionStop(params: nil)
    }

    public func workSessionStop(params: [String: String]?) throws -> DaemonControlResponse {
        try request(DaemonControlRequest(action: .workSessionStop, params: params))
    }

    public func workSessionStatus() throws -> DaemonControlResponse {
        try request(DaemonControlRequest(action: .workSessionStatus))
    }

    public func relayConfigReload(enrollmentCode: String? = nil) throws -> DaemonControlResponse {
        let trimmed = enrollmentCode?.trimmingCharacters(in: .whitespacesAndNewlines)
        let code = (trimmed?.isEmpty == false) ? trimmed : nil
        return try request(DaemonControlRequest(action: .relayConfigReload, enrollmentCode: code))
    }

    /// 单次聚合快照 RPC（仅返回活跃授权），用于外部 daemon 场景替代 4 次顺序 UDS 查询。
    public func uiSnapshot(timeoutMs: Int? = nil) throws -> DaemonUISnapshotPayload {
        let response = try request(DaemonControlRequest(action: .uiSnapshot), timeoutOverrideMs: timeoutMs)
        if !response.ok {
            let code = response.code ?? ""
            if code == "unknown_action" || code == "invalid_request" || code == "unsupported_action" {
                throw DaemonControlError.unsupportedAction(code)
            }
            throw DaemonControlError.rejected(
                code: response.code,
                message: response.error ?? "daemon ui_snapshot failed"
            )
        }
        guard let snapshot = response.uiSnapshot else {
            throw DaemonControlError.unsupportedAction("missing_ui_snapshot")
        }
        return snapshot
    }

    public func request(_ request: DaemonControlRequest, timeoutOverrideMs: Int? = nil) throws -> DaemonControlResponse {
        var payload = try daemonControlCodecPool.encode(request)
        payload.append(0x0A)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        if fd < 0 {
            throw DaemonControlError.unavailable("daemon control socket create failed")
        }
        defer { close(fd) }

        let effectiveTimeoutMs = timeoutOverrideMs ?? timeoutMs
        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var sockBufSize: Int32 = 256 * 1024
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &sockBufSize, socklen_t(MemoryLayout<Int32>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &sockBufSize, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: Int(effectiveTimeoutMs / 1000), tv_usec: Int32(effectiveTimeoutMs % 1000 * 1000))
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        try copySocketPath(socketPath, into: &addr)

        let connected = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else {
            throw DaemonControlError.unavailable(String(cString: strerror(errno)))
        }

        let sentAll = sendAll(fd: fd, data: payload)
        guard sentAll else {
            throw DaemonControlError.unavailable("daemon control send failed")
        }

        // 回包以换行结束，可能超过一次 recv 的大小（授权记录多时），仅扫描新收到的分块避免 O(N^2) 重扫。
        let maxResponseBytes = 4 * 1024 * 1024
        var received = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        var newlineOffset: Int?
        while newlineOffset == nil {
            let readSize = recv(fd, &buffer, buffer.count, 0)
            if readSize < 0 && errno == EINTR {
                continue
            }
            guard readSize > 0 else {
                throw DaemonControlError.unavailable("daemon control timeout")
            }
            let count = Int(readSize)
            if received.count + count > maxResponseBytes {
                throw DaemonControlError.invalidPayload
            }
            let baseOffset = received.count
            buffer.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                if let found = memchr(base, 0x0A, count) {
                    newlineOffset = baseOffset + (Int(bitPattern: found) - Int(bitPattern: base))
                }
                received.append(base.assumingMemoryBound(to: UInt8.self), count: count)
            }
        }

        let frameEnd = newlineOffset ?? received.count
        return try daemonControlCodecPool.decode(DaemonControlResponse.self, from: received[..<frameEnd])
    }
}

public final class UdsDaemonControlServer {
    private let socketPath: String
    private let queue = DispatchQueue(label: "com.cicada.agent.daemon-control")
    private let clientQueue = DispatchQueue(label: "com.cicada.agent.daemon-control.client", attributes: .concurrent)
    private let stateLock = NSLock()
    private var fd: Int32 = -1
    private var running = false

    public init(socketPath: String = RuntimePaths.daemonSocketPath) {
        self.socketPath = socketPath
    }

    public func start(handler: @escaping (DaemonControlRequest) -> DaemonControlResponse) throws {
        try FileManager.default.createDirectory(atPath: RuntimePaths.runDir, withIntermediateDirectories: true)
        _ = unlink(socketPath)

        let socketFd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard socketFd >= 0 else {
            throw DaemonControlError.unavailable("daemon control socket create failed")
        }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        try copySocketPath(socketPath, into: &addr)

        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(socketFd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0 else {
            close(socketFd)
            throw DaemonControlError.unavailable(String(cString: strerror(errno)))
        }
        guard listen(socketFd, 8) == 0 else {
            close(socketFd)
            throw DaemonControlError.unavailable(String(cString: strerror(errno)))
        }

        _ = chmod(socketPath, 0o600)
        stateLock.withLock {
            fd = socketFd
            running = true
        }
        queue.async { [weak self] in
            self?.acceptLoop(handler: handler)
        }
    }

    public func stop() {
        let activeFd: Int32 = stateLock.withLock {
            running = false
            let current = fd
            fd = -1
            return current
        }
        if activeFd >= 0 {
            _ = shutdown(activeFd, SHUT_RDWR)
            close(activeFd)
        }
        _ = unlink(socketPath)
    }

    private func acceptLoop(handler: @escaping (DaemonControlRequest) -> DaemonControlResponse) {
        while true {
            let (isRunning, listenFd) = stateLock.withLock { (running, fd) }
            guard isRunning, listenFd >= 0 else { break }
            let clientFd = accept(listenFd, nil, nil)
            if clientFd < 0 {
                continue
            }
            // 客户端可能等不到回包先断开；不设这个选项，回包时的 SIGPIPE 会杀掉整个进程。
            var noSigPipe: Int32 = 1
            _ = setsockopt(clientFd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
            var sendBufSize: Int32 = 256 * 1024
            _ = setsockopt(clientFd, SOL_SOCKET, SO_SNDBUF, &sendBufSize, socklen_t(MemoryLayout<Int32>.size))
            var recvBufSize: Int32 = 65_536
            _ = setsockopt(clientFd, SOL_SOCKET, SO_RCVBUF, &recvBufSize, socklen_t(MemoryLayout<Int32>.size))
            var timeout = timeval(tv_sec: 2, tv_usec: 0)
            _ = setsockopt(clientFd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            _ = setsockopt(clientFd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            clientQueue.async { [weak self] in
                defer { close(clientFd) }
                self?.handleClient(clientFd, handler: handler)
            }
        }
    }

    private func handleClient(
        _ clientFd: Int32,
        handler: @escaping (DaemonControlRequest) -> DaemonControlResponse
    ) {
        let maxRequestBytes = 1024 * 1024
        var received = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        var newlineOffset: Int?
        var exceededLimit = false

        while newlineOffset == nil {
            let readSize = recv(clientFd, &buffer, buffer.count, 0)
            if readSize < 0 && errno == EINTR {
                continue
            }
            if readSize <= 0 {
                break
            }
            let count = Int(readSize)
            if received.count + count > maxRequestBytes {
                exceededLimit = true
                break
            }
            let baseOffset = received.count
            buffer.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                if let found = memchr(base, 0x0A, count) {
                    newlineOffset = baseOffset + (Int(bitPattern: found) - Int(bitPattern: base))
                }
                received.append(base.assumingMemoryBound(to: UInt8.self), count: count)
            }
        }

        let response: DaemonControlResponse
        if exceededLimit {
            response = DaemonControlResponse(ok: false, code: "invalid_request", error: "request too large")
        } else if received.isEmpty {
            response = DaemonControlResponse(ok: false, code: "invalid_request", error: "empty request")
        } else {
            let frameEnd = newlineOffset ?? received.count
            if frameEnd > 0,
               let request = try? daemonControlCodecPool.decode(DaemonControlRequest.self, from: received[..<frameEnd]) {
                response = handler(request)
            } else {
                response = DaemonControlResponse(ok: false, code: "invalid_request", error: "invalid request")
            }
        }

        guard var data = try? daemonControlCodecPool.encode(response) else {
            return
        }
        data.append(0x0A)
        // 循环 send 写完整个响应，防止 grant_list 超过 AF_UNIX 写缓冲时被截断。
        _ = sendAll(fd: clientFd, data: data)
    }
}

private func sendAll(fd: Int32, data: Data) -> Bool {
    data.withUnsafeBytes { rawBuffer in
        guard let base = rawBuffer.baseAddress else { return data.isEmpty }
        var totalSent = 0
        while totalSent < data.count {
            let written = send(fd, base.advanced(by: totalSent), data.count - totalSent, 0)
            if written > 0 {
                totalSent += written
            } else if written < 0 && errno == EINTR {
                continue
            } else {
                return false
            }
        }
        return true
    }
}

private func copySocketPath(_ path: String, into addr: inout sockaddr_un) throws {
    let maxPathLength = MemoryLayout.size(ofValue: addr.sun_path)
    if path.utf8.count >= maxPathLength {
        throw DaemonControlError.socketPathTooLong
    }

    withUnsafeMutableBytes(of: &addr.sun_path) { buffer in
        buffer.initializeMemory(as: CChar.self, repeating: 0)
        _ = path.withCString { src in
            strncpy(buffer.baseAddress?.assumingMemoryBound(to: CChar.self), src, maxPathLength - 1)
        }
    }
}
