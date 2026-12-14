import CicadaCore
import Foundation

public struct HeadlessTestLogsPage: Equatable, Sendable {
    public let testSessionId: String
    public let state: HeadlessTestRunState
    public let cursor: Int
    public let nextCursor: Int
    public let hasMore: Bool
    public let lines: [String]

    public init(
        testSessionId: String,
        state: HeadlessTestRunState,
        cursor: Int,
        nextCursor: Int,
        hasMore: Bool,
        lines: [String]
    ) {
        self.testSessionId = testSessionId
        self.state = state
        self.cursor = cursor
        self.nextCursor = nextCursor
        self.hasMore = hasMore
        self.lines = lines
    }
}

protocol HeadlessTestRunning: AnyObject, Sendable {
    func start(
        profile: HeadlessTestProfile,
        filter: String?,
        workspacePath: String?,
        profileConfig: LocalTestProfileConfig?
    ) -> Result<HeadlessTestSessionSnapshot, NativeCommandError>

    func status(sessionId: String) -> Result<HeadlessTestSessionSnapshot, NativeCommandError>

    func logs(
        sessionId: String,
        cursor: Int,
        limit: Int
    ) -> Result<HeadlessTestLogsPage, NativeCommandError>

    func cancel(sessionId: String) -> Result<HeadlessTestSessionSnapshot, NativeCommandError>

    func latestSession() -> HeadlessTestSessionSnapshot?
}

extension HeadlessTestRunning {
    func start(
        profile: HeadlessTestProfile,
        filter: String?,
        workspacePath: String?
    ) -> Result<HeadlessTestSessionSnapshot, NativeCommandError> {
        start(profile: profile, filter: filter, workspacePath: workspacePath, profileConfig: nil)
    }
}

protocol HeadlessTestProcessHandle: AnyObject, Sendable {
    func cancel()
}

typealias HeadlessTestExecutor = @Sendable (
    _ executablePath: String,
    _ arguments: [String],
    _ workingDirectory: String,
    _ onLine: @escaping @Sendable (String) -> Void,
    _ onFinish: @escaping @Sendable (Int32, Bool) -> Void
) -> Result<any HeadlessTestProcessHandle, NativeCommandError>

/// 固定白名单配置的异步 Headless Test 运行器。
///
/// 安全约束（见 `docs/architecture-mcp-relay.md`）：
/// - 严禁任意远程 Shell 命令执行；仅接受 `swiftpm` 与 `xcodebuild` 两个受控白名单 profile。
/// - `filter` 仅允许字母/数字/`._/-:`，直接以参数数组传给 `/usr/bin/swift` 或 `/usr/bin/xcodebuild`，不经 Shell 展开。
/// - 异步执行并按 `test_session_id` 提供状态查询、增量日志游标拉取与取消。
final class HeadlessTestRunner: HeadlessTestRunning, @unchecked Sendable {
    private final class SessionRecord {
        let testSessionId: String
        let profile: HeadlessTestProfile
        let filter: String?
        let startedAtMs: Int64
        var finishedAtMs: Int64?
        var state: HeadlessTestRunState
        var exitCode: Int32?
        var lines: [String] = []
        var droppedLineCount: Int = 0
        var handle: (any HeadlessTestProcessHandle)?

        init(
            testSessionId: String,
            profile: HeadlessTestProfile,
            filter: String?,
            startedAtMs: Int64
        ) {
            self.testSessionId = testSessionId
            self.profile = profile
            self.filter = filter
            self.startedAtMs = startedAtMs
            self.state = .running
        }

        var totalLineCount: Int {
            droppedLineCount + lines.count
        }

        func snapshot() -> HeadlessTestSessionSnapshot {
            HeadlessTestSessionSnapshot(
                testSessionId: testSessionId,
                profile: profile,
                state: state,
                startedAtMs: startedAtMs,
                finishedAtMs: finishedAtMs,
                exitCode: exitCode,
                totalLogLines: totalLineCount,
                filter: filter
            )
        }
    }

    private let lock = NSLock()
    private var sessions: [String: SessionRecord] = [:]
    private let maxBufferedLines: Int
    private let defaultWorkspaceProvider: @Sendable () -> String
    private let executor: HeadlessTestExecutor

