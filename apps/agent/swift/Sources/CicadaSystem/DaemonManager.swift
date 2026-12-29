import Foundation
import CicadaCore

public struct DaemonStatus {
    public let installed: Bool
    public let running: Bool
    public let plistPath: String
    public let binaryPath: String

    public init(installed: Bool, running: Bool, plistPath: String, binaryPath: String) {
        self.installed = installed
        self.running = running
        self.plistPath = plistPath
        self.binaryPath = binaryPath
    }
}

public final class DaemonManager {
    private let runner: any ProcessRunning
    private let fm = FileManager.default
    private let plistPath: String
    private let socketPath: String
    private let daemonLabel: String

    public init(runner: ProcessRunner = ProcessRunner()) {
        self.runner = runner
        self.plistPath = RuntimePaths.daemonPlistPath
        self.socketPath = RuntimePaths.daemonSocketPath
        self.daemonLabel = RuntimePaths.daemonLabel
    }

    init(
        runner: any ProcessRunning,
        plistPath: String = RuntimePaths.daemonPlistPath,
        socketPath: String = RuntimePaths.daemonSocketPath,
        daemonLabel: String = RuntimePaths.daemonLabel
    ) {
        self.runner = runner
        self.plistPath = plistPath
        self.socketPath = socketPath
        self.daemonLabel = daemonLabel
    }

    public func install(sourceBinaryPath: String? = nil) throws {
        _ = try ConfigStore().initializeLocalDefaultIfNeeded()

        let source = resolveSourceBinaryPath(sourceBinaryPath)
        guard fm.fileExists(atPath: source) else {
            throw CicadaError.io("daemon 二进制不存在: \(source)")
        }

        try fm.createDirectory(atPath: RuntimePaths.cicadaHome, withIntermediateDirectories: true)
        try fm.createDirectory(atPath: RuntimePaths.runDir, withIntermediateDirectories: true)
        _ = chmod(source, 0o755)

        let legacyScriptPath = RuntimePaths.cicadaHome + "/cicada-agent.js"
        if fm.fileExists(atPath: legacyScriptPath) {
            try? fm.removeItem(atPath: legacyScriptPath)
        }

        let plistDir = (RuntimePaths.daemonPlistPath as NSString).deletingLastPathComponent
        try fm.createDirectory(atPath: plistDir, withIntermediateDirectories: true)
        let plist = daemonPlist(binaryPath: source)
        try plist.write(toFile: RuntimePaths.daemonPlistPath, atomically: true, encoding: .utf8)

        _ = runner.run("/bin/launchctl", args: ["unload", RuntimePaths.daemonPlistPath], timeoutMs: 5_000)
        let load = runner.run("/bin/launchctl", args: ["load", RuntimePaths.daemonPlistPath], timeoutMs: 5_000)
        if load.code != 0 {
            throw CicadaError.command("daemon load 失败: \(load.stderr)")
        }

        if !startAgentWithRetry() {
            throw CicadaError.command("daemon start 失败")
        }
    }

    public func start() throws {
        _ = runner.run("/bin/launchctl", args: ["load", RuntimePaths.daemonPlistPath], timeoutMs: 5_000)
        if !startAgentWithRetry() {
            throw CicadaError.command("daemon start 失败")
        }
    }

    // 停止后台守护：若存在传统 LaunchAgent plist 则 unload；同时兼容 DMG（SMAppService.agent）安装，
    // 通过 daemon.sock.lock 中记录的 PID 发送 SIGTERM 平滑退出（SMAppService KeepAlive.Crashed=true 不会重拉正常退出码 0）。
    public func stop() {
        if fm.fileExists(atPath: RuntimePaths.daemonPlistPath) {
            _ = runner.run("/bin/launchctl", args: ["unload", RuntimePaths.daemonPlistPath], timeoutMs: 5_000)
        }
        terminateLockedDaemonIfRunning()
    }

    private func terminateLockedDaemonIfRunning() {
        let lockPath = RuntimePaths.daemonSocketPath + ".lock"
        guard let pidText = try? String(contentsOfFile: lockPath, encoding: .utf8),
              let pid = pid_t(pidText.trimmingCharacters(in: .whitespacesAndNewlines)),
              pid > 1,
              pid != getpid(),
              kill(pid, 0) == 0
        else { return }

        var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let pathLen = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
        let runningPath = pathLen > 0 ? String(cString: pathBuffer) : ""
        guard runningPath.hasSuffix("/cicada-agent") || runningPath.contains("cicada-agent") else {
            return
        }

        _ = kill(pid, SIGTERM)
        for _ in 0 ..< 20 {
            if kill(pid, 0) != 0 { break }
            usleep(100_000)
        }
    }

