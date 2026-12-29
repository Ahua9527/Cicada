import Darwin
import Foundation
import CicadaCore

public final class UdsNotifier {
    public static let defaultTimeoutMs = 250
    public static let defaultAsyncTimeoutMs = 250
    public static let defaultCircuitBreakerCooldown: TimeInterval = 5.0
    public static let defaultMaxPendingAsync = 8

    private static let sharedEncoder = JSONEncoder()
    private static let sharedDecoder = JSONDecoder()

    private let socketPath: String
    private let timeoutMs: Int
    private let autoStart: Bool
    private let manager: SentinelAppManager
    private let circuitBreakerCooldown: TimeInterval
    private let maxPendingAsync: Int
    private let monotonicClock: () -> TimeInterval
    private let asyncQueue = DispatchQueue(
        label: "com.cicada.ipc.uds-notifier.async",
        qos: .utility
    )
    private let stateLock = NSLock()
    private var circuitOpenUntil: TimeInterval?
    private var pendingAsyncCount = 0

    public convenience init(
        socketPath: String = RuntimePaths.notifierSocketPath,
        timeoutMs: Int = UdsNotifier.defaultTimeoutMs,
        autoStart: Bool = true,
        manager: SentinelAppManager = SentinelAppManager()
    ) {
        self.init(
            socketPath: socketPath,
            timeoutMs: timeoutMs,
            autoStart: autoStart,
            manager: manager,
            circuitBreakerCooldown: Self.defaultCircuitBreakerCooldown,
            maxPendingAsync: Self.defaultMaxPendingAsync,
            monotonicClock: { ProcessInfo.processInfo.systemUptime }
        )
    }

    init(
        socketPath: String = RuntimePaths.notifierSocketPath,
        timeoutMs: Int = UdsNotifier.defaultTimeoutMs,
        autoStart: Bool = true,
        manager: SentinelAppManager = SentinelAppManager(),
        circuitBreakerCooldown: TimeInterval = UdsNotifier.defaultCircuitBreakerCooldown,
        maxPendingAsync: Int = UdsNotifier.defaultMaxPendingAsync,
        monotonicClock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.socketPath = socketPath
        self.timeoutMs = timeoutMs
        self.autoStart = autoStart
        self.manager = manager
        self.circuitBreakerCooldown = circuitBreakerCooldown
        self.maxPendingAsync = max(1, maxPendingAsync)
        self.monotonicClock = monotonicClock
    }

    public func notify(_ request: NotifyRequest) -> NotifyResponse {
        if request.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return NotifyResponse(ok: false, code: "INVALID_PAYLOAD", error: "title is required")
        }

        if isCircuitOpen() {
            return NotifyResponse(ok: false, code: "AGENT_UNAVAILABLE", error: "notifier circuit open")
        }

        let firstAttempt = sendRequest(request, timeoutMs: timeoutMs)
        if firstAttempt.timedOut {
            recordTimeout()
            return firstAttempt.response
        }
        if firstAttempt.response.ok {
            resetCircuitBreaker()
            return firstAttempt.response
        }
        if !autoStart || firstAttempt.response.code != "AGENT_UNAVAILABLE" {
            return firstAttempt.response
        }

        Logger.warn("UdsNotifier", "Sentinel notifier socket unavailable, attempting auto-start")
        if manager.ensureStarted() {
            let retryAttempt = sendRequest(request, timeoutMs: timeoutMs)
            if retryAttempt.timedOut {
                recordTimeout()
            } else if retryAttempt.response.ok {
                resetCircuitBreaker()
            }
            return retryAttempt.response
        }