    init(
        maxBufferedLines: Int = 4000,
        defaultWorkspaceProvider: @escaping @Sendable () -> String = { HeadlessTestRunner.resolveDefaultWorkspace() },
        executor: @escaping HeadlessTestExecutor = { executablePath, arguments, workingDirectory, onLine, onFinish in
            HeadlessTestRunner.defaultProcessExecutor(
                executablePath: executablePath,
                arguments: arguments,
                workingDirectory: workingDirectory,
                onLine: onLine,
                onFinish: onFinish
            )
        }
    ) {
        self.maxBufferedLines = max(100, maxBufferedLines)
        self.defaultWorkspaceProvider = defaultWorkspaceProvider
        self.executor = executor
    }

    func start(
        profile: HeadlessTestProfile,
        filter: String? = nil,
        workspacePath: String? = nil,
        profileConfig: LocalTestProfileConfig? = nil
    ) -> Result<HeadlessTestSessionSnapshot, NativeCommandError> {
        let normalizedFilter: String?
        if let rawFilter = filter?.trimmingCharacters(in: .whitespacesAndNewlines), !rawFilter.isEmpty {
            guard Self.isValidFilter(rawFilter) else {
                return .failure(.message("filter 包含非法字符，仅允许字母、数字与 . _ / - :"))
            }
            normalizedFilter = rawFilter
        } else {
            normalizedFilter = nil
        }

        let resolvedWorkspace = (workspacePath?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
            $0.isEmpty ? nil : $0
        } ?? (profileConfig?.workspacePath?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
            $0.isEmpty ? nil : $0
        } ?? defaultWorkspaceProvider()

        let spec = Self.commandSpec(
            profile: profile,
            filter: normalizedFilter,
            workspacePath: resolvedWorkspace,
            profileConfig: profileConfig
        )
        if let validationError = Self.validateSpecTarget(profile: profile, workspacePath: resolvedWorkspace, arguments: spec.arguments) {
            return .failure(.message(validationError))
        }
        let sessionId = "tst_\(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(10).lowercased())"
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)

        let record = SessionRecord(
            testSessionId: sessionId,
            profile: profile,
            filter: normalizedFilter,
            startedAtMs: nowMs
        )

        lock.lock()
        sessions[sessionId] = record
        lock.unlock()

        let launchResult = executor(
            spec.executablePath,
            spec.arguments,
            resolvedWorkspace,
            { [weak self] line in
                self?.appendLine(sessionId: sessionId, line: line)
            },
            { [weak self] exitCode, wasCancelled in
                self?.completeSession(sessionId: sessionId, exitCode: exitCode, wasCancelled: wasCancelled)
            }
        )

