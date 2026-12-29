import CicadaUI
import Darwin
import Foundation

enum SentinelIPCAction: String, Codable {
    case start = "sentry_start"
    case stop = "sentry_stop"
    case status = "sentry_status"
    case unlock = "sentry_unlock"
    case privacyShieldEnable = "privacy_shield_enable"
    case privacyShieldDisable = "privacy_shield_disable"
    case systemLockConfirmed = "system_lock_confirmed"
}

struct SentinelIPCRequest: Codable {
    let action: SentinelIPCAction
    let theme: String?

    init(action: SentinelIPCAction, theme: String? = nil) {
        self.action = action
        self.theme = theme
    }
}

final class SentinelIPCServer {
    static let shared = SentinelIPCServer()

    private static let maxRequestBytes = 16 * 1024

    private final class ClientConnection {
        let fd: Int32
        var readBuffer = Data()
        var completedLineData: Data?
        var payloadTooLarge = false
        var readSource: DispatchSourceRead?
        var readTimer: DispatchSourceTimer?
        var dispatchTimer: DispatchSourceTimer?
        var didFinishRead = false
        var didReply = false
        private var isFDClosed = false

        init(fd: Int32) {
            self.fd = fd
            self.readBuffer.reserveCapacity(512)
        }

        func closeFDIfNeeded() {
            guard !isFDClosed else { return }
            isFDClosed = true
            close(fd)
        }

        deinit {
            readTimer?.cancel()
            dispatchTimer?.cancel()
            closeFDIfNeeded()
        }
    }

    private let socketPath: String
    private let ioTimeout: TimeInterval
    private let dispatchTimeout: TimeInterval
    private let customActionHandler: (@MainActor (SentinelIPCRequest) -> SentinelCommandResult)?
    private let acceptQueue = DispatchQueue(label: "com.cicada.sentinel.ipc", qos: .userInitiated)
    private let ioQueue = DispatchQueue(label: "com.cicada.sentinel.ipc.io", qos: .userInitiated)
    // 仅在 ioQueue 上访问，管理所有在途连接生命周期，零锁开销且避免无界线程爆炸。
    private var activeConnections: [ObjectIdentifier: ClientConnection] = [:]
    // fd/running 跨线程访问（start/stop 主线程，acceptLoop 专用 queue）需加锁保护，
    // 否则在 Swift 内存模型下存在数据竞争。
    private let stateLock = NSLock()
    private var _fd: Int32 = -1
    private var _running = false
    // 用于 stop() 等待 acceptLoop 退出（join），避免 stop 后立即析构导致 use-after-free。
    private let acceptExited = DispatchSemaphore(value: 0)
    private var acceptLoopDidStart = false

    private func currentListenFD() -> Int32 {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _running ? _fd : -1
    }

    init(
        socketPath: String = CicadaSentinelPaths.sentinelSocketPath(),
        ioTimeout: TimeInterval = 2.0,
        dispatchTimeout: TimeInterval = 2.0,
        actionHandler: (@MainActor (SentinelIPCRequest) -> SentinelCommandResult)? = nil
    ) {
        self.socketPath = socketPath
        self.ioTimeout = max(0.05, ioTimeout)
        self.dispatchTimeout = max(0.05, dispatchTimeout)
        self.customActionHandler = actionHandler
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
            guard bound == 0, listen(socketFd, 128) == 0 else {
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
            print("[*] failed to start sentinel ipc server: \(error)")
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
            // shutdown 唤醒阻塞在 accept() 上的 acceptLoop（best effort，
            // 监听 socket 在 macOS 上 shutdown 可能返回 ENOTCONN，可忽略），
            // close 释放 fd。
            _ = shutdown(fdToShutdown, SHUT_RDWR)
            close(fdToShutdown)
        }
        _ = unlink(socketPath)

        // join：等待 acceptLoop 退出（最长 1s，防止异常情况下死锁）。
        if didStartLoop && wasRunning {
            _ = acceptExited.wait(timeout: .now() + 1)
        }

        ioQueue.sync {
            self.cancelAllActiveConnections()
        }
    }