        return firstAttempt.response
    }

    public func notifyQuick(
        source: String,
        level: NotificationLevel,
        title: String,
        message: String? = nil,
        durationMs: Int? = 2500
    ) -> NotifyResponse {
        let request = NotifyRequest.quick(
            source: source,
            level: level,
            title: title,
            message: message,
            durationMs: durationMs
        )
        return notify(request)
    }

    /// 异步非阻塞通知：在有界串行后台队列上以 ≤250ms 超时投递，
    /// 遇 Toast UI 卡死自动触发 5s 熔断，避免阻塞命令主链路或堆积待发队列。
    public func notifyQuickAsync(
        source: String,
        level: NotificationLevel,
        title: String,
        message: String? = nil,
        durationMs: Int? = 2500,
        completion: ((NotifyResponse) -> Void)? = nil
    ) {
        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            completion?(NotifyResponse(ok: false, code: "INVALID_PAYLOAD", error: "title is required"))
            return
        }

        enum EnqueueDecision {
            case proceed
            case circuitOpen
            case queueFull
        }

        let decision: EnqueueDecision = stateLock.withLock {
            if let openUntil = circuitOpenUntil {
                if monotonicClock() < openUntil {
                    return .circuitOpen
                }
                circuitOpenUntil = nil
            }
            if pendingAsyncCount >= maxPendingAsync {
                return .queueFull
            }
            pendingAsyncCount += 1
            return .proceed
        }

        switch decision {
        case .circuitOpen:
            completion?(NotifyResponse(ok: false, code: "AGENT_UNAVAILABLE", error: "notifier circuit open"))
            return
        case .queueFull:
            completion?(NotifyResponse(ok: false, code: "QUEUE_FULL", error: "notifier async queue full"))
            return
        case .proceed:
            break
        }

        let request = NotifyRequest.quick(
            source: source,
            level: level,
            title: title,
            message: message,
            durationMs: durationMs
        )
        let effectiveTimeoutMs = min(max(timeoutMs, 1), Self.defaultAsyncTimeoutMs)

        asyncQueue.async {
            defer {
                self.stateLock.withLock {
                    self.pendingAsyncCount = max(0, self.pendingAsyncCount - 1)
                }
            }

            if self.isCircuitOpen() {
                completion?(NotifyResponse(ok: false, code: "AGENT_UNAVAILABLE", error: "notifier circuit open"))
                return
            }

            let outcome = self.sendRequest(request, timeoutMs: effectiveTimeoutMs)
            if outcome.timedOut {
                self.recordTimeout()
            } else if outcome.response.ok {
                self.resetCircuitBreaker()
            }
            completion?(outcome.response)
        }
    }

    func flushAsyncQueueForTesting() {
        asyncQueue.sync {}
    }

    private func isCircuitOpen() -> Bool {
        stateLock.withLock {
            guard let openUntil = circuitOpenUntil else { return false }
            if monotonicClock() < openUntil {
                return true
            }
            circuitOpenUntil = nil
            return false
        }
    }

    private func recordTimeout() {
        let cooldown = circuitBreakerCooldown
        guard cooldown > 0 else { return }
        stateLock.withLock {
            circuitOpenUntil = monotonicClock() + cooldown
        }
    }

    private func resetCircuitBreaker() {
        stateLock.withLock {
            circuitOpenUntil = nil
        }
    }

    private func sendRequest(
        _ request: NotifyRequest,
        timeoutMs effectiveTimeoutMs: Int
    ) -> (response: NotifyResponse, timedOut: Bool) {
        guard let requestData = try? Self.sharedEncoder.encode(request) else {
            return (NotifyResponse(ok: false, code: "INVALID_PAYLOAD", error: "encode failed"), false)
        }

        var payload = requestData
        payload.append(0x0A)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        if fd < 0 {
            return (NotifyResponse(ok: false, code: "AGENT_UNAVAILABLE", error: "socket create failed"), false)
        }
        defer { close(fd) }

        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        let clampedTimeoutMs = max(effectiveTimeoutMs, 1)
        UdsLineFraming.applySocketTimeouts(fd: fd, timeoutMs: clampedTimeoutMs)

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)

        let maxPathLength = MemoryLayout.size(ofValue: addr.sun_path)
        if socketPath.utf8.count >= maxPathLength {
            return (NotifyResponse(ok: false, code: "AGENT_UNAVAILABLE", error: "socket path too long"), false)
        }

        withUnsafeMutableBytes(of: &addr.sun_path) { buffer in
            buffer.initializeMemory(as: CChar.self, repeating: 0)
            _ = socketPath.withCString { src in
                strncpy(buffer.baseAddress?.assumingMemoryBound(to: CChar.self), src, maxPathLength - 1)
            }
        }

        let connected = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }

        if connected != 0 {
            let errorCode = errno
            if errorCode == ETIMEDOUT {
                return (NotifyResponse(ok: false, code: "AGENT_UNAVAILABLE", error: String(cString: strerror(errorCode))), true)
            }
            if errorCode == ENOENT || errorCode == ECONNREFUSED {
                return (NotifyResponse(ok: false, code: "AGENT_UNAVAILABLE", error: String(cString: strerror(errorCode))), false)
            }
            return (NotifyResponse(ok: false, code: "RENDER_FAILED", error: String(cString: strerror(errorCode))), false)
        }

        let sendOutcome = UdsLineFraming.sendAll(fd: fd, data: payload)
        if !sendOutcome.ok {
            return (
                NotifyResponse(ok: false, code: "AGENT_UNAVAILABLE", error: sendOutcome.timedOut ? "notify timeout" : "send failed"),
                sendOutcome.timedOut
            )
        }

        let responseData: Data
        do {
            responseData = try UdsLineFraming.readLine(fd: fd, timeoutMs: clampedTimeoutMs)
        } catch UdsLineFraming.ReadError.timeout {
            return (NotifyResponse(ok: false, code: "AGENT_UNAVAILABLE", error: "notify timeout"), true)
        } catch UdsLineFraming.ReadError.payloadTooLarge {
            return (NotifyResponse(ok: false, code: "RENDER_FAILED", error: "invalid notifier response"), false)
        } catch {
            return (NotifyResponse(ok: false, code: "AGENT_UNAVAILABLE", error: "notify timeout"), false)
        }

        do {
            let decoded = try Self.sharedDecoder.decode(NotifyResponse.self, from: responseData)
            return (decoded, false)
        } catch {
            return (NotifyResponse(ok: false, code: "RENDER_FAILED", error: "invalid notifier response"), false)
        }
    }
}
