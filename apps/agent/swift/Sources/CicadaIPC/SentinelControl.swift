import Darwin
import Foundation
import CicadaCore

public enum SentinelControlAction: String, Codable, CaseIterable {
    case start = "sentry_start"
    case stop = "sentry_stop"
    case status = "sentry_status"
    case unlock = "sentry_unlock"
    case privacyShieldEnable = "privacy_shield_enable"
    case privacyShieldDisable = "privacy_shield_disable"
    case systemLockConfirmed = "system_lock_confirmed"
}

public struct SentinelControlRequest: Codable, Equatable {
    public let action: SentinelControlAction
    public let theme: String?

    public init(action: SentinelControlAction, theme: String? = nil) {
        self.action = action
        self.theme = theme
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

public struct SentinelStatusSnapshot: Codable, Equatable {
    public let state: String
    public let activityHint: String
    public let recordingEnabled: Bool
    public let sleepHoldActive: Bool
    public let sleepHoldSessionId: String
    public let privacyShieldActive: Bool?
    public let privacyShieldTheme: String?

    public init(
        state: String,
        activityHint: String,
        recordingEnabled: Bool,
        sleepHoldActive: Bool,
        sleepHoldSessionId: String,
        privacyShieldActive: Bool? = nil,
        privacyShieldTheme: String? = nil
    ) {
        self.state = state
        self.activityHint = activityHint
        self.recordingEnabled = recordingEnabled
        self.sleepHoldActive = sleepHoldActive
        self.sleepHoldSessionId = sleepHoldSessionId
        self.privacyShieldActive = privacyShieldActive
        self.privacyShieldTheme = privacyShieldTheme
    }
}

public struct SentinelControlResponse: Codable, Equatable {
    public let ok: Bool
    public let code: String?
    public let message: String
    public let status: SentinelStatusSnapshot?

    public init(
        ok: Bool,
        code: String? = nil,
        message: String,
        status: SentinelStatusSnapshot? = nil
    ) {
        self.ok = ok
        self.code = code
        self.message = message
        self.status = status
    }
}

public protocol SentinelControlClienting {
    func request(_ request: SentinelControlRequest) throws -> SentinelControlResponse
}

/// 共享的 AF_UNIX 单行 JSON 帧收发工具：
/// - `sendAll` 处理 `EINTR` 与部分写，避免大载荷截断；
/// - `readLine` 使用临时栈缓冲 + `memchr` 仅扫描新收到分片，支持 >8KB 与分片回包，
///   直接返回换行前字节切片，消除 `String` 中转三连拷贝。
internal enum UdsLineFraming {
    enum ReadError: Error {
        case timeout
        case eofOrIO
        case payloadTooLarge
    }

    static let defaultMaxResponseBytes = 4 * 1024 * 1024
    private static let readChunkBytes = 8192

    static func makeTimeout(_ timeoutMs: Int) -> timeval {
        let clamped = max(timeoutMs, 1)
        return timeval(tv_sec: Int(clamped / 1000), tv_usec: Int32((clamped % 1000) * 1000))
    }

    static func applySocketTimeouts(fd: Int32, timeoutMs: Int) {
        var timeout = makeTimeout(timeoutMs)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    }

    static func sendAll(fd: Int32, data: Data) -> (ok: Bool, timedOut: Bool) {
        data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return (false, false) }
            var totalSent = 0
            while totalSent < data.count {
                let written = Darwin.send(fd, base.advanced(by: totalSent), data.count - totalSent, 0)
                if written > 0 {
                    totalSent += written
                } else if written < 0 && errno == EINTR {
                    continue
                } else {
                    let err = errno
                    let timedOut = (err == EAGAIN || err == EWOULDBLOCK || err == ETIMEDOUT)
                    return (false, timedOut)
                }
            }
            return (true, false)
        }
    }

