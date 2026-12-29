import Darwin
import Foundation
import CicadaCore
import CicadaSleepHoldCore

public struct SleepHoldServiceStatus {
    public let installed: Bool
    public let running: Bool
    public let plistPath: String
    public let binaryPath: String
    public let socketPath: String
    public let powerStatus: SleepHoldPowerStatus
    public let activeSessions: Int

    public init(
        installed: Bool,
        running: Bool,
        plistPath: String,
        binaryPath: String,
        socketPath: String,
        powerStatus: SleepHoldPowerStatus,
        activeSessions: Int
    ) {
        self.installed = installed
        self.running = running
        self.plistPath = plistPath
        self.binaryPath = binaryPath
        self.socketPath = socketPath
        self.powerStatus = powerStatus
        self.activeSessions = activeSessions
    }

    public func dictionary() -> [String: Any] {
        [
            "installed": installed,
            "running": running,
            "plistPath": plistPath,
            "binaryPath": binaryPath,
            "socketPath": socketPath,
            "powerStatus": powerStatus.rawValue,
            "activeSessions": activeSessions,
        ]
    }
}

public protocol SleepHoldManaging {
    func install() throws
    func uninstall()
    func status() -> SleepHoldServiceStatus
    func ping() throws -> SleepHoldControlResponse
    func createSession() throws -> SleepHoldControlResponse
    func extendSession(_ sessionId: String) throws -> SleepHoldControlResponse
    func terminateSession(_ sessionId: String) throws -> SleepHoldControlResponse
}

public enum SleepHoldControlError: Error, CustomStringConvertible {
    case unavailable(String)
    case invalidPayload
    case socketPathTooLong

    public var description: String {
        switch self {
        case let .unavailable(message): return message
        case .invalidPayload: return "invalid sleephold payload"
        case .socketPathTooLong: return "sleephold socket path is too long"
        }
    }
}

/// `@unchecked Sendable`：实例字段 `socketPath`/`timeoutMs` 均为 `let` 不可变；
/// `request(_:)` 每次调用新建独立 fd，POSIX socket 调用本身线程安全，
/// 无实例可变状态，故可安全跨 `Task.detached` 逃逸。
public final class SleepHoldControlClient: @unchecked Sendable {
    private enum SendAttemptError: Error {
        case fallbackEligible(SleepHoldControlError)
        case terminal(Error)
    }

    private let explicitSocketPaths: [String]?
    private let timeoutMs: Int

    public init(socketPath: String? = nil, timeoutMs: Int = 1000) {
        self.explicitSocketPaths = socketPath.map { [$0] }
        self.timeoutMs = timeoutMs
    }

    public init(socketPaths: [String], timeoutMs: Int = 1000) {
        self.explicitSocketPaths = socketPaths
        self.timeoutMs = timeoutMs
    }

    private func candidateSocketPaths() -> [String] {
        if let explicitSocketPaths {
            return explicitSocketPaths
        }
        let primary = RuntimePaths.resolvedSleepHoldSocketPath()
        let secondary = (primary == RuntimePaths.systemSleepHoldSocketPath)
            ? RuntimePaths.sleepHoldSocketPath
            : RuntimePaths.systemSleepHoldSocketPath
        return [primary, secondary]
    }

    public func ping() throws -> SleepHoldControlResponse {
        try request(.init(action: .ping))
    }

    public func status() throws -> SleepHoldControlResponse {
        try request(.init(action: .status))
    }

    public func createSession() throws -> SleepHoldControlResponse {
        try request(.init(action: .sessionCreate))
    }

    public func extendSession(_ sessionId: String) throws -> SleepHoldControlResponse {
        try request(.init(action: .sessionExtend, sessionId: sessionId))
    }

    public func terminateSession(_ sessionId: String) throws -> SleepHoldControlResponse {
        try request(.init(action: .sessionTerminate, sessionId: sessionId))
    }

    public func request(_ request: SleepHoldControlRequest) throws -> SleepHoldControlResponse {
        var payload = try JSONEncoder().encode(request)
        payload.append(0x0A)

        var lastError: Error = SleepHoldControlError.unavailable("sleephold socket unavailable")
        for targetPath in candidateSocketPaths() {
            do {
                return try sendPayload(payload, to: targetPath)
            } catch let SendAttemptError.fallbackEligible(error) {
                // 仅当目标 socket 不存在 (ENOENT) 或无监听者 (ECONNREFUSED) 时尝试备用路径；
                // 对已连接但卡死的 socket（ETIMEDOUT/EAGAIN 等）立即失败，避免双倍 1000ms 超时与误掩盖根因。
                lastError = error
            } catch let SendAttemptError.terminal(error) {
                throw error
            } catch {
                throw error
            }
        }
        throw lastError
    }

