import Darwin
import Foundation

public enum Logger {
    private static let fileLock = NSLock()
    private static var logFilePath: String?
    private static var maxLogFileBytes: Int = 2 * 1024 * 1024
    private static var logFd: Int32 = -1
    private static var logFileInode: UInt64 = 0
    private static var logFileDev: Int32 = 0
    private static var writtenBytes: Int = 0
    private static var writesSinceStatCheck: Int = 0
    private static let statCheckInterval = 64

    /// 启用守护进程有界文件日志落盘（解决 DMG / SMAppService 启动时 stdout/stderr 重定向到 /dev/null 导致无诊断日志的问题）。
    public static func enableFileLogging(at path: String, maxBytes: Int = 2 * 1024 * 1024) {
        fileLock.lock()
        closeLogFdLocked()
        logFilePath = path
        maxLogFileBytes = max(64 * 1024, maxBytes)
        fileLock.unlock()
    }

    public static func disableFileLogging() {
        fileLock.lock()
        closeLogFdLocked()
        logFilePath = nil
        fileLock.unlock()
    }

    private static let bearerNeedle: [UInt8] = Array("Bearer".utf8)
    private static let tokenNeedle: [UInt8] = Array("cicada_tk_".utf8)
    private static let enrollNeedle: [UInt8] = Array("cicada_enroll_".utf8)
    private static let relayNeedle: [UInt8] = Array("/relay/".utf8)