    static func readLine(
        fd: Int32,
        timeoutMs: Int,
        maxBytes: Int = defaultMaxResponseBytes
    ) throws -> Data {
        try withUnsafeTemporaryAllocation(of: UInt8.self, capacity: readChunkBytes) { chunk in
            guard let baseAddr = chunk.baseAddress else {
                throw ReadError.eofOrIO
            }
            let deadlineNanos = DispatchTime.now().uptimeNanoseconds &+ UInt64(max(timeoutMs, 1)) * 1_000_000
            var received = Data()
            var hasAccumulated = false
            var isFirstRead = true

            while true {
                if !isFirstRead {
                    let nowNanos = DispatchTime.now().uptimeNanoseconds
                    if nowNanos >= deadlineNanos {
                        throw ReadError.timeout
                    }
                    let remainingMs = Int(max(1, (deadlineNanos - nowNanos + 999_999) / 1_000_000))
                    var tv = makeTimeout(remainingMs)
                    _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
                }
                isFirstRead = false

                let readSize = Darwin.recv(fd, baseAddr, readChunkBytes, 0)
                if readSize < 0 {
                    let err = errno
                    if err == EINTR {
                        continue
                    }
                    if err == EAGAIN || err == EWOULDBLOCK || err == ETIMEDOUT {
                        throw ReadError.timeout
                    }
                    throw ReadError.eofOrIO
                }
                if readSize == 0 {
                    if hasAccumulated, !received.isEmpty {
                        return received
                    }
                    throw ReadError.eofOrIO
                }

                let count = Int(readSize)
                var startOffset = 0
                if !hasAccumulated {
                    while startOffset < count, baseAddr[startOffset] == 0x0A {
                        startOffset += 1
                    }
                    if startOffset == count {
                        continue
                    }
                }

                let sliceBase = baseAddr.advanced(by: startOffset)
                let sliceCount = count - startOffset
                let newlineOffset: Int?
                if let found = memchr(sliceBase, Int32(0x0A), sliceCount) {
                    newlineOffset = found.assumingMemoryBound(to: UInt8.self) - sliceBase
                } else {
                    newlineOffset = nil
                }

                if !hasAccumulated {
                    if let nl = newlineOffset {
                        if nl > maxBytes {
                            throw ReadError.payloadTooLarge
                        }
                        return Data(bytes: sliceBase, count: nl)
                    }
                    if sliceCount > maxBytes {
                        throw ReadError.payloadTooLarge
                    }
                    received.reserveCapacity(max(sliceCount * 2, 16_384))
                    received.append(sliceBase, count: sliceCount)
                    hasAccumulated = true
                } else {
                    let bytesToAppend = newlineOffset ?? sliceCount
                    if received.count + bytesToAppend > maxBytes {
                        throw ReadError.payloadTooLarge
                    }
                    if bytesToAppend > 0 {
                        received.append(sliceBase, count: bytesToAppend)
                    }
                    if newlineOffset != nil {
                        return received
                    }
                }
            }
        }
    }
}

/// `@unchecked Sendable`：实例字段 `socketPath`/`timeoutMs` 均为 `let` 不可变；
/// `request(_:)` 每次调用新建独立 fd，静态编解码器仅使用不可变默认配置，POSIX socket 调用本身线程安全，
/// 无实例可变状态，故可安全跨 `Task.detached` 逃逸。
public final class UdsSentinelControlClient: SentinelControlClienting, @unchecked Sendable {
    private static let sharedEncoder = JSONEncoder()
    private static let sharedDecoder = JSONDecoder()

    private let socketPath: String
    private let timeoutMs: Int
    private let autoStart: Bool
    private let manager: SentinelAppManager

    public init(
        socketPath: String = RuntimePaths.sentinelSocketPath,
        timeoutMs: Int = 1000,
        autoStart: Bool = false,
        manager: SentinelAppManager = SentinelAppManager()
    ) {
        self.socketPath = socketPath
        self.timeoutMs = timeoutMs
        self.autoStart = autoStart
        self.manager = manager
    }

    public func start() throws -> SentinelControlResponse {
        try request(SentinelControlRequest(action: .start))
    }

    public func stop() throws -> SentinelControlResponse {
        try request(SentinelControlRequest(action: .stop))
    }

    public func status() throws -> SentinelControlResponse {
        try request(SentinelControlRequest(action: .status))
    }

    public func unlock() throws -> SentinelControlResponse {
        try request(SentinelControlRequest(action: .unlock))
    }

    public func enablePrivacyShield(theme: String? = nil) throws -> SentinelControlResponse {
        try request(SentinelControlRequest(action: .privacyShieldEnable, theme: theme))
    }

    public func disablePrivacyShield() throws -> SentinelControlResponse {
        try request(SentinelControlRequest(action: .privacyShieldDisable))
    }

    public func request(_ request: SentinelControlRequest) throws -> SentinelControlResponse {
        do {
            return try performRequest(request)
        } catch let error as DaemonControlError {
            if autoStart,
               socketPath == RuntimePaths.sentinelSocketPath,
               case .unavailable = error,
               manager.ensureControlSocketReady()
            {
                return try performRequest(request)
            }
            throw error
        }
    }

    private func performRequest(_ request: SentinelControlRequest) throws -> SentinelControlResponse {
        var payload = try Self.sharedEncoder.encode(request)
        payload.append(0x0A)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        if fd < 0 {
            throw DaemonControlError.unavailable("sentinel control socket create failed")
        }
        defer { close(fd) }

        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        let effectiveTimeoutMs = max(timeoutMs, 1)
        UdsLineFraming.applySocketTimeouts(fd: fd, timeoutMs: effectiveTimeoutMs)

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

        let sendOutcome = UdsLineFraming.sendAll(fd: fd, data: payload)
        guard sendOutcome.ok else {
            throw DaemonControlError.unavailable(
                sendOutcome.timedOut ? "sentinel control timeout" : "sentinel control send failed"
            )
        }

        let responseData: Data
        do {
            responseData = try UdsLineFraming.readLine(fd: fd, timeoutMs: effectiveTimeoutMs)
        } catch UdsLineFraming.ReadError.payloadTooLarge {
            throw DaemonControlError.invalidPayload
        } catch UdsLineFraming.ReadError.timeout {
            throw DaemonControlError.unavailable("sentinel control timeout")
        } catch {
            throw DaemonControlError.unavailable("sentinel control closed")
        }

        return try Self.sharedDecoder.decode(SentinelControlResponse.self, from: responseData)
    }
}