    public func restart() throws {
        stop()
        try start()
    }

    public func uninstall() {
        _ = runner.run("/bin/launchctl", args: ["unload", RuntimePaths.daemonPlistPath], timeoutMs: 5_000)
        _ = try? fm.removeItem(atPath: RuntimePaths.daemonPlistPath)
    }

    public func status() -> DaemonStatus {
        // 优先探测本地 UDS 控制通道：进程存活时零子进程开销直接短路返回（兼容 SMAppService 与 LaunchAgent）。
        if Self.isDaemonSocketAlive(path: socketPath) {
            return DaemonStatus(
                installed: true,
                running: true,
                plistPath: plistPath,
                binaryPath: RuntimePaths.resolveDaemonSourceBinaryPath()
            )
        }

        let plistInstalled = fm.fileExists(atPath: plistPath)
        // 未连上 socket 时按 label 定向查询，避免拉取完整 launchd 任务表。
        let targeted = runner.run("/bin/launchctl", args: ["list", daemonLabel], timeoutMs: 5_000)
        let launchdRunning = targeted.code == 0 && Self.hasLiveLaunchdServicePID(serviceOutput: targeted.stdout)
        let running = launchdRunning
        let installed = plistInstalled || running

        return DaemonStatus(
            installed: installed,
            running: running,
            plistPath: plistPath,
            binaryPath: RuntimePaths.resolveDaemonSourceBinaryPath()
        )
    }

    static func hasLiveLaunchdPID(listOutput: String, label: String) -> Bool {
        for rawLine in listOutput.split(separator: "\n") {
            let parts = rawLine.split(whereSeparator: { $0 == "\t" || $0 == " " })
            guard parts.count >= 3, parts[2] == Substring(label) else { continue }
            if let pid = Int(parts[0]), pid > 0 {
                return true
            }
        }
        return false
    }

    static func hasLiveLaunchdServicePID(serviceOutput: String) -> Bool {
        for rawLine in serviceOutput.split(separator: "\n") {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("\"PID\""), let eqIdx = trimmed.firstIndex(of: "=") else { continue }
            let rhs = trimmed[trimmed.index(after: eqIdx)...]
                .trimmingCharacters(in: CharacterSet(charactersIn: " \t;"))
            if let pid = Int(rhs), pid > 0 {
                return true
            }
        }
        return false
    }

    private static func isDaemonSocketAlive(path: String) -> Bool {
        guard FileManager.default.fileExists(atPath: path) else { return false }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var timeout = timeval(tv_sec: 0, tv_usec: 300_000)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard path.utf8.count < maxLen else { return false }
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            buf.initializeMemory(as: CChar.self, repeating: 0)
            _ = path.withCString { src in
                strncpy(buf.baseAddress?.assumingMemoryBound(to: CChar.self), src, maxLen - 1)
            }
        }
        return withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0
            }
        }
    }

    public func logPaths() -> [String] {
        [RuntimePaths.daemonLogPath, RuntimePaths.daemonStdoutPath, RuntimePaths.daemonStderrPath]
    }

    private func resolveSourceBinaryPath(_ explicitPath: String?) -> String {
        RuntimePaths.resolveDaemonSourceBinaryPath(explicitPath: explicitPath)
    }

    private func daemonPlist(binaryPath: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
          <key>Label</key>
          <string>\(RuntimePaths.daemonLabel)</string>
          <key>ProgramArguments</key>
          <array>
            <string>\(binaryPath)</string>
          </array>
          <key>RunAtLoad</key>
          <true/>
          <key>KeepAlive</key>
          <dict>
            <key>Crashed</key>
            <true/>
          </dict>
          <key>WorkingDirectory</key>
          <string>\(RuntimePaths.cicadaHome)</string>
          <key>StandardOutPath</key>
          <string>\(RuntimePaths.daemonStdoutPath)</string>
          <key>StandardErrorPath</key>
          <string>\(RuntimePaths.daemonStderrPath)</string>
        </dict>
        </plist>
        """
    }

    private func startAgentWithRetry() -> Bool {
        for _ in 0 ..< 10 {
            let start = runner.run("/bin/launchctl", args: ["start", RuntimePaths.daemonLabel], timeoutMs: 5_000)
            if start.code == 0 || isListed() {
                return true
            }
            usleep(100_000)
        }
        return isListed()
    }

    private func isListed() -> Bool {
        let list = runner.run("/bin/launchctl", args: ["list", daemonLabel], timeoutMs: 5_000)
        return list.code == 0
    }
}
