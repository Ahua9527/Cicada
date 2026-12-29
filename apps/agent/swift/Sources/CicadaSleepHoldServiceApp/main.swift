import Darwin
import Foundation
import CicadaSleepHoldCore

struct SleepHoldServiceOptions {
    let socketPath: String
    let ownerUID: uid_t
    let ownerGID: gid_t
    let socketMode: mode_t
}

final class SleepHoldControlServer {
    private let socketPath: String
    private let ownerUID: uid_t
    private let ownerGID: gid_t
    private let socketMode: mode_t
    private let manager: SleepHoldSessionManager
    private var fd: Int32 = -1
    private var lockFd: Int32 = -1
    private var running = false

    init(
        socketPath: String,
        ownerUID: uid_t,
        ownerGID: gid_t,
        socketMode: mode_t = 0o600,
        manager: SleepHoldSessionManager
    ) {
        self.socketPath = socketPath
        self.ownerUID = ownerUID
        self.ownerGID = ownerGID
        self.socketMode = socketMode
        self.manager = manager
    }

    func adoptInstanceLock(_ fd: Int32) {
        lockFd = fd
    }

    func acquireInstanceLock() -> Bool {
        // 全局统一锁路径，防止 SMAppService 系统守护与传统 CLI LaunchDaemon 双开互抢全局 SleepDisabled。
        let lockPath = "/var/tmp/cicada-sleephold.lock"
        let parent = URL(fileURLWithPath: lockPath).deletingLastPathComponent().path
        try? FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
        let candidate = open(lockPath, O_CREAT | O_RDWR, 0o600)
        guard candidate >= 0 else { return true }
        if flock(candidate, LOCK_EX | LOCK_NB) != 0 {
            close(candidate)
            return false
        }
        lockFd = candidate
        return true
    }

    func start() throws {
        let parent = URL(fileURLWithPath: socketPath).deletingLastPathComponent().path
        try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
        _ = unlink(socketPath)

        let socketFd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard socketFd >= 0 else {
            throw ServerError.message("socket create failed")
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
            throw ServerError.message(String(cString: strerror(errno)))
        }

        guard listen(socketFd, 8) == 0 else {
            close(socketFd)
            throw ServerError.message(String(cString: strerror(errno)))
        }

        _ = chown(socketPath, ownerUID, ownerGID)
        _ = chmod(socketPath, socketMode)
        fd = socketFd
        running = true
        manager.startCleanupTimer()
        DispatchQueue(label: "com.cicada.sleephold.server").async { [weak self] in
            self?.acceptLoop()
        }
    }

    func stop() {
        running = false
        manager.stopCleanupTimer()
        manager.clearSessions()
        if fd >= 0 {
            close(fd)
            fd = -1
        }
        _ = unlink(socketPath)
        if lockFd >= 0 {
            close(lockFd)
            lockFd = -1
        }
    }

    private let clientQueue = DispatchQueue(label: "com.cicada.sleephold.clients", qos: .userInitiated, attributes: .concurrent)