    private func sendPayload(_ payload: Data, to socketPath: String) throws -> SleepHoldControlResponse {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        if fd < 0 {
            throw SendAttemptError.terminal(SleepHoldControlError.unavailable("sleephold socket create failed"))
        }
        defer { close(fd) }

        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: Int(timeoutMs / 1000), tv_usec: Int32(timeoutMs % 1000 * 1000))
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        do {
            try copySocketPath(socketPath, into: &addr)
        } catch {
            throw SendAttemptError.terminal(error)
        }

        let connected = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else {
            let err = errno
            let controlError = SleepHoldControlError.unavailable(String(cString: strerror(err)))
            if err == ENOENT || err == ECONNREFUSED {
                throw SendAttemptError.fallbackEligible(controlError)
            }
            throw SendAttemptError.terminal(controlError)
        }

        let sent = payload.withUnsafeBytes {
            send(fd, $0.baseAddress, payload.count, 0)
        }
        guard sent > 0 else {
            throw SendAttemptError.terminal(SleepHoldControlError.unavailable("sleephold send failed"))
        }

        var buffer = [UInt8](repeating: 0, count: 8192)
        let readSize = recv(fd, &buffer, buffer.count, 0)
        guard readSize > 0 else {
            throw SendAttemptError.terminal(SleepHoldControlError.unavailable("sleephold timeout"))
        }

        let raw = String(decoding: buffer.prefix(Int(readSize)), as: UTF8.self)
        let line = raw.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: true).first.map(String.init) ?? ""
        guard let data = line.data(using: .utf8) else {
            throw SendAttemptError.terminal(SleepHoldControlError.invalidPayload)
        }
        do {
            return try JSONDecoder().decode(SleepHoldControlResponse.self, from: data)
        } catch {
            throw SendAttemptError.terminal(error)
        }
    }
}

public final class SleepHoldServiceManager: SleepHoldManaging {
    private let runner: ProcessRunner
    private let client: SleepHoldControlClient
    private let fm = FileManager.default

    public init(runner: ProcessRunner = ProcessRunner(), client: SleepHoldControlClient = SleepHoldControlClient()) {
        self.runner = runner
        self.client = client
    }

    public func install() throws {
        let plistPath = try prepareInstall()
        try runSudo(["/bin/cp", "-f", plistPath, RuntimePaths.sleepHoldPlistPath])
        try runSudo(["/usr/sbin/chown", "root:wheel", RuntimePaths.sleepHoldPlistPath])
        try runSudo(["/bin/chmod", "644", RuntimePaths.sleepHoldPlistPath])

        _ = runner.run("/usr/bin/sudo", args: ["/bin/launchctl", "unload", RuntimePaths.sleepHoldPlistPath], timeoutMs: 30_000)
        try runSudo(["/bin/launchctl", "load", RuntimePaths.sleepHoldPlistPath])

        var ready = false
        for _ in 0 ..< 15 {
            if (try? client.ping().ok) == true {
                ready = true
                break
            }
            usleep(200_000)
        }
        if !ready {
            throw CicadaError.command("SleepHold service 已装载但未响应 ping，请检查权限或是否有 SMAppService 实例占用")
        }
    }

    public func uninstall() {
        _ = runner.run("/usr/bin/sudo", args: ["/bin/launchctl", "unload", RuntimePaths.sleepHoldPlistPath], timeoutMs: 30_000)
        _ = runner.run("/usr/bin/sudo", args: ["/bin/rm", "-f", RuntimePaths.sleepHoldPlistPath, RuntimePaths.systemSleepHoldSocketPath], timeoutMs: 30_000)
        _ = unlink(RuntimePaths.sleepHoldSocketPath)
    }