    private func acceptLoop() {
        while true {
            let listenFd = currentListenFD()
            guard listenFd >= 0 else { break }

            let clientFd = accept(listenFd, nil, nil)
            if clientFd < 0 {
                if errno == EINTR { continue }
                // 停止时 accept 返回错误，单锁读取 (running, fd) 快速退出。
                if currentListenFD() < 0 { break }
                continue
            }
            // 客户端可能等不到回包先断开；不设这个选项，回包时的 SIGPIPE 会杀掉整个进程。
            var noSigPipe: Int32 = 1
            _ = setsockopt(clientFd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
            var timeout = Self.makeTimeval(seconds: ioTimeout)
            _ = setsockopt(clientFd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            _ = setsockopt(clientFd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            let flags = fcntl(clientFd, F_GETFL, 0)
            if flags >= 0 {
                _ = fcntl(clientFd, F_SETFL, flags | O_NONBLOCK)
            }

            ioQueue.async { [weak self] in
                guard let self else {
                    close(clientFd)
                    return
                }
                self.startClientConnection(clientFd)
            }
        }
    }

    private func startClientConnection(_ clientFd: Int32) {
        let connection = ClientConnection(fd: clientFd)
        let connID = ObjectIdentifier(connection)
        activeConnections[connID] = connection

        let readSource = DispatchSource.makeReadSource(fileDescriptor: clientFd, queue: ioQueue)
        let readTimer = DispatchSource.makeTimerSource(queue: ioQueue)
        connection.readSource = readSource
        connection.readTimer = readTimer

        readTimer.schedule(deadline: .now() + ioTimeout)
        readTimer.setEventHandler { [weak connection] in
            guard let connection, !connection.didFinishRead else { return }
            connection.didFinishRead = true
            connection.readTimer?.cancel()
            connection.readTimer = nil
            connection.readSource?.cancel()
        }

        readSource.setEventHandler { [weak self, weak connection] in
            guard let self, let connection, !connection.didFinishRead else { return }
            self.drainReadableBytes(for: connection)
        }

        readSource.setCancelHandler { [weak self, weak connection] in
            guard let connection else { return }
            connection.readSource = nil
            connection.readTimer?.cancel()
            connection.readTimer = nil
            guard let self else {
                connection.closeFDIfNeeded()
                return
            }
            self.handleReadCompleted(for: connection)
        }

        readSource.resume()
        readTimer.resume()
    }

    private func drainReadableBytes(for connection: ClientConnection) {
        var chunk = [UInt8](repeating: 0, count: 1024)
        while true {
            let readSize = recv(connection.fd, &chunk, chunk.count, 0)
            if readSize > 0 {
                let count = Int(readSize)
                if let newlineIndex = chunk[0 ..< count].firstIndex(of: 0x0A) {
                    if connection.readBuffer.count + newlineIndex > Self.maxRequestBytes {
                        connection.payloadTooLarge = true
                    } else {
                        connection.readBuffer.append(contentsOf: chunk[0 ..< newlineIndex])
                        if connection.readBuffer.last == 0x0D {
                            connection.readBuffer.removeLast()
                        }
                        connection.completedLineData = connection.readBuffer
                    }
                    finishReadPhase(for: connection)
                    return
                }
                if connection.readBuffer.count + count > Self.maxRequestBytes {
                    connection.payloadTooLarge = true
                    finishReadPhase(for: connection)
                    return
                }
                connection.readBuffer.append(contentsOf: chunk[0 ..< count])
            } else if readSize == 0 {
                if !connection.readBuffer.isEmpty {
                    if connection.readBuffer.last == 0x0D {
                        connection.readBuffer.removeLast()
                    }
                    connection.completedLineData = connection.readBuffer
                }
                finishReadPhase(for: connection)
                return
            } else {
                if errno == EINTR { continue }
                if errno == EAGAIN || errno == EWOULDBLOCK {
                    return
                }
                finishReadPhase(for: connection)
                return
            }
        }
    }

    private func finishReadPhase(for connection: ClientConnection) {
        guard !connection.didFinishRead else { return }
        connection.didFinishRead = true
        connection.readTimer?.cancel()
        connection.readTimer = nil
        connection.readSource?.cancel()
    }

    private func handleReadCompleted(for connection: ClientConnection) {
        if connection.payloadTooLarge {
            finishConnection(
                connection,
                with: errorResult(code: "invalid_request", message: "request too large")
            )
            return
        }

        guard let lineData = connection.completedLineData else {
            activeConnections.removeValue(forKey: ObjectIdentifier(connection))
            connection.closeFDIfNeeded()
            return
        }

        guard let request = try? JSONDecoder().decode(SentinelIPCRequest.self, from: lineData) else {
            finishConnection(
                connection,
                with: errorResult(code: "invalid_request", message: "invalid request")
            )
            return
        }

        // 非阻塞 ioQueue -> DispatchQueue.main.async -> ioQueue 续体：零信号量阻塞、零线程爆炸。
        let dispatchTimer = DispatchSource.makeTimerSource(queue: ioQueue)
        connection.dispatchTimer = dispatchTimer
        dispatchTimer.schedule(deadline: .now() + dispatchTimeout)
        dispatchTimer.setEventHandler { [weak self, weak connection] in
            guard let self, let connection else { return }
            self.finishConnection(
                connection,
                with: self.errorResult(code: "timeout", message: "sentinel command timed out")
            )
        }
        dispatchTimer.resume()

        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let response = self.executeOnMainActor(request)
                self.ioQueue.async {
                    self.finishConnection(connection, with: response)
                }
            }
        }
    }

    private func finishConnection(_ connection: ClientConnection, with response: SentinelCommandResult) {
        guard !connection.didReply else { return }
        connection.didReply = true
        connection.dispatchTimer?.cancel()
        connection.dispatchTimer = nil
        activeConnections.removeValue(forKey: ObjectIdentifier(connection))

        // 切回阻塞模式并保留 SO_SNDTIMEO，确保完整写出响应且不因慢读取端无限卡死。
        let flags = fcntl(connection.fd, F_GETFL, 0)
        if flags >= 0 {
            _ = fcntl(connection.fd, F_SETFL, flags & ~O_NONBLOCK)
        }
        writeResponse(clientFD: connection.fd, response: response)
        connection.closeFDIfNeeded()
    }

    private func cancelAllActiveConnections() {
        let connections = Array(activeConnections.values)
        for connection in connections {
            connection.readTimer?.cancel()
            connection.readTimer = nil
            connection.dispatchTimer?.cancel()
            connection.dispatchTimer = nil
            if let readSource = connection.readSource {
                connection.didFinishRead = true
                connection.completedLineData = nil
                readSource.cancel()
            } else {
                connection.didReply = true
                activeConnections.removeValue(forKey: ObjectIdentifier(connection))
                connection.closeFDIfNeeded()
            }
        }
    }

    private func writeResponse(clientFD: Int32, response: SentinelCommandResult) {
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

    @MainActor
    private func executeOnMainActor(_ request: SentinelIPCRequest) -> SentinelCommandResult {
        if let customActionHandler {
            return customActionHandler(request)
        }

        let controller = SentinelController.shared
        switch request.action {
        case .start:
            return controller.start()
        case .stop:
            return controller.stop()
        case .status:
            return controller.statusResponse()
        case .unlock:
            return controller.unlockAlarm()
        case .systemLockConfirmed:
            controller.systemLockConfirmed()
            return controller.statusResponse()
        case .privacyShieldEnable:
            guard DeviceCheck.isMacLocked() == false else {
                return errorResult(code: "screen_locked", message: "请先在 Mac 上解锁屏幕")
            }
            let theme = request.theme.flatMap(PrivacyShieldTheme.init(rawValue:))
            let shield = AppModel.shared.privacyShield
            shield.engage(theme: theme)
            let current = controller.statusResponse()
            let ready = shield.inputMode == .remote || shield.inputMode == .localInteractive
            let message: String
            switch shield.inputMode {
            case .remote:
                message = "幕帘已开启（\(shield.activeTheme.displayName)）"
            case .localInteractive:
                message = "幕帘已开启。如需操作远程桌面，请在 Mac 上点「解锁并授权」。"
            case .localOnly(let reason):
                message = reason
            case .authenticating:
                message = "本机正在验证身份，远程操作已暂停"
            case .inactive, .suspended:
                message = "当前屏幕或登录会话不可用，幕帘未就绪"
            }
            return SentinelCommandResult(
                ok: ready,
                code: ready ? nil : "privacy_shield_unavailable",
                message: message,
                status: current.status
            )
        case .privacyShieldDisable:
            AppModel.shared.privacyShield.disengage()
            let current = controller.statusResponse()
            return SentinelCommandResult(
                ok: true,
                code: nil,
                message: "隐私幕帘已关闭",
                status: current.status
            )
        }
    }

    private func errorResult(code: String, message: String) -> SentinelCommandResult {
        SentinelCommandResult(
            ok: false,
            code: code,
            message: message,
            status: nil
        )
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
