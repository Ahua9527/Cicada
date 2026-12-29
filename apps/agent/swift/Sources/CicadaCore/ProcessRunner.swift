import Darwin
import Foundation

public struct ProcessResult {
    public let stdout: String
    public let stderr: String
    public let code: Int32

    public init(stdout: String, stderr: String, code: Int32) {
        self.stdout = stdout
        self.stderr = stderr
        self.code = code
    }
}

public protocol ProcessRunning {
    func run(_ command: String, args: [String], timeoutMs: Int) -> ProcessResult
}

private final class PipeDataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func set(_ value: Data) {
        lock.lock()
        data = value
        lock.unlock()
    }

    func get() -> Data {
        lock.lock()
        let copy = data
        lock.unlock()
        return copy
    }
}

public final class ProcessRunner {
    public init() {}

    public func run(_ command: String, args: [String] = [], timeoutMs: Int = 10_000) -> ProcessResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: command)
        process.arguments = args

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        // 使用 terminationHandler 依托 kqueue NOTE_EXIT 唤醒，规避 waitUntilExit() 的 ~70ms RunLoop 轮询下限。
        let exitSemaphore = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in
            exitSemaphore.signal()
        }

        do {
            try process.run()
        } catch {
            process.terminationHandler = nil
            try? outPipe.fileHandleForReading.close()
            try? outPipe.fileHandleForWriting.close()
            try? errPipe.fileHandleForReading.close()
            try? errPipe.fileHandleForWriting.close()
            return ProcessResult(stdout: "", stderr: "命令执行失败: \(error)", code: 127)
        }

        // 在子进程运行期间并发排空 stdout/stderr 管道，避免输出超过 64 KiB 管道缓冲时写阻塞死锁。
        let outBox = PipeDataBox()
        let errBox = PipeDataBox()
        let readGroup = DispatchGroup()
        let outHandle = outPipe.fileHandleForReading
        let errHandle = errPipe.fileHandleForReading

        readGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            let data = (try? outHandle.readToEnd()) ?? Data()
            try? outHandle.close()
            outBox.set(data)
            readGroup.leave()
        }

        readGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            let data = (try? errHandle.readToEnd()) ?? Data()
            try? errHandle.close()
            errBox.set(data)
            readGroup.leave()
        }

        let timeout = DispatchTime.now() + .milliseconds(max(1, timeoutMs))
        if exitSemaphore.wait(timeout: timeout) == .timedOut {
            process.terminate()
            if exitSemaphore.wait(timeout: .now() + .milliseconds(50)) == .timedOut, process.isRunning {
                _ = kill(process.processIdentifier, SIGKILL)
                _ = exitSemaphore.wait(timeout: .now() + .milliseconds(50))
            }
            _ = readGroup.wait(timeout: .now() + .milliseconds(100))
            return ProcessResult(stdout: "", stderr: "命令执行超时 (\(timeoutMs)ms)", code: 124)
        }

        _ = readGroup.wait(timeout: .now() + .seconds(2))
        let stdout = String(data: outBox.get(), encoding: .utf8) ?? ""
        let stderr = String(data: errBox.get(), encoding: .utf8) ?? ""
        return ProcessResult(
            stdout: stdout.trimmingCharacters(in: .whitespacesAndNewlines),
            stderr: stderr.trimmingCharacters(in: .whitespacesAndNewlines),
            code: process.terminationStatus
        )
    }

    public func runDetached(_ command: String, args: [String] = []) -> Result<Int32, CicadaError> {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: command)
        process.arguments = args
        process.standardInput = nil
        process.standardOutput = nil
        process.standardError = nil

        do {
            try process.run()
            return .success(process.processIdentifier)
        } catch {
            return .failure(.command("后台命令启动失败: \(error.localizedDescription)"))
        }
    }

    public func commandExists(_ name: String) -> Bool {
        guard !name.isEmpty else { return false }
        if name.contains("/") {
            return Self.isExecutableRegularFile(name)
        }
        let pathEnv: String
        if let rawPath = getenv("PATH") {
            pathEnv = String(cString: rawPath)
        } else {
            pathEnv = "/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        }
        for rawDir in pathEnv.split(separator: ":", omittingEmptySubsequences: false) {
            let dir = rawDir.isEmpty ? "." : String(rawDir)
            let candidate = dir.hasSuffix("/") ? "\(dir)\(name)" : "\(dir)/\(name)"
            if Self.isExecutableRegularFile(candidate) {
                return true
            }
        }
        return false
    }

    public func isProcessRunning(_ processName: String) -> Bool {
        guard !processName.isEmpty else { return false }
        let estimated = proc_listallpids(nil, 0)
        guard estimated > 0 else { return false }
        var pids = [pid_t](repeating: 0, count: Int(estimated) + 64)
        let returnedCount = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        guard returnedCount > 0 else { return false }
        let count = min(Int(returnedCount), pids.count)
        let targetLen = processName.utf8.count

        return processName.withCString { targetCStr in
            var nameBuf = [CChar](repeating: 0, count: 256)
            var pathBuf: [CChar]?
            for i in 0 ..< count {
                let pid = pids[i]
                guard pid > 0 else { continue }
                let len = proc_name(pid, &nameBuf, UInt32(nameBuf.count))
                guard len > 0 else { continue }
                if strcmp(nameBuf, targetCStr) == 0 {
                    return true
                }
                if targetLen > Int(len), strncmp(nameBuf, targetCStr, Int(len)) == 0 {
                    if pathBuf == nil {
                        pathBuf = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
                    }
                    let pathLen = pathBuf!.withUnsafeMutableBufferPointer { buf in
                        proc_pidpath(pid, buf.baseAddress, UInt32(buf.count))
                    }
                    if pathLen > 0 {
                        let matched = pathBuf!.withUnsafeBufferPointer { buf -> Bool in
                            guard let base = buf.baseAddress else { return false }
                            if let slash = strrchr(base, Int32(UInt8(ascii: "/"))) {
                                return strcmp(slash.advanced(by: 1), targetCStr) == 0
                            }
                            return strcmp(base, targetCStr) == 0
                        }
                        if matched {
                            return true
                        }
                    }
                }
            }
            return false
        }
    }

    private static func isExecutableRegularFile(_ path: String) -> Bool {
        path.withCString { cPath in
            guard access(cPath, X_OK) == 0 else { return false }
            var st = stat()
            guard stat(cPath, &st) == 0 else { return false }
            return (st.st_mode & S_IFMT) == S_IFREG
        }
    }
}

extension ProcessRunner: ProcessRunning {}