    public func status() -> SleepHoldServiceStatus {
        let response = try? client.status()
        let running = response?.ok == true
        let resolvedBinary = RuntimePaths.resolveSleepHoldSourceBinaryPath(fileExists: { fm.fileExists(atPath: $0) })
        let installed = running
            || (fm.fileExists(atPath: RuntimePaths.sleepHoldPlistPath) && fm.fileExists(atPath: resolvedBinary))
        return SleepHoldServiceStatus(
            installed: installed,
            running: running,
            plistPath: RuntimePaths.sleepHoldPlistPath,
            binaryPath: resolvedBinary,
            socketPath: RuntimePaths.resolvedSleepHoldSocketPath(fileManager: fm),
            powerStatus: response?.status ?? .unknown,
            activeSessions: response?.activeSessions ?? 0
        )
    }

    public func ping() throws -> SleepHoldControlResponse {
        try client.ping()
    }

    public func createSession() throws -> SleepHoldControlResponse {
        try client.createSession()
    }

    public func extendSession(_ sessionId: String) throws -> SleepHoldControlResponse {
        try client.extendSession(sessionId)
    }

    public func terminateSession(_ sessionId: String) throws -> SleepHoldControlResponse {
        try client.terminateSession(sessionId)
    }

    /// 生成 launchd plist。socket/日志路径与属主取 `context`（发起安装的登录用户），
    /// 不能用 RuntimePaths 静态值——sudo 运行时它们解析到 /var/root。
    private func sleepHoldPlist(context: SleepHoldInstallContext, binaryPath: String) -> String {
        let uid = context.uid
        let gid = context.gid
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
          <key>Label</key>
          <string>\(RuntimePaths.sleepHoldLabel)</string>
          <key>ProgramArguments</key>
          <array>
            <string>\(binaryPath)</string>
            <string>--socket</string>
            <string>\(context.socketPath)</string>
            <string>--uid</string>
            <string>\(uid)</string>
            <string>--gid</string>
            <string>\(gid)</string>
          </array>
          <key>RunAtLoad</key>
          <true/>
          <key>KeepAlive</key>
          <dict>
            <key>Crashed</key>
            <true/>
          </dict>
          <key>StandardOutPath</key>
          <string>\(context.stdoutPath)</string>
          <key>StandardErrorPath</key>
          <string>\(context.stderrPath)</string>
        </dict>
        </plist>
        """
    }

    /// 安装前准备（无需提权）：建好目录、确认 helper 已随 App 安装、把 launchd plist
    /// 写入 runDir，返回待拷贝的 plist 源路径。
    ///
    /// `install()`（CLI sudo 路径）与 GUI 的提权安装共用此准备步骤；GUI 调用方随后
    /// 自行以 root 身份把该 plist 拷到 `RuntimePaths.sleepHoldPlistPath` 并装载
    /// （本层不允许直接调用外部提权二进制，见 CommandExecutionDependencyTests）。
    public func prepareInstall() throws -> String {
        let context = try SleepHoldInstallContext.resolve()
        try fm.createDirectory(atPath: context.cicadaHome, withIntermediateDirectories: true)
        try fm.createDirectory(atPath: context.runDir, withIntermediateDirectories: true)
        if getuid() == 0 {
            // sudo/提权运行：目录归还给目标用户，否则 App 端无法写入 ~/.cicada/run。
            chown(context.cicadaHome, context.uid, context.gid)
            chown(context.runDir, context.uid, context.gid)
        }

        let binaryPath = RuntimePaths.resolveSleepHoldSourceBinaryPath(fileExists: { fm.fileExists(atPath: $0) })
        guard fm.fileExists(atPath: binaryPath) else {
            throw CicadaError.io("SleepHold helper 不存在: \(binaryPath)。请先将 Cicada.app 安装到 /Applications 或先执行构建")
        }

        let plistPath = context.runDir + "/com.cicada.sleephold.plist"
        try sleepHoldPlist(context: context, binaryPath: binaryPath).write(toFile: plistPath, atomically: true, encoding: .utf8)
        if getuid() == 0 {
            chown(plistPath, context.uid, context.gid)
        }
        return plistPath
    }

    private func runSudo(_ args: [String]) throws {
        let result = runner.run("/usr/bin/sudo", args: args, timeoutMs: 30_000)
        guard result.code == 0 else {
            throw CicadaError.command(result.stderr.isEmpty ? result.stdout : result.stderr)
        }
    }
}

struct SleepHoldLeaseState: Equatable {
    let status: String
    let sessionId: String?
}

protocol SleepHoldLeasing: AnyObject {
    var isActive: Bool { get }
    func start() -> Result<SleepHoldLeaseState, NativeCommandError>
    func stop() -> Result<SleepHoldLeaseState, NativeCommandError>
}

final class SleepHoldLeaseController: SleepHoldLeasing {
    private let client: SleepHoldControlClient
    private let lock = NSLock()
    private var sessionId: String?
    private var timer: DispatchSourceTimer?

    init(client: SleepHoldControlClient = SleepHoldControlClient()) {
        self.client = client
    }

    var isActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return sessionId != nil
    }

    func start() -> Result<SleepHoldLeaseState, NativeCommandError> {
        lock.lock()
        let existingId = sessionId
        lock.unlock()

        if let existingId {
            let extended = extendKnownSession(existingId)
            if case .success = extended {
                return extended
            }
            // 旧会话可能因 sleephold 重启或超时失效，清空并自动重建会话
            lock.lock()
            if sessionId == existingId {
                sessionId = nil
            }
            lock.unlock()
        }

        do {
            let response = try client.createSession()
            guard response.ok, let newSessionId = response.sessionId else {
                return .failure(.message(response.error ?? "SleepHold session create failed"))
            }
            lock.lock()
            sessionId = newSessionId
            scheduleRefreshLocked()
            lock.unlock()
            return .success(SleepHoldLeaseState(status: "active", sessionId: newSessionId))
        } catch {
            return .failure(.message(String(describing: error)))
        }
    }

    func stop() -> Result<SleepHoldLeaseState, NativeCommandError> {
        lock.lock()
        let current = sessionId
        sessionId = nil
        let currentTimer = timer
        timer = nil
        lock.unlock()
        currentTimer?.cancel()

        guard let current else {
            return .success(SleepHoldLeaseState(status: "not_running", sessionId: nil))
        }

        do {
            let response = try client.terminateSession(current)
            if response.ok || response.code == "session_not_found" {
                return .success(SleepHoldLeaseState(status: "stopped", sessionId: current))
            }
            return .failure(.message(response.error ?? "SleepHold session terminate failed"))
        } catch {
            return .failure(.message(String(describing: error)))
        }
    }

    private func extendKnownSession(_ sessionId: String) -> Result<SleepHoldLeaseState, NativeCommandError> {
        do {
            let response = try client.extendSession(sessionId)
            guard response.ok else {
                return .failure(.message(response.error ?? "SleepHold session extend failed"))
            }
            return .success(SleepHoldLeaseState(status: "active", sessionId: sessionId))
        } catch {
            return .failure(.message(String(describing: error)))
        }
    }

    private var consecutiveRefreshFailures = 0

    private func scheduleRefreshLocked() {
        timer?.cancel()
        consecutiveRefreshFailures = 0
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "com.cicada.sleephold.lease"))
        timer.schedule(deadline: .now() + 15, repeating: 15)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let current = self.sessionId
            self.lock.unlock()
            guard let current else { return }

            if let extended = try? self.client.extendSession(current), extended.ok {
                self.lock.lock()
                self.consecutiveRefreshFailures = 0
                self.lock.unlock()
                return
            }

            // 续租失败（如 sleephold 重启导致 session_not_found 或短暂卡顿）：立即尝试重新申请租约自愈。
            if let recreated = try? self.client.createSession(), recreated.ok, let newSessionId = recreated.sessionId {
                self.lock.lock()
                if self.sessionId == current {
                    self.sessionId = newSessionId
                    self.consecutiveRefreshFailures = 0
                }
                self.lock.unlock()
                return
            }

            // 连续自愈失败后如实清空 sessionId，防止上层长期谎报 lid_guard_active = true。
            self.lock.lock()
            if self.sessionId == current {
                self.consecutiveRefreshFailures += 1
                if self.consecutiveRefreshFailures >= 2 {
                    self.sessionId = nil
                    self.timer?.cancel()
                    self.timer = nil
                }
            }
            self.lock.unlock()
        }
        timer.resume()
        self.timer = timer
    }
}

private func copySocketPath(_ path: String, into addr: inout sockaddr_un) throws {
    let maxPathLength = MemoryLayout.size(ofValue: addr.sun_path)
    if path.utf8.count >= maxPathLength {
        throw SleepHoldControlError.socketPathTooLong
    }

    withUnsafeMutableBytes(of: &addr.sun_path) { buffer in
        buffer.initializeMemory(as: CChar.self, repeating: 0)
        _ = path.withCString { src in
            strncpy(buffer.baseAddress?.assumingMemoryBound(to: CChar.self), src, maxPathLength - 1)
        }
    }
}
