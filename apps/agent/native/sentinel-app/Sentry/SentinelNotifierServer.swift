import CicadaUI
import Darwin
import Foundation

struct SentinelNotifyRequest: Codable {
    let version: Int
    let id: String?
    let source: String?
    let style: String?
    let level: String
    let title: String
    let message: String?
    let durationMs: Int?
    let timestamp: Int64?
}

struct SentinelNotifyResponse: Codable, Equatable {
    let ok: Bool
    let code: String?
    let error: String?
}

@MainActor
final class SentinelNotifierRequestHandler {
    struct ValidatedRequest: Sendable {
        let isPairingRefresh: Bool
        let levelRawValue: String
        let title: String
        let message: String?
        let durationMs: Int
    }

    enum DecodeOutcome: Sendable {
        case valid(ValidatedRequest)
        case invalid(SentinelNotifyResponse)
    }

    private weak var renderer: (any SentinelNotificationRendering)?

    init(renderer: any SentinelNotificationRendering) {
        self.renderer = renderer
    }

    nonisolated static func decodeAndValidate(data: Data) -> DecodeOutcome {
        do {
            let request = try JSONDecoder().decode(SentinelNotifyRequest.self, from: data)
            let title = request.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard request.version == 1,
                  request.style == "dynamic_island",
                  !title.isEmpty
            else {
                return .invalid(.invalid("invalid request"))
            }

            let trimmedMessage = request.message?.trimmingCharacters(in: .whitespacesAndNewlines)
            return .valid(
                ValidatedRequest(
                    isPairingRefresh: request.source == "pairing",
                    levelRawValue: request.level,
                    title: title,
                    message: trimmedMessage?.isEmpty == true ? nil : trimmedMessage,
                    durationMs: max(request.durationMs ?? 2500, 500)
                )
            )
        } catch {
            return .invalid(.invalid("decode failed"))
        }
    }

    func apply(_ request: ValidatedRequest) {
        if request.isPairingRefresh {
            // 通知只触发刷新。设备信息及可操作的请求 ID 必须来自后台的真实待批列表。
            AppModel.shared.localInstrument.refreshFromHost()
        } else {
            renderer?.render(
                NotchNotificationPayload(
                    level: .from(rawValue: request.levelRawValue),
                    title: request.title,
                    message: request.message,
                    durationMs: request.durationMs
                )
            )
        }
    }

    func handle(line: String) -> SentinelNotifyResponse {
        guard let data = line.data(using: .utf8) else {
            return .invalid("invalid utf8")
        }
        switch Self.decodeAndValidate(data: data) {
        case let .valid(validated):
            apply(validated)
            return SentinelNotifyResponse(ok: true, code: nil, error: nil)
        case let .invalid(errorResponse):
            return errorResponse
        }
    }
}

final class SentinelNotifierServer {
    static let shared = SentinelNotifierServer()

    private static let maxRequestBytes = 16 * 1024

    private let socketPath: String
    private let ioTimeout: TimeInterval
    private let acceptQueue = DispatchQueue(label: "com.cicada.sentinel.notifier", qos: .userInitiated)
    private let workerQueue = DispatchQueue(
        label: "com.cicada.sentinel.notifier.worker",
        qos: .userInitiated,
        attributes: .concurrent
    )
    private let concurrencyLimit: DispatchSemaphore
    // fd/running 跨线程访问（start/stop 主线程，acceptLoop 专用 queue）需加锁保护，
    // 否则在 Swift 内存模型下存在数据竞争。
    private let stateLock = NSLock()
    private var _fd: Int32 = -1
    private var _running = false
    // 用于 stop() 等待 acceptLoop 退出（join），避免 stop 后立即析构导致 use-after-free。
    private let acceptExited = DispatchSemaphore(value: 0)
    private var acceptLoopDidStart = false
    private let handlerProvider: @MainActor () -> SentinelNotifierRequestHandler

    private func currentListenFD() -> Int32 {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _running ? _fd : -1
    }

    init(
        socketPath: String = CicadaSentinelPaths.notifierSocketPath(),
        ioTimeout: TimeInterval = 1.5,
        maxConcurrentClients: Int = 8,
        handlerProvider: @escaping @MainActor () -> SentinelNotifierRequestHandler = {
            SentinelNotifierRequestHandler(renderer: NotchNotificationCoordinator.shared)
        }
    ) {
        self.socketPath = socketPath
        self.ioTimeout = max(0.05, ioTimeout)
        self.concurrencyLimit = DispatchSemaphore(value: max(1, maxConcurrentClients))
        self.handlerProvider = handlerProvider
    }

