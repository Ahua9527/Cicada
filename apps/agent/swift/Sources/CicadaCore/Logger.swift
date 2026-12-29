import Foundation

public enum Logger {
    private static let fileLock = NSLock()
    private static var logFilePath: String?
    private static var maxLogFileBytes: Int = 2 * 1024 * 1024

    /// 启用守护进程有界文件日志落盘（解决 DMG / SMAppService 启动时 stdout/stderr 重定向到 /dev/null 导致无诊断日志的问题）。
    public static func enableFileLogging(at path: String, maxBytes: Int = 2 * 1024 * 1024) {
        fileLock.lock()
        logFilePath = path
        maxLogFileBytes = max(64 * 1024, maxBytes)
        fileLock.unlock()
    }

    public static func disableFileLogging() {
        fileLock.lock()
        logFilePath = nil
        fileLock.unlock()
    }
    private static let sensitiveKeyFragments: [String] = [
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
    ]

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
        let line = formatLine(level: "ERROR", scope: scope, message: message, data: data)
        fputs(line + "\n", stderr)
        appendToLogFileIfEnabled(line)
    }

    private static func printLine(level: String, scope: String, message: String, data: [String: String]) {
        let line = formatLine(level: level, scope: scope, message: message, data: data)
        print(line)
        appendToLogFileIfEnabled(line)
    }

    private static func appendToLogFileIfEnabled(_ line: String) {
        fileLock.lock()
        defer { fileLock.unlock() }
        guard let path = logFilePath else { return }
        let fm = FileManager.default
        let dir = (path as NSString).deletingLastPathComponent
        if !fm.fileExists(atPath: dir) {
            try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        }
        if let attrs = try? fm.attributesOfItem(atPath: path),
           let size = attrs[.size] as? NSNumber,
           size.intValue >= maxLogFileBytes
        {
            let backupPath = path + ".1"
            try? fm.removeItem(atPath: backupPath)
            try? fm.moveItem(atPath: path, toPath: backupPath)
        }
        let payload = Data((line + "\n").utf8)
        if !fm.fileExists(atPath: path) {
            fm.createFile(atPath: path, contents: payload, attributes: [.posixPermissions: 0o600])
            return
        }
        if let handle = FileHandle(forWritingAtPath: path) {
            defer { try? handle.close() }
            handle.seekToEndOfFile()
            try? handle.write(contentsOf: payload)
        }
    }

    public static func redactValue(_ value: String) -> String {
        var result = value
        result = replacingRegex(
            in: result,
            pattern: #"Bearer\s+[A-Za-z0-9._~+/=-]+"#,
            with: "Bearer [REDACTED]"
        )
        result = replacingRegex(
            in: result,
            pattern: #"cicada_tk_(?![A-Za-z0-9_-]*\.\.\.)[A-Za-z0-9_-]+"#,
            with: "cicada_tk_[REDACTED]"
        )
        result = replacingRegex(
            in: result,
            pattern: #"cicada_enroll_[A-Za-z0-9._-]+"#,
            with: "cicada_enroll_[REDACTED]"
        )
        result = replacingRegex(
            in: result,
            pattern: #"/relay/(?!:liveSession\b)[^\s/?#]+"#,
            with: "/relay/:liveSession"
        )
        return result
    }

    public static func redactField(key: String, value: String) -> String {
        let lowerKey = key.lowercased()
        if safeKeyAllowlist.contains(lowerKey) {
            return redactValue(value)
        }
        if lowerKey == "token" || sensitiveKeyFragments.contains(where: { lowerKey.contains($0) }) {
            return "[REDACTED]"
        }
        return redactValue(value)
    }

    static func formatLine(level: String, scope: String, message: String, data: [String: String]) -> String {
        let formatter = ISO8601DateFormatter()
        let timestamp = formatter.string(from: Date())
        let safeMessage = redactValue(message)
        if data.isEmpty {
            return "[\(timestamp)] [\(level)] [\(scope)] \(safeMessage)"
        }
        let payload = data
            .map { "\($0.key)=\(redactField(key: $0.key, value: $0.value))" }
            .sorted()
            .joined(separator: " ")
        return "[\(timestamp)] [\(level)] [\(scope)] \(safeMessage) \(payload)"
    }

    private static func replacingRegex(in text: String, pattern: String, with replacement: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return text
        }
        let range = NSRange(text.startIndex ..< text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: replacement)
    }
}