    private static let bearerRegex = try! NSRegularExpression(pattern: #"Bearer\s+[A-Za-z0-9._~+/=-]+"#, options: [])
    private static let tokenRegex = try! NSRegularExpression(pattern: #"cicada_tk_(?![A-Za-z0-9_-]*\.\.\.)[A-Za-z0-9_-]+"#, options: [])
    private static let enrollRegex = try! NSRegularExpression(pattern: #"cicada_enroll_[A-Za-z0-9._-]+"#, options: [])
    private static let relayRegex = try! NSRegularExpression(pattern: #"/relay/(?!:liveSession\b)[^\s/?#]+"#, options: [])

    private static let sensitiveKeyFragmentBytes: [[UInt8]] = [
        "authorization",
        "api_key",
        "apikey",
        "admin_token",
        "admintoken",
        "secret",
        "password",
        "enrollment",
        "x-agent-pairing",
        "nonce",
        "signature",
        "private_key",
        "privatekey",
        "tokenhash",
        "token_hash",
        "granttoken",
        "grant_token",
        "clienttoken",
        "client_token",
        "accesstoken",
        "access_token",
        "refreshtoken",
        "refresh_token",
        "ciphertext",
        "payload",
    ].map { Array($0.utf8) }

    private static let safeKeyAllowlist: Set<String> = [
        "tokenpreview",
        "token_preview",
        "grantpreview",
        "grant_preview",
    ]

    public static func info(_ scope: String, _ message: String, data: [String: String] = [:]) {
        printLine(level: "INFO", scope: scope, message: message, data: data)
    }

    public static func warn(_ scope: String, _ message: String, data: [String: String] = [:]) {
        printLine(level: "WARN", scope: scope, message: message, data: data)
    }

    public static func error(_ scope: String, _ message: String, data: [String: String] = [:]) {
        var line = formatLine(level: "ERROR", scope: scope, message: message, data: data)
        line.append("\n")
        writeStream(line, to: stderr)
        appendLineWithNewlineIfEnabled(line)
    }

    private static func printLine(level: String, scope: String, message: String, data: [String: String]) {
        var line = formatLine(level: level, scope: scope, message: message, data: data)
        line.append("\n")
        writeStream(line, to: stdout)
        appendLineWithNewlineIfEnabled(line)
    }

    private static func writeStream(_ lineWithNewline: String, to stream: UnsafeMutablePointer<FILE>) {
        var copy = lineWithNewline
        copy.withUTF8 { buf in
            guard let base = buf.baseAddress, buf.count > 0 else { return }
            _ = fwrite(base, 1, buf.count, stream)
        }
    }

    private static func closeLogFdLocked() {
        if logFd >= 0 {
            close(logFd)
            logFd = -1
        }
        logFileInode = 0
        logFileDev = 0
        writtenBytes = 0
        writesSinceStatCheck = 0
    }

    private static func openLogFdLocked(path: String) -> Bool {
        let flags = O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC
        var fd = path.withCString { open($0, flags, mode_t(0o600)) }
        if fd < 0 && errno == ENOENT {
            let dir = (path as NSString).deletingLastPathComponent
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            fd = path.withCString { open($0, flags, mode_t(0o600)) }
        }
        guard fd >= 0 else { return false }
        var st = stat()
        if fstat(fd, &st) == 0 {
            writtenBytes = Int(st.st_size)
            logFileInode = st.st_ino
            logFileDev = st.st_dev
        } else {
            writtenBytes = 0
            logFileInode = 0
            logFileDev = 0
        }
        logFd = fd
        writesSinceStatCheck = 0
        return true
    }

    private static func appendLineWithNewlineIfEnabled(_ lineWithNewline: String) {
        fileLock.lock()
        defer { fileLock.unlock() }
        guard let path = logFilePath else { return }

        if logFd >= 0 {
            writesSinceStatCheck += 1
            if writesSinceStatCheck >= statCheckInterval {
                writesSinceStatCheck = 0
                var st = stat()
                let rc = path.withCString { stat($0, &st) }
                if rc != 0 || st.st_ino != logFileInode || st.st_dev != logFileDev {
                    closeLogFdLocked()
                }
            }
        }

        if logFd < 0 {
            guard openLogFdLocked(path: path) else { return }
        }

        if writtenBytes >= maxLogFileBytes {
            closeLogFdLocked()
            let backupPath = path + ".1"
            _ = backupPath.withCString { unlink($0) }
            _ = path.withCString { src in
                backupPath.withCString { dst in
                    rename(src, dst)
                }
            }
            guard openLogFdLocked(path: path) else { return }
        }

        var copy = lineWithNewline
        let fd = logFd
        let written = copy.withUTF8 { buf -> Int in
            guard let base = buf.baseAddress, buf.count > 0 else { return 0 }
            var total = 0
            while total < buf.count {
                let n = Darwin.write(fd, base.advanced(by: total), buf.count - total)
                if n > 0 {
                    total += n
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    break
                }
            }
            return total
        }
        if written > 0 {
            writtenBytes += written
        }
    }

    @inline(__always)
    private static func containsUTF8(_ hay: UnsafeBufferPointer<UInt8>, _ needle: [UInt8]) -> Bool {
        guard hay.count >= needle.count, let base = hay.baseAddress else { return false }
        return needle.withUnsafeBytes { nbuf in
            memmem(base, hay.count, nbuf.baseAddress, nbuf.count) != nil
        }
    }

    public static func redactValue(_ value: String) -> String {
        guard !value.isEmpty else { return value }
        var copy = value
        let matches: (bearer: Bool, token: Bool, enroll: Bool, relay: Bool) = copy.withUTF8 { buf in
            (
                containsUTF8(buf, bearerNeedle),
                containsUTF8(buf, tokenNeedle),
                containsUTF8(buf, enrollNeedle),
                containsUTF8(buf, relayNeedle)
            )
        }
        if !matches.bearer && !matches.token && !matches.enroll && !matches.relay {
            return value
        }
        var result = value
        if matches.bearer {
            result = replacingRegex(in: result, regex: bearerRegex, with: "Bearer [REDACTED]")
        }
        if matches.token {
            result = replacingRegex(in: result, regex: tokenRegex, with: "cicada_tk_[REDACTED]")
        }
        if matches.enroll {
            result = replacingRegex(in: result, regex: enrollRegex, with: "cicada_enroll_[REDACTED]")
        }
        if matches.relay {
            result = replacingRegex(in: result, regex: relayRegex, with: "/relay/:liveSession")
        }
        return result
    }

    public static func redactField(key: String, value: String) -> String {
        let lowerKey = key.lowercased()
        if safeKeyAllowlist.contains(lowerKey) {
            return redactValue(value)
        }
        if lowerKey == "token" {
            return "[REDACTED]"
        }
        var copy = lowerKey
        let isSensitive = copy.withUTF8 { buf in
            for fragment in sensitiveKeyFragmentBytes {
                if containsUTF8(buf, fragment) {
                    return true
                }
            }
            return false
        }
        if isSensitive {
            return "[REDACTED]"
        }
        return redactValue(value)
    }

    static func formatLine(level: String, scope: String, message: String, data: [String: String]) -> String {
        let timestamp = fastISO8601Timestamp()
        let safeMessage = redactValue(message)
        if data.isEmpty {
            return "[\(timestamp)] [\(level)] [\(scope)] \(safeMessage)"
        }
        var line = "[\(timestamp)] [\(level)] [\(scope)] \(safeMessage)"
        let sortedEntries = data.sorted { $0.key < $1.key }
        for (key, value) in sortedEntries {
            line.append(" ")
            line.append(key)
            line.append("=")
            line.append(redactField(key: key, value: value))
        }
        return line
    }

    static func fastISO8601Timestamp(epochSeconds: time_t? = nil) -> String {
        var now = epochSeconds ?? time(nil)
        var utc = tm()
        gmtime_r(&now, &utc)
        let year = max(0, min(9999, Int(utc.tm_year) + 1900))
        let month = Int(utc.tm_mon) + 1
        let day = Int(utc.tm_mday)
        let hour = Int(utc.tm_hour)
        let minute = Int(utc.tm_min)
        let second = min(59, max(0, Int(utc.tm_sec)))
        let zero: UInt8 = 48
        return String(unsafeUninitializedCapacity: 20) { out in
            out[0] = zero + UInt8((year / 1000) % 10)
            out[1] = zero + UInt8((year / 100) % 10)
            out[2] = zero + UInt8((year / 10) % 10)
            out[3] = zero + UInt8(year % 10)
            out[4] = 45 // '-'
            out[5] = zero + UInt8(month / 10)
            out[6] = zero + UInt8(month % 10)
            out[7] = 45 // '-'
            out[8] = zero + UInt8(day / 10)
            out[9] = zero + UInt8(day % 10)
            out[10] = 84 // 'T'
            out[11] = zero + UInt8(hour / 10)
            out[12] = zero + UInt8(hour % 10)
            out[13] = 58 // ':'
            out[14] = zero + UInt8(minute / 10)
            out[15] = zero + UInt8(minute % 10)
            out[16] = 58 // ':'
            out[17] = zero + UInt8(second / 10)
            out[18] = zero + UInt8(second % 10)
            out[19] = 90 // 'Z'
            return 20
        }
    }

    private static func replacingRegex(in text: String, regex: NSRegularExpression, with replacement: String) -> String {
        let range = NSRange(text.startIndex ..< text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: replacement)
    }
}
