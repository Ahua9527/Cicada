import Foundation

public enum Logger {
    private static let sensitiveKeyFragments: [String] = [
        "authorization",
        "api_key",
        "apikey",
        "admin_token",
        "admintoken",
        "secret",
        "password",
        "enrollment",
        "nonce",
        "signature",
        "private_key",
        "privatekey",
        "tokenhash",
        "token_hash",
        "shortcuttoken",
        "shortcut_token",
        "granttoken",
        "grant_token",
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
        fputs(formatLine(level: "ERROR", scope: scope, message: message, data: data) + "\n", stderr)
    }

    private static func printLine(level: String, scope: String, message: String, data: [String: String]) {
        print(formatLine(level: level, scope: scope, message: message, data: data))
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
            pattern: #"cicada_sc_(?![A-Za-z0-9_-]*\.\.\.)[A-Za-z0-9_-]+"#,
            with: "cicada_sc_[REDACTED]"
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
