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
}

public struct DaemonControlRequest: Codable {
    public let action: DaemonControlAction
    public let name: String?
    public let commands: [String]?
    public let ttlMs: Int64?
    public let grantId: String?
    public let localPolicy: LocalPolicy?
    public let pairingRequestId: String?
    public let pairingScopes: [ControlScope]?
    public let leaseMinutes: Int?
    public let enrollmentCode: String?
    public let existingToken: String?
    public let holder: String?

    public init(
        action: DaemonControlAction,
        name: String? = nil,
        commands: [String]? = nil,
        ttlMs: Int64? = nil,
        grantId: String? = nil,
        localPolicy: LocalPolicy? = nil,
        pairingRequestId: String? = nil,
        pairingScopes: [ControlScope]? = nil,
        leaseMinutes: Int? = nil,
        enrollmentCode: String? = nil,
        existingToken: String? = nil,
        holder: String? = nil
    ) {
        self.action = action
        self.name = name
        self.commands = commands
        self.ttlMs = ttlMs
        self.grantId = grantId
        self.localPolicy = localPolicy
        self.pairingRequestId = pairingRequestId
        self.pairingScopes = pairingScopes
        self.leaseMinutes = leaseMinutes
        self.enrollmentCode = enrollmentCode
        self.existingToken = existingToken
        self.holder = holder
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
        workSessionRemainingSeconds: Int? = nil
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
    }
}

public enum DaemonControlError: Error, CustomStringConvertible {
    case unavailable(String)
    case invalidPayload
    case socketPathTooLong

    public var description: String {
        switch self {
        case let .unavailable(message):
            return message
        case .invalidPayload:
            return "invalid daemon control payload"
        case .socketPathTooLong:
            return "daemon control socket path is too long"
        }
    }
}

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
        try request(DaemonControlRequest(action: .sentryStart))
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

    public func pairingApprove(requestId: String, scopes: [ControlScope]? = nil) throws -> DaemonControlResponse {
        try request(DaemonControlRequest(action: .pairingApprove, pairingRequestId: requestId, pairingScopes: scopes))
    }

    public func pairingReject(requestId: String) throws -> DaemonControlResponse {
        try request(DaemonControlRequest(action: .pairingReject, pairingRequestId: requestId))
    }

    public func workSessionStart(leaseMinutes: Int) throws -> DaemonControlResponse {
        try request(DaemonControlRequest(action: .workSessionStart, leaseMinutes: leaseMinutes))
    }

    public func workSessionStop() throws -> DaemonControlResponse {
        try request(DaemonControlRequest(action: .workSessionStop))
    }

    public func workSessionStatus() throws -> DaemonControlResponse {
        try request(DaemonControlRequest(action: .workSessionStatus))
    }

    public func relayConfigReload(enrollmentCode: String? = nil) throws -> DaemonControlResponse {
        let trimmed = enrollmentCode?.trimmingCharacters(in: .whitespacesAndNewlines)
        let code = (trimmed?.isEmpty == false) ? trimmed : nil
        return try request(DaemonControlRequest(action: .relayConfigReload, enrollmentCode: code))
    }

    public func request(_ request: DaemonControlRequest) throws -> DaemonControlResponse {
        var payload = try JSONEncoder().encode(request)
        payload.append(0x0A)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        if fd < 0 {
            throw DaemonControlError.unavailable("daemon control socket create failed")
        }
        defer { close(fd) }

        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: Int(timeoutMs / 1000), tv_usec: Int32(timeoutMs % 1000 * 1000))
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

        let sent = payload.withUnsafeBytes {
            send(fd, $0.baseAddress, payload.count, 0)
        }
        guard sent > 0 else {
            throw DaemonControlError.unavailable("daemon control send failed")
        }

        // 回包以换行结束，可能超过一次 recv 的大小（授权记录多时），读到换行为止。
        let maxResponseBytes = 4 * 1024 * 1024
        var received = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        while !received.contains(0x0A) {
            let readSize = recv(fd, &buffer, buffer.count, 0)
            guard readSize > 0 else {
                throw DaemonControlError.unavailable("daemon control timeout")
            }
            received.append(contentsOf: buffer.prefix(Int(readSize)))
            if received.count > maxResponseBytes {
                throw DaemonControlError.invalidPayload
            }
        }

        let raw = String(decoding: received, as: UTF8.self)
        let line = raw.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: true).first.map(String.init) ?? ""
        guard let data = line.data(using: .utf8) else {
            throw DaemonControlError.invalidPayload
        }
        return try JSONDecoder().decode(DaemonControlResponse.self, from: data)
    }
}

public final class UdsDaemonControlServer {
    private let socketPath: String
    private let queue = DispatchQueue(label: "com.cicada.agent.daemon-control")
    private let clientQueue = DispatchQueue(label: "com.cicada.agent.daemon-control.client", attributes: .concurrent)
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
        fd = socketFd
        running = true
        queue.async { [weak self] in
            self?.acceptLoop(handler: handler)
        }
    }

    public func stop() {
        running = false
        if fd >= 0 {
            close(fd)
            fd = -1
        }
        _ = unlink(socketPath)
    }

    private func acceptLoop(handler: @escaping (DaemonControlRequest) -> DaemonControlResponse) {
        while running {
            let clientFd = accept(fd, nil, nil)
            if clientFd < 0 {
                continue
            }
            // 客户端可能等不到回包先断开；不设这个选项，回包时的 SIGPIPE 会杀掉整个进程。
            var noSigPipe: Int32 = 1
            _ = setsockopt(clientFd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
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
        var buffer = [UInt8](repeating: 0, count: 8192)
        let readSize = recv(clientFd, &buffer, buffer.count, 0)
        let response: DaemonControlResponse
        if readSize <= 0 {
            response = DaemonControlResponse(ok: false, code: "invalid_request", error: "empty request")
        } else {
            let raw = String(decoding: buffer.prefix(Int(readSize)), as: UTF8.self)
            let line = raw.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: true).first.map(String.init) ?? ""
            if let data = line.data(using: .utf8),
               let request = try? JSONDecoder().decode(DaemonControlRequest.self, from: data) {
                response = handler(request)
            } else {
                response = DaemonControlResponse(ok: false, code: "invalid_request", error: "invalid request")
            }
        }

        guard var data = try? JSONEncoder().encode(response) else {
            return
        }
        data.append(0x0A)
        data.withUnsafeBytes {
            _ = send(clientFd, $0.baseAddress, data.count, 0)
        }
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
