import Darwin
import Foundation
import CicadaCore

public struct SentinelAppStatus {
    public let installed: Bool
    public let running: Bool
    public let plistPath: String
    public let appPath: String
    public let socketPath: String
    public let notifierSocketPath: String
    public let sentinelSocketPath: String
    public let notifierSocketReady: Bool
    public let sentinelSocketReady: Bool

    public init(
        installed: Bool,
        running: Bool,
        plistPath: String,
        appPath: String,
        socketPath: String,
        sentinelSocketPath: String = RuntimePaths.sentinelSocketPath,
        notifierSocketReady: Bool = false,
        sentinelSocketReady: Bool = false
    ) {
        self.installed = installed
        self.running = running
        self.plistPath = plistPath
        self.appPath = appPath
        self.socketPath = socketPath
        self.notifierSocketPath = socketPath
        self.sentinelSocketPath = sentinelSocketPath
        self.notifierSocketReady = notifierSocketReady
        self.sentinelSocketReady = sentinelSocketReady
    }
}

struct SentinelAppRuntimePaths {
    let runDir: String
    let sentinelLabel: String
    let sentinelAppPath: String
    let legacySentinelAppPath: String
    let sentinelExecutableName: String
    let sentinelPlistPath: String
    let sentinelStdoutPath: String
    let sentinelStderrPath: String
    let notifierSocketPath: String
    let sentinelSocketPath: String
    let daemonSocketPath: String
    let legacyNotifierLabel: String
    let legacyNotifierPlistPath: String
    let legacyNotifierBinaryPath: String

    static let live = SentinelAppRuntimePaths(
        runDir: RuntimePaths.runDir,
        sentinelLabel: RuntimePaths.sentinelLabel,
        sentinelAppPath: RuntimePaths.sentinelAppPath,
        legacySentinelAppPath: RuntimePaths.legacySentinelAppPath,
        sentinelExecutableName: "Cicada",
        sentinelPlistPath: RuntimePaths.sentinelPlistPath,
        sentinelStdoutPath: RuntimePaths.sentinelStdoutPath,
        sentinelStderrPath: RuntimePaths.sentinelStderrPath,
        notifierSocketPath: RuntimePaths.notifierSocketPath,
        sentinelSocketPath: RuntimePaths.sentinelSocketPath,
        daemonSocketPath: RuntimePaths.daemonSocketPath,
        legacyNotifierLabel: "com.cicada.notifier",
        legacyNotifierPlistPath: RuntimePaths.home + "/Library/LaunchAgents/com.cicada.notifier.plist",
        legacyNotifierBinaryPath: RuntimePaths.binDir + "/cicada-notifier"
    )
}

public final class SentinelAppManager {
    private let runner: any ProcessRunning
    private let fm = FileManager.default
    private let paths: SentinelAppRuntimePaths
    private let waitForNotifierAttempts: Int
    private let waitIntervalMicros: useconds_t

    public init(runner: any ProcessRunning = ProcessRunner()) {
        self.runner = runner
        self.paths = .live
        self.waitForNotifierAttempts = 20
        self.waitIntervalMicros = 100_000
    }

    init(
        runner: any ProcessRunning,
        paths: SentinelAppRuntimePaths,
        waitForNotifierAttempts: Int = 20,
        waitIntervalMicros: useconds_t = 100_000
    ) {
        self.runner = runner
        self.paths = paths
        self.waitForNotifierAttempts = waitForNotifierAttempts
        self.waitIntervalMicros = waitIntervalMicros
    }