        switch launchResult {
        case let .success(handle):
            lock.lock()
            record.handle = handle
            let snapshot = record.snapshot()
            lock.unlock()
            return .success(snapshot)
        case let .failure(error):
            lock.lock()
            record.state = .failed
            record.finishedAtMs = Int64(Date().timeIntervalSince1970 * 1000)
            record.lines.append("[error] \(error.message)")
            lock.unlock()
            return .failure(error)
        }
    }

    func status(sessionId: String) -> Result<HeadlessTestSessionSnapshot, NativeCommandError> {
        lock.lock()
        defer { lock.unlock() }
        guard let record = sessions[sessionId] else {
            return .failure(.message("未找到测试会话: \(sessionId)"))
        }
        return .success(record.snapshot())
    }

    func logs(
        sessionId: String,
        cursor: Int = 0,
        limit: Int = 80
    ) -> Result<HeadlessTestLogsPage, NativeCommandError> {
        lock.lock()
        defer { lock.unlock() }
        guard let record = sessions[sessionId] else {
            return .failure(.message("未找到测试会话: \(sessionId)"))
        }

        let safeLimit = min(max(1, limit), 500)
        let total = record.totalLineCount
        let effectiveCursor = max(cursor, record.droppedLineCount)
        let startIndex = max(0, effectiveCursor - record.droppedLineCount)
        let endIndex = min(record.lines.count, startIndex + safeLimit)
        let slice = startIndex < endIndex ? Array(record.lines[startIndex ..< endIndex]) : []
        let nextCursor = record.droppedLineCount + endIndex
        let hasMore = nextCursor < total

        return .success(
            HeadlessTestLogsPage(
                testSessionId: sessionId,
                state: record.state,
                cursor: effectiveCursor,
                nextCursor: nextCursor,
                hasMore: hasMore,
                lines: slice
            )
        )
    }

    func cancel(sessionId: String) -> Result<HeadlessTestSessionSnapshot, NativeCommandError> {
        let handleToCancel: (any HeadlessTestProcessHandle)?
        let snapshot: HeadlessTestSessionSnapshot

        lock.lock()
        guard let record = sessions[sessionId] else {
            lock.unlock()
            return .failure(.message("未找到测试会话: \(sessionId)"))
        }
        if record.state == .running || record.state == .queued {
            record.state = .cancelled
            record.finishedAtMs = Int64(Date().timeIntervalSince1970 * 1000)
            handleToCancel = record.handle
        } else {
            handleToCancel = nil
        }
        snapshot = record.snapshot()
        lock.unlock()

        handleToCancel?.cancel()
        return .success(snapshot)
    }

    func latestSession() -> HeadlessTestSessionSnapshot? {
        lock.lock()
        defer { lock.unlock() }
        return sessions.values
            .sorted { $0.startedAtMs > $1.startedAtMs }
            .first?
            .snapshot()
    }

    private func appendLine(sessionId: String, line: String) {
        lock.lock()
        defer { lock.unlock() }
        guard let record = sessions[sessionId] else { return }
        record.lines.append(line)
        if record.lines.count > maxBufferedLines {
            let overflow = record.lines.count - maxBufferedLines
            record.lines.removeFirst(overflow)
            record.droppedLineCount += overflow
        }
    }

    private func completeSession(sessionId: String, exitCode: Int32, wasCancelled: Bool) {
        lock.lock()
        defer { lock.unlock() }
        guard let record = sessions[sessionId] else { return }
        record.exitCode = exitCode
        if record.finishedAtMs == nil {
            record.finishedAtMs = Int64(Date().timeIntervalSince1970 * 1000)
        }
        if record.state != .cancelled {
            if wasCancelled {
                record.state = .cancelled
            } else {
                record.state = exitCode == 0 ? .passed : .failed
            }
        }
        record.handle = nil
    }

    public static func resolveDefaultWorkspace(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        currentDirectory: String = FileManager.default.currentDirectoryPath
    ) -> String {
        if let configured = environment["CICADA_WORKSPACE"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !configured.isEmpty,
           FileManager.default.fileExists(atPath: configured)
        {
            return configured
        }
        return currentDirectory
    }

    public static func isValidFilter(_ filter: String) -> Bool {
        guard !filter.isEmpty, filter.count <= 160 else { return false }
        return filter.range(of: #"^[A-Za-z0-9_./:-]+$"#, options: .regularExpression) != nil
    }

    public static func commandSpec(
        profile: HeadlessTestProfile,
        filter: String?,
        workspacePath: String,
        profileConfig: LocalTestProfileConfig? = nil
    ) -> (executablePath: String, arguments: [String]) {
        let fm = FileManager.default
        switch profile {
        case .swiftpm:
            let packagePath: String
            let rootManifest = (workspacePath as NSString).appendingPathComponent("Package.swift")
            if fm.fileExists(atPath: rootManifest) {
                packagePath = workspacePath
            } else {
                let subpath = (profileConfig?.packageSubpath?.trimmingCharacters(in: .whitespacesAndNewlines))
                    .flatMap { $0.isEmpty ? nil : $0 } ?? "apps/agent/swift"
                packagePath = subpath == "." ? workspacePath : (workspacePath as NSString).appendingPathComponent(subpath)
            }
            var args = ["test", "--package-path", packagePath]
            if let filter {
                args.append(contentsOf: ["--filter", filter])
            }
            return ("/usr/bin/swift", args)
        case .xcodebuild:
            let projectSubpath = (profileConfig?.projectSubpath?.trimmingCharacters(in: .whitespacesAndNewlines))
                .flatMap { $0.isEmpty ? nil : $0 } ?? "apps/agent/native/sentinel-app/Sentry.xcodeproj"
            let configuredProjectPath = (workspacePath as NSString).appendingPathComponent(projectSubpath)
            let projectPath: String
            if fm.fileExists(atPath: configuredProjectPath) {
                projectPath = configuredProjectPath
            } else if let rootProj = (try? fm.contentsOfDirectory(atPath: workspacePath))?.first(where: { $0.hasSuffix(".xcodeproj") }) {
                projectPath = (workspacePath as NSString).appendingPathComponent(rootProj)
            } else {
                projectPath = configuredProjectPath
            }
            let scheme = (profileConfig?.scheme?.trimmingCharacters(in: .whitespacesAndNewlines))
                .flatMap { $0.isEmpty ? nil : $0 } ?? "Sentry"
            let destination = (profileConfig?.destination?.trimmingCharacters(in: .whitespacesAndNewlines))
                .flatMap { $0.isEmpty ? nil : $0 } ?? "platform=macOS"
            var args = [
                "test",
                "-project", projectPath,
                "-scheme", scheme,
                "-destination", destination,
            ]
            if let filter {
                args.append("-only-testing:\(filter)")
            }
            return ("/usr/bin/xcodebuild", args)
        }
    }

    static func validateSpecTarget(profile: HeadlessTestProfile, workspacePath: String, arguments: [String]) -> String? {
        let fm = FileManager.default
        // 仅在实际文件校验场景且工作目录为真实路径时做前置提示（若单测注入自定义 executor 指向虚拟路径则放行）
        guard fm.fileExists(atPath: workspacePath) else { return nil }
        switch profile {
        case .swiftpm:
            if let idx = arguments.firstIndex(of: "--package-path"), idx + 1 < arguments.count {
                let pkgPath = arguments[idx + 1]
                let manifest = (pkgPath as NSString).appendingPathComponent("Package.swift")
                if !fm.fileExists(atPath: manifest) {
                    return "未找到 Package.swift（\(pkgPath)），请在 Mac 控制中心底栏选择包含 Swift Package 的仓库目录"
                }
            }
        case .xcodebuild:
            if let idx = arguments.firstIndex(of: "-project"), idx + 1 < arguments.count {
                let projPath = arguments[idx + 1]
                if !fm.fileExists(atPath: projPath) {
                    return "未找到 Xcode 工程（\(projPath)），请在 Mac 控制中心底栏选择目标工程目录"
                }
            }
        }
        return nil
    }

    private final class FoundationProcessHandle: HeadlessTestProcessHandle, @unchecked Sendable {
        private let lock = NSLock()
        private let process: Process
        private var cancelled = false

        init(process: Process) {
            self.process = process
        }

        var isCancelled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return cancelled
        }

        func cancel() {
            lock.lock()
            cancelled = true
            let running = process.isRunning
            lock.unlock()
            if running {
                process.terminate()
            }
        }
    }

    static func defaultProcessExecutor(
        executablePath: String,
        arguments: [String],
        workingDirectory: String,
        onLine: @escaping @Sendable (String) -> Void,
        onFinish: @escaping @Sendable (Int32, Bool) -> Void
    ) -> Result<any HeadlessTestProcessHandle, NativeCommandError> {
        guard FileManager.default.isExecutableFile(atPath: executablePath) else {
            return .failure(.message("测试工具不可执行: \(executablePath)"))
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        process.currentDirectoryURL = URL(fileURLWithPath: workingDirectory)

        var env = ProcessInfo.processInfo.environment
        let defaultPath = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        if let existingPath = env["PATH"], !existingPath.isEmpty {
            if !existingPath.contains("/opt/homebrew/bin") {
                env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:\(existingPath)"
            }
        } else {
            env["PATH"] = defaultPath
        }
        if env["DEVELOPER_DIR"] == nil, FileManager.default.fileExists(atPath: "/Applications/Xcode.app/Contents/Developer") {
            env["DEVELOPER_DIR"] = "/Applications/Xcode.app/Contents/Developer"
        }
        process.environment = env

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        let handle = FoundationProcessHandle(process: process)
        let lineQueue = DispatchQueue(label: "com.cicada.headless-test.lines")
        final class LineBuffer: @unchecked Sendable {
            var pending = ""
        }
        let buffer = LineBuffer()

        pipe.fileHandleForReading.readabilityHandler = { fileHandle in
            let data = fileHandle.availableData
            guard !data.isEmpty else { return }
            let chunk = String(decoding: data, as: UTF8.self)
            lineQueue.sync {
                buffer.pending.append(chunk)
                while let range = buffer.pending.range(of: "\n") {
                    let line = String(buffer.pending[..<range.lowerBound]).trimmingCharacters(in: .newlines)
                    buffer.pending.removeSubrange(..<range.upperBound)
                    if !line.isEmpty {
                        onLine(line)
                    }
                }
            }
        }

        process.terminationHandler = { terminated in
            pipe.fileHandleForReading.readabilityHandler = nil
            let remainingData = pipe.fileHandleForReading.readDataToEndOfFile()
            lineQueue.sync {
                if !remainingData.isEmpty {
                    buffer.pending.append(String(decoding: remainingData, as: UTF8.self))
                }
                let tail = buffer.pending.trimmingCharacters(in: .whitespacesAndNewlines)
                if !tail.isEmpty {
                    for line in tail.split(separator: "\n") {
                        onLine(String(line))
                    }
                }
                buffer.pending = ""
            }
            onFinish(terminated.terminationStatus, handle.isCancelled)
        }

        do {
            try process.run()
            return .success(handle)
        } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            return .failure(.message("启动测试进程失败: \(error.localizedDescription)"))
        }
    }
}