    private func acceptLoop() {
        while running {
            let clientFd = accept(fd, nil, nil)
            if clientFd < 0 {
                continue
            }
            var noSigPipe: Int32 = 1
            _ = setsockopt(clientFd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
            var timeout = timeval(tv_sec: 2, tv_usec: 0)
            _ = setsockopt(clientFd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            _ = setsockopt(clientFd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            clientQueue.async { [weak self] in
                defer { close(clientFd) }
                self?.handleClient(clientFd)
            }
        }
    }

    private func handleClient(_ clientFd: Int32) {
        var buffer = [UInt8](repeating: 0, count: 8192)
        let readSize = recv(clientFd, &buffer, buffer.count, 0)
        let response: SleepHoldControlResponse

        if readSize <= 0 {
            response = .init(ok: false, code: "invalid_request", error: "empty request")
        } else {
            let raw = String(decoding: buffer.prefix(Int(readSize)), as: UTF8.self)
            let line = raw.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: true).first.map(String.init) ?? ""
            if let data = line.data(using: .utf8),
               let request = try? JSONDecoder().decode(SleepHoldControlRequest.self, from: data) {
                response = handle(request)
            } else {
                response = .init(ok: false, code: "invalid_request", error: "invalid request")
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

    private func handle(_ request: SleepHoldControlRequest) -> SleepHoldControlResponse {
        switch request.action {
        case .ping:
            return .init(ok: true, message: "pong")
        case .status:
            let snapshot = manager.statusSnapshot()
            return .init(
                ok: true,
                status: snapshot.status,
                activeSessions: snapshot.activeSessions
            )
        case .sessionCreate:
            let snapshot = manager.createSessionSnapshot()
            return .init(
                ok: true,
                sessionId: snapshot.sessionId,
                status: snapshot.status,
                activeSessions: snapshot.activeSessions
            )
        case .sessionExtend:
            guard let sessionId = request.sessionId else {
                return .init(ok: false, code: "session_id_required", error: "sessionId is required")
            }
            guard let snapshot = manager.extendSessionSnapshot(sessionId) else {
                return .init(ok: false, code: "session_not_found", error: "Session not found")
            }
            return .init(
                ok: true,
                sessionId: snapshot.sessionId,
                status: snapshot.status,
                activeSessions: snapshot.activeSessions
            )
        case .sessionTerminate:
            guard let sessionId = request.sessionId else {
                return .init(ok: false, code: "session_id_required", error: "sessionId is required")
            }
            guard let snapshot = manager.terminateSessionSnapshot(sessionId) else {
                return .init(ok: false, code: "session_not_found", error: "Session not found")
            }
            return .init(
                ok: true,
                sessionId: snapshot.sessionId,
                status: snapshot.status,
                activeSessions: snapshot.activeSessions
            )
        }
    }
}

private enum ServerError: Error, CustomStringConvertible {
    case message(String)

    var description: String {
        switch self {
        case let .message(message): return message
        }
    }
}

private func parseOptions(_ args: [String]) throws -> SleepHoldServiceOptions {
    // SMAppService.daemon 默认无参启动（或显式传 --system-daemon）：绑定系统级共享 socket（root:staff 0660），
    // 免除命令行手动传 --uid/--gid，兼容当前登录用户下的 cicada-agent 与沙箱 Cicada.app。
    if args.isEmpty || (args.count == 1 && args[0] == "--system-daemon") {
        let staffGID: gid_t = getgrnam("staff")?.pointee.gr_gid ?? 20
        return SleepHoldServiceOptions(
            socketPath: "/var/tmp/cicada-sleephold.sock",
            ownerUID: 0,
            ownerGID: staffGID,
            socketMode: 0o660
        )
    }

    var socketPath: String?
    var uid: uid_t?
    var gid: gid_t?
    var index = 0

    while index < args.count {
        switch args[index] {
        case "--system-daemon":
            let staffGID: gid_t = getgrnam("staff")?.pointee.gr_gid ?? 20
            return SleepHoldServiceOptions(
                socketPath: "/var/tmp/cicada-sleephold.sock",
                ownerUID: 0,
                ownerGID: staffGID,
                socketMode: 0o660
            )
        case "--socket":
            guard index + 1 < args.count else { throw ServerError.message("--socket requires a value") }
            socketPath = args[index + 1]
            index += 2
        case "--uid":
            guard index + 1 < args.count, let value = UInt32(args[index + 1]) else {
                throw ServerError.message("--uid requires a numeric value")
            }
            uid = uid_t(value)
            index += 2
        case "--gid":
            guard index + 1 < args.count, let value = UInt32(args[index + 1]) else {
                throw ServerError.message("--gid requires a numeric value")
            }
            gid = gid_t(value)
            index += 2
        default:
            throw ServerError.message("unknown argument: \(args[index])")
        }
    }

    guard let socketPath, let uid, let gid else {
        throw ServerError.message("--socket, --uid and --gid are required")
    }

    return SleepHoldServiceOptions(socketPath: socketPath, ownerUID: uid, ownerGID: gid, socketMode: 0o600)
}

private func copySocketPath(_ path: String, into addr: inout sockaddr_un) throws {
    let maxPathLength = MemoryLayout.size(ofValue: addr.sun_path)
    if path.utf8.count >= maxPathLength {
        throw ServerError.message("socket path is too long")
    }

    withUnsafeMutableBytes(of: &addr.sun_path) { buffer in
        buffer.initializeMemory(as: CChar.self, repeating: 0)
        _ = path.withCString { src in
            strncpy(buffer.baseAddress?.assumingMemoryBound(to: CChar.self), src, maxPathLength - 1)
        }
    }
}

guard getuid() == 0 else {
    fputs("cicada-sleephold must run as root\n", stderr)
    exit(1)
}

private func acquireGlobalSleepHoldLock() -> Int32? {
    let lockPath = "/var/tmp/cicada-sleephold.lock"
    let parent = URL(fileURLWithPath: lockPath).deletingLastPathComponent().path
    try? FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
    let candidate = open(lockPath, O_CREAT | O_RDWR, 0o600)
    guard candidate >= 0 else { return nil }
    if flock(candidate, LOCK_EX | LOCK_NB) != 0 {
        close(candidate)
        return -1
    }
    return candidate
}

do {
    let options = try parseOptions(Array(CommandLine.arguments.dropFirst()))
    // 必须在创建 SleepHoldSessionManager 之前拿到全局实例锁：
    // SleepHoldSessionManager.init 会立即写入 SleepDisabled = false，若重复进程先初始化再退锁，会反复清零正在运行的合盖防休眠！
    let preLockFd = acquireGlobalSleepHoldLock()
    if preLockFd == -1 {
        exit(0)
    }
    let manager = SleepHoldSessionManager()
    let server = SleepHoldControlServer(
        socketPath: options.socketPath,
        ownerUID: options.ownerUID,
        ownerGID: options.ownerGID,
        socketMode: options.socketMode,
        manager: manager
    )
    if let preLockFd, preLockFd >= 0 {
        server.adoptInstanceLock(preLockFd)
    }
    try server.start()

    signal(SIGPIPE, SIG_IGN)
    signal(SIGINT, SIG_IGN)
    signal(SIGTERM, SIG_IGN)
    let queue = DispatchQueue(label: "com.cicada.sleephold.signal")
    let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: queue)
    term.setEventHandler {
        server.stop()
        exit(0)
    }
    term.resume()
    let int = DispatchSource.makeSignalSource(signal: SIGINT, queue: queue)
    int.setEventHandler {
        server.stop()
        exit(0)
    }
    int.resume()
    let retainedSignalSources = [term, int]
    withExtendedLifetime(retainedSignalSources) {
        RunLoop.main.run()
    }
} catch {
    fputs("cicada-sleephold failed: \(error)\n", stderr)
    exit(1)
}