    public func install(sourceAppPath: String? = nil) throws {
        cleanupLegacyNotifier()
        let source = resolveSourceAppPath(sourceAppPath)
        guard fm.fileExists(atPath: source) else {
            throw CicadaError.io("Sentinel app 不存在: \(source)")
        }

        try fm.createDirectory(atPath: paths.runDir, withIntermediateDirectories: true)
        try fm.createDirectory(atPath: (paths.sentinelAppPath as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try fm.createDirectory(atPath: (paths.sentinelPlistPath as NSString).deletingLastPathComponent, withIntermediateDirectories: true)

        if source != paths.sentinelAppPath {
            if fm.fileExists(atPath: paths.sentinelAppPath) {
                try fm.removeItem(atPath: paths.sentinelAppPath)
            }
            try fm.copyItem(atPath: source, toPath: paths.sentinelAppPath)
        }
        try removeLegacySentinelAppIfNeeded()
        try normalizeInstalledAppBundle()

        let plist = sentinelPlist(appPath: paths.sentinelAppPath)
        try plist.write(toFile: paths.sentinelPlistPath, atomically: true, encoding: .utf8)

        _ = runner.run("/bin/launchctl", args: ["unload", paths.sentinelPlistPath], timeoutMs: 5_000)
        let loadResult = runner.run("/bin/launchctl", args: ["load", paths.sentinelPlistPath], timeoutMs: 5_000)
        if loadResult.code != 0 {
            throw CicadaError.command("Sentinel load 失败: \(loadResult.stderr)")
        }
    }

    public func start() throws {
        let launchedDirectly = try launchSentinelProcess()
        if launchedDirectly {
            _ = waitForAnySocketReady(
                paths: [paths.sentinelSocketPath, paths.notifierSocketPath],
                timeoutMs: configuredWaitTimeoutMs(minAttempts: 20)
            )
        }
    }

    /// 启动 Sentinel 进程（通过 LaunchAgent 或直接 `open -g -a`），避免与上层 `ensure*` 形成叠加等待循环。
    private func launchSentinelProcess() throws -> Bool {
        cleanupLegacyNotifier()
        if fm.fileExists(atPath: paths.sentinelPlistPath) {
            _ = runner.run("/bin/launchctl", args: ["load", paths.sentinelPlistPath], timeoutMs: 5_000)
            if !startAgentWithRetry() {
                throw CicadaError.command("Sentinel start 失败")
            }
            return false
        }
        if fm.fileExists(atPath: executablePath(appPath: paths.sentinelAppPath)) {
            _ = runner.run("/usr/bin/open", args: ["-g", "-a", paths.sentinelAppPath], timeoutMs: 5_000)
            return true
        }
        throw CicadaError.command("Sentinel start 失败：未找到 Cicada.app")
    }

    public func stop() {
        _ = runner.run("/bin/launchctl", args: ["stop", paths.sentinelLabel], timeoutMs: 5_000)
        _ = runner.run("/bin/launchctl", args: ["stop", paths.legacyNotifierLabel], timeoutMs: 5_000)
        if isSocketReady(paths.sentinelSocketPath) || isSocketReady(paths.notifierSocketPath) {
            terminateDirectAppInstancesIfRunning()
        }
        waitForSentinelSocketsToClose()
    }

    private func terminateDirectAppInstancesIfRunning() {
        let targetPath = executablePath(appPath: paths.sentinelAppPath)
        let targetSuffix = "/\(RuntimePaths.sentinelAppName)/Contents/MacOS/Cicada"
        var pidCount = proc_listallpids(nil, 0)
        guard pidCount > 0 else { return }
        var pids = [pid_t](repeating: 0, count: Int(pidCount) + 64)
        let bytes = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        guard bytes > 0 else { return }
        pidCount = bytes / Int32(MemoryLayout<pid_t>.stride)
        let me = getpid()
        var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        for i in 0 ..< Int(pidCount) {
            let pid = pids[i]
            guard pid > 1, pid != me else { continue }
            let len = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
            guard len > 0 else { continue }
            let path = String(cString: pathBuffer)
            if path == targetPath || path.hasSuffix(targetSuffix) {
                _ = kill(pid, SIGTERM)
            }
        }
    }

    public func restart() throws {
        stop()
        try start()
    }

    public func uninstall() {
        _ = runner.run("/bin/launchctl", args: ["unload", paths.sentinelPlistPath], timeoutMs: 5_000)
        _ = try? fm.removeItem(atPath: paths.sentinelPlistPath)
        cleanupLegacyNotifier()
    }

    public func ensureStarted() -> Bool {
        let current = status()
        if !current.installed {
            return false
        }

        if current.notifierSocketReady {
            return true
        }

        do {
            _ = try launchSentinelProcess()
        } catch {
            Logger.warn("SentinelAppManager", "failed to start Sentinel", data: ["error": String(describing: error)])
            return false
        }

        return waitForSocketReady(
            path: paths.notifierSocketPath,
            timeoutMs: configuredWaitTimeoutMs()
        )
    }

    /// 确保 Sentinel UI 进程 (`Cicada.app`) 正在运行且 `sentinel.sock` 可连接。
    /// 即使未安装 `com.cicada.sentinel.plist`（例如直接从 `/Applications/Cicada.app` 或桌面启动），
    /// 也会优先通过当前所属 `.app` 包静默拉起 GUI 以响应隐私幕帘/警戒等 UI 指令。
    public func ensureControlSocketReady() -> Bool {
        if isSocketReady(paths.sentinelSocketPath) {
            return true
        }

        let current = status()
        if current.installed {
            do {
                _ = try launchSentinelProcess()
            } catch {
                Logger.warn("SentinelAppManager", "launchctl start Sentinel failed, falling back to open", data: ["error": String(describing: error)])
                launchAppBundleIfPresent()
            }
        } else {
            launchAppBundleIfPresent()
        }

        return waitForSocketReady(
            path: paths.sentinelSocketPath,
            timeoutMs: configuredWaitTimeoutMs(minAttempts: 25)
        )
    }

    private func launchAppBundleIfPresent() {
        let candidates = [
            RuntimePaths.currentSentryAppPath(),
            paths.sentinelAppPath,
        ].compactMap { $0 }

        for appPath in candidates where fm.fileExists(atPath: executablePath(appPath: appPath)) {
            _ = runner.run("/usr/bin/open", args: ["-g", "-a", appPath], timeoutMs: 5_000)
            return
        }
    }

    public func status() -> SentinelAppStatus {
        let appExists = fm.fileExists(atPath: executablePath(appPath: paths.sentinelAppPath))
        let plistExists = fm.fileExists(atPath: paths.sentinelPlistPath)
        let notifierSocketReady = isSocketReady(paths.notifierSocketPath)
        let sentinelSocketReady = isSocketReady(paths.sentinelSocketPath)
        let listed: Bool
        if notifierSocketReady && sentinelSocketReady {
            let listResult = runner.run("/bin/launchctl", args: ["list"], timeoutMs: 5_000)
            listed = listResult.code == 0
                && (listResult.stdout.contains(paths.sentinelLabel)
                    || listResult.stdout.contains("application.com.ahua.cicada."))
        } else {
            listed = false
        }
        let running = listed && notifierSocketReady && sentinelSocketReady
        // 兼容直接安装运行的 DMG Cicada.app（无需旧版 LaunchAgent plist）。
        let installed = appExists || (plistExists && appExists) || running

        return SentinelAppStatus(
            installed: installed,
            running: running,
            plistPath: paths.sentinelPlistPath,
            appPath: paths.sentinelAppPath,
            socketPath: paths.notifierSocketPath,
            sentinelSocketPath: paths.sentinelSocketPath,
            notifierSocketReady: notifierSocketReady,
            sentinelSocketReady: sentinelSocketReady
        )
    }

    private func resolveSourceAppPath(_ explicitPath: String?) -> String {
        if let explicitPath, !explicitPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return explicitPath
        }
        let productsDir = FileManager.default.currentDirectoryPath
            + "/native/sentinel-app/.build/DerivedData/Build/Products/Release"
        let candidates = [
            productsDir + "/" + RuntimePaths.sentinelAppName,
            paths.sentinelAppPath,
        ]
        for candidate in candidates where fm.fileExists(atPath: candidate) {
            return candidate
        }
        return candidates[0]
    }

    private func executablePath(appPath: String) -> String {
        appPath + "/Contents/MacOS/" + paths.sentinelExecutableName
    }

    private func normalizeInstalledAppBundle() throws {
        let contents = URL(fileURLWithPath: paths.sentinelAppPath)
            .appendingPathComponent("Contents", isDirectory: true)
        let executable = contents
            .appendingPathComponent("MacOS", isDirectory: true)
            .appendingPathComponent(paths.sentinelExecutableName)
        let legacyExecutable = contents
            .appendingPathComponent("MacOS", isDirectory: true)
            .appendingPathComponent("Sentry")

        if !fm.fileExists(atPath: executable.path), fm.fileExists(atPath: legacyExecutable.path) {
            try fm.copyItem(at: legacyExecutable, to: executable)
        }
        _ = chmod(executable.path, 0o755)
        try normalizeInfoPlist(at: contents.appendingPathComponent("Info.plist"))
    }

    private func normalizeInfoPlist(at url: URL) throws {
        guard fm.fileExists(atPath: url.path) else {
            return
        }

        let data = try Data(contentsOf: url)
        var format = PropertyListSerialization.PropertyListFormat.xml
        guard var plist = try PropertyListSerialization.propertyList(
            from: data,
            options: .mutableContainers,
            format: &format
        ) as? [String: Any] else {
            return
        }

        var changed = false
        if plist["CFBundleExecutable"] as? String != paths.sentinelExecutableName {
            plist["CFBundleExecutable"] = paths.sentinelExecutableName
            changed = true
        }
        if plist["CFBundleDisplayName"] as? String != "Cicada" {
            plist["CFBundleDisplayName"] = "Cicada"
            changed = true
        }
        guard changed else {
            return
        }

        let outputFormat: PropertyListSerialization.PropertyListFormat = format == .binary ? .binary : .xml
        let output = try PropertyListSerialization.data(
            fromPropertyList: plist,
            format: outputFormat,
            options: 0
        )
        try output.write(to: url, options: .atomic)
    }

    private func sentinelPlist(appPath: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
          <key>Label</key>
          <string>\(paths.sentinelLabel)</string>
          <key>ProgramArguments</key>
          <array>
            <string>\(executablePath(appPath: appPath))</string>
          </array>
          <key>RunAtLoad</key>
          <true/>
          <key>KeepAlive</key>
          <dict>
            <key>Crashed</key>
            <true/>
          </dict>
          <key>StandardOutPath</key>
          <string>\(paths.sentinelStdoutPath)</string>
          <key>StandardErrorPath</key>
          <string>\(paths.sentinelStderrPath)</string>
          <key>EnvironmentVariables</key>
          <dict>
            <key>CICADA_DAEMON_SOCKET</key>
            <string>\(paths.daemonSocketPath)</string>
            <key>CICADA_NOTIFIER_SOCKET</key>
            <string>\(paths.notifierSocketPath)</string>
            <key>CICADA_SENTINEL_SOCKET</key>
            <string>\(paths.sentinelSocketPath)</string>
          </dict>
        </dict>
        </plist>
        """
    }

    private func cleanupLegacyNotifier() {
        let hasLegacyPlist = fm.fileExists(atPath: paths.legacyNotifierPlistPath)
        let hasLegacyBinary = fm.fileExists(atPath: paths.legacyNotifierBinaryPath)
        guard hasLegacyPlist || hasLegacyBinary else {
            return
        }
        _ = runner.run("/bin/launchctl", args: ["stop", paths.legacyNotifierLabel], timeoutMs: 5_000)
        if hasLegacyPlist {
            _ = runner.run("/bin/launchctl", args: ["unload", paths.legacyNotifierPlistPath], timeoutMs: 5_000)
            _ = try? fm.removeItem(atPath: paths.legacyNotifierPlistPath)
        }
        if hasLegacyBinary {
            _ = try? fm.removeItem(atPath: paths.legacyNotifierBinaryPath)
        }
    }

    private func removeLegacySentinelAppIfNeeded() throws {
        guard paths.legacySentinelAppPath != paths.sentinelAppPath,
              fm.fileExists(atPath: paths.legacySentinelAppPath)
        else {
            return
        }
        try fm.removeItem(atPath: paths.legacySentinelAppPath)
    }

    private func startAgentWithRetry() -> Bool {
        for _ in 0 ..< 10 {
            let startResult = runner.run("/bin/launchctl", args: ["start", paths.sentinelLabel], timeoutMs: 5_000)
            if startResult.code == 0 || isListed() {
                return true
            }
            usleep(100_000)
        }
        return isListed()
    }

    private func isListed() -> Bool {
        let listResult = runner.run("/bin/launchctl", args: ["list"], timeoutMs: 5_000)
        return listResult.code == 0 && listResult.stdout.contains(paths.sentinelLabel)
    }

    private func waitForSentinelSocketsToClose() {
        for _ in 0 ..< waitForNotifierAttempts {
            if !isSocketReady(paths.notifierSocketPath), !isSocketReady(paths.sentinelSocketPath) {
                return
            }
            usleep(waitIntervalMicros)
        }
    }

    private func configuredWaitTimeoutMs(minAttempts: Int? = nil) -> Int {
        let attempts = minAttempts.map { max(waitForNotifierAttempts, $0) } ?? waitForNotifierAttempts
        let totalMicros = UInt64(max(attempts, 0)) * UInt64(waitIntervalMicros)
        return Int(totalMicros / 1_000)
    }

    func waitForSocketReady(path: String, timeoutMs: Int) -> Bool {
        waitForAnySocketReady(paths: [path], timeoutMs: timeoutMs)
    }

    func waitForAnySocketReady(paths targetPaths: [String], timeoutMs: Int) -> Bool {
        guard !targetPaths.isEmpty else { return false }
        if targetPaths.contains(where: { isSocketReady($0) }) {
            return true
        }
        guard timeoutMs > 0 else {
            return false
        }

        let deadlineNanos = DispatchTime.now().uptimeNanoseconds &+ UInt64(timeoutMs) * 1_000_000
        let backoffMs = [5, 10, 25, 50]
        var backoffIndex = 0

        let kq = kqueue()
        defer {
            if kq >= 0 {
                close(kq)
            }
        }

        let uniqueDirs = Array(Set(targetPaths.map { ($0 as NSString).deletingLastPathComponent }))
        var watchedDirs: [String: Int32] = [:]
        defer {
            for fd in watchedDirs.values where fd >= 0 {
                close(fd)
            }
        }

        func attachDirectoryWatchesIfNeeded() {
            guard kq >= 0 else { return }
            for dir in uniqueDirs where watchedDirs[dir] == nil {
                let dirFd = open(dir, O_EVTONLY)
                guard dirFd >= 0 else { continue }
                var change = kevent(
                    ident: UInt(dirFd),
                    filter: Int16(EVFILT_VNODE),
                    flags: UInt16(EV_ADD | EV_ENABLE | EV_CLEAR),
                    fflags: UInt32(NOTE_WRITE | NOTE_RENAME | NOTE_EXTEND),
                    data: 0,
                    udata: nil
                )
                if kevent(kq, &change, 1, nil, 0, nil) == 0 {
                    watchedDirs[dir] = dirFd
                } else {
                    close(dirFd)
                }
            }
        }

        attachDirectoryWatchesIfNeeded()
        // 注册目录监听后立即复查一次，消除先查后监听的竞态窗口。
        if targetPaths.contains(where: { isSocketReady($0) }) {
            return true
        }

        while true {
            let nowNanos = DispatchTime.now().uptimeNanoseconds
            if nowNanos >= deadlineNanos {
                break
            }
            let remainingNanos = deadlineNanos - nowNanos
            let sliceMs = backoffMs[min(backoffIndex, backoffMs.count - 1)]
            let waitNanos = min(remainingNanos, UInt64(sliceMs) * 1_000_000)

            var wokeFromVnodeEvent = false
            if kq >= 0, !watchedDirs.isEmpty {
                var ts = timespec(
                    tv_sec: Int(waitNanos / 1_000_000_000),
                    tv_nsec: Int(waitNanos % 1_000_000_000)
                )
                var event = kevent()
                let nev = kevent(kq, nil, 0, &event, 1, &ts)
                if nev > 0 {
                    wokeFromVnodeEvent = true
                } else if nev < 0, errno != EINTR {
                    usleep(useconds_t(min(waitNanos / 1_000, UInt64(50_000))))
                }
            } else {
                usleep(useconds_t(min(waitNanos / 1_000, UInt64(50_000))))
                attachDirectoryWatchesIfNeeded()
            }

            if targetPaths.contains(where: { isSocketReady($0) }) {
                return true
            }

            if wokeFromVnodeEvent {
                // 处理 bind() 创建文件到 listen() 就绪之间的微秒级窗口。
                let postEventNow = DispatchTime.now().uptimeNanoseconds
                if postEventNow < deadlineNanos {
                    let microGap = min(UInt64(500), (deadlineNanos - postEventNow) / 1_000)
                    if microGap > 0 {
                        usleep(useconds_t(microGap))
                        if targetPaths.contains(where: { isSocketReady($0) }) {
                            return true
                        }
                    }
                }
                backoffIndex = 0
            } else if backoffIndex + 1 < backoffMs.count {
                backoffIndex += 1
            }
        }

        return targetPaths.contains(where: { isSocketReady($0) })
    }

    func isSocketReady(_ path: String, timeoutMs: Int = 100) -> Bool {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }

        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        let flags = fcntl(fd, F_GETFL, 0)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else {
            return false
        }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxPathLength = MemoryLayout.size(ofValue: addr.sun_path)
        guard path.utf8.count < maxPathLength else { return false }

        withUnsafeMutableBytes(of: &addr.sun_path) { buffer in
            buffer.initializeMemory(as: CChar.self, repeating: 0)
            _ = path.withCString { source in
                strncpy(buffer.baseAddress?.assumingMemoryBound(to: CChar.self), source, maxPathLength - 1)
            }
        }

        let connected = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if connected == 0 {
            return true
        }

        guard errno == EINPROGRESS else {
            return false
        }

        let deadlineNanos = DispatchTime.now().uptimeNanoseconds &+ UInt64(max(timeoutMs, 1)) * 1_000_000
        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        while true {
            let nowNanos = DispatchTime.now().uptimeNanoseconds
            if nowNanos >= deadlineNanos {
                return false
            }
            let remainingMs = Int32(max(1, min(Int64((deadlineNanos - nowNanos + 999_999) / 1_000_000), Int64(Int32.max))))
            pfd.revents = 0
            let ready = poll(&pfd, 1, remainingMs)
            if ready < 0 {
                if errno == EINTR { continue }
                return false
            }
            if ready == 0 {
                return false
            }
            if (pfd.revents & Int16(POLLNVAL)) != 0 {
                return false
            }
            var soError: Int32 = 0
            var len = socklen_t(MemoryLayout<Int32>.size)
            guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &soError, &len) == 0 else {
                return false
            }
            return soError == 0
        }
    }
}