    func start() {
        stateLock.lock()
        if _running { stateLock.unlock(); return }
        stateLock.unlock()

        do {
            try FileManager.default.createDirectory(
                atPath: (socketPath as NSString).deletingLastPathComponent,
                withIntermediateDirectories: true
            )
            _ = unlink(socketPath)

            let socketFd = socket(AF_UNIX, SOCK_STREAM, 0)
            guard socketFd >= 0 else { return }

            var addr = sockaddr_un()
            addr.sun_family = sa_family_t(AF_UNIX)
            try copySocketPath(socketPath, into: &addr)

            let bound = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(socketFd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            guard bound == 0, listen(socketFd, 64) == 0 else {
                close(socketFd)
                return
            }

            _ = chmod(socketPath, 0o600)
            stateLock.lock()
            _fd = socketFd
            _running = true
            acceptLoopDidStart = true
            stateLock.unlock()
            acceptQueue.async { [weak self] in
                self?.acceptLoop()
                self?.acceptExited.signal()
            }
        } catch {
            print("[*] failed to start sentinel notifier server: \(error)")
        }
    }

    func stop() {
        stateLock.lock()
        let wasRunning = _running
        let fdToShutdown = _fd
        _running = false
        _fd = -1
        let didStartLoop = acceptLoopDidStart
        acceptLoopDidStart = false
        stateLock.unlock()

        if fdToShutdown >= 0 {
            _ = shutdown(fdToShutdown, SHUT_RDWR)
            close(fdToShutdown)
        }
        _ = unlink(socketPath)

        // join：等待 acceptLoop 退出（最长 1s，防止异常情况下死锁）。
        if didStartLoop && wasRunning {
            _ = acceptExited.wait(timeout: .now() + 1)
        }
    }

    private func acceptLoop() {
        while true {
            let listenFd = currentListenFD()
            guard listenFd >= 0 else { break }

            let clientFd = accept(listenFd, nil, nil)
            if clientFd < 0 {
                if errno == EINTR { continue }
                if currentListenFD() < 0 { break }
                continue
            }
            // 客户端可能等不到回包先断开；不设这个选项，回包时的 SIGPIPE 会杀掉整个进程。
            var noSigPipe: Int32 = 1
            _ = setsockopt(clientFd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
            var timeout = Self.makeTimeval(seconds: ioTimeout)
            _ = setsockopt(clientFd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            _ = setsockopt(clientFd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

            guard acquireWorkerSlot() else {
                close(clientFd)
                break
            }

            workerQueue.async { [weak self] in
                defer {
                    close(clientFd)
                    self?.concurrencyLimit.signal()
                }
                self?.handleClient(clientFd)
            }
        }
    }

    private func acquireWorkerSlot() -> Bool {
        while true {
            if concurrencyLimit.wait(timeout: .now() + 0.05) == .success {
                return true
            }
            if currentListenFD() < 0 {
                return false
            }
        }
    }

    private enum ReadLineResult {
        case line(Data)
        case payloadTooLarge
        case closedOrTimedOut
    }

    private func readLine(from clientFd: Int32) -> ReadLineResult {
        var received = Data()
        received.reserveCapacity(512)
        var chunk = [UInt8](repeating: 0, count: 1024)

        while true {
            let readSize = recv(clientFd, &chunk, chunk.count, 0)
            if readSize > 0 {
                let count = Int(readSize)
                if let newlineIndex = chunk[0 ..< count].firstIndex(of: 0x0A) {
                    if received.count + newlineIndex > Self.maxRequestBytes {
                        return .payloadTooLarge
                    }
                    received.append(contentsOf: chunk[0 ..< newlineIndex])
                    if received.last == 0x0D {
                        received.removeLast()
                    }
                    return .line(received)
                }
                if received.count + count > Self.maxRequestBytes {
                    return .payloadTooLarge
                }
                received.append(contentsOf: chunk[0 ..< count])
            } else if readSize == 0 {
                guard !received.isEmpty else { return .closedOrTimedOut }
                if received.last == 0x0D {
                    received.removeLast()
                }
                return .line(received)
            } else {
                if errno == EINTR { continue }
                return .closedOrTimedOut
            }
        }
    }

    private func handleClient(_ clientFd: Int32) {
        switch readLine(from: clientFd) {
        case .closedOrTimedOut:
            return
        case .payloadTooLarge:
            writeResponse(clientFD: clientFd, response: .invalid("payload too large"))
        case let .line(lineData):
            // 在 worker 线程完成 JSON 解码与字段校验，仅将校验通过的通知切回 @MainActor 呈现。
            switch SentinelNotifierRequestHandler.decodeAndValidate(data: lineData) {
            case let .invalid(errorResponse):
                writeResponse(clientFD: clientFd, response: errorResponse)
            case let .valid(validated):
                let provider = handlerProvider
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        provider().apply(validated)
                    }
                }
                writeResponse(
                    clientFD: clientFd,
                    response: SentinelNotifyResponse(ok: true, code: nil, error: nil)
                )
            }
        }
    }

    private func writeResponse(clientFD: Int32, response: SentinelNotifyResponse) {
        guard var data = try? JSONEncoder().encode(response) else { return }
        data.append(0x0A)
        data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            var totalSent = 0
            while totalSent < data.count {
                let sent = Darwin.send(clientFD, baseAddress.advanced(by: totalSent), data.count - totalSent, 0)
                if sent > 0 {
                    totalSent += sent
                } else if sent < 0 && errno == EINTR {
                    continue
                } else {
                    break
                }
            }
        }
    }

    private static func makeTimeval(seconds: TimeInterval) -> timeval {
        let clamped = max(0.05, seconds)
        let wholeSeconds = Int(clamped)
        let microseconds = Int32(((clamped - Double(wholeSeconds)) * 1_000_000).rounded())
        return timeval(tv_sec: wholeSeconds, tv_usec: microseconds)
    }

    private func copySocketPath(_ path: String, into addr: inout sockaddr_un) throws {
        let maxPathLength = MemoryLayout.size(ofValue: addr.sun_path)
        if path.utf8.count >= maxPathLength {
            throw SleepHoldServiceClientError.socketPathTooLong
        }

        withUnsafeMutableBytes(of: &addr.sun_path) { buffer in
            buffer.initializeMemory(as: CChar.self, repeating: 0)
            _ = path.withCString { src in
                strncpy(buffer.baseAddress?.assumingMemoryBound(to: CChar.self), src, maxPathLength - 1)
            }
        }
    }
}

private extension SentinelNotifyResponse {
    static func invalid(_ error: String) -> SentinelNotifyResponse {
        SentinelNotifyResponse(ok: false, code: "INVALID_PAYLOAD", error: error)
    }
}
