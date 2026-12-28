import Foundation
import CicadaCore

enum CLICommandRoute: Equatable {
    case setup([String])
    case start
    case stop
    case restart
    case status([String])
    case grant([String])
    case run([String])
    case advanced([String])
    case help
    case unknown(String)
}

enum CLICommandRouter {
    static func route(arguments: [String]) -> CLICommandRoute {
        guard let command = arguments.first else {
            return .help
        }

        let remaining = Array(arguments.dropFirst())
        switch command {
        case "setup": return .setup(remaining)
        case "start": return .start
        case "stop": return .stop
        case "restart": return .restart
        case "status": return .status(remaining)
        case "grant": return .grant(remaining)
        case "run": return .run(remaining)
        case "advanced": return .advanced(remaining)
        case "--help", "-h", "help": return .help
        default: return .unknown(command)
        }
    }
}

struct GrantCreateArguments: Equatable {
    let name: String
    let commands: [String]
    let ttlMs: Int64
    let existingToken: String?

    init(name: String, commands: [String], ttlMs: Int64, existingToken: String? = nil) {
        self.name = name
        self.commands = commands
        self.ttlMs = ttlMs
        self.existingToken = existingToken
    }
}

enum CLIArgumentParser {
    static func grantCreate(_ arguments: [String]) throws -> GrantCreateArguments {
        var name = "Client"
        var commands = ["ping", "status"]
        var ttl: String?
        var existingToken: String?
        var index = 0

        while index < arguments.count {
            switch arguments[index] {
            case "--name":
                guard index + 1 < arguments.count else {
                    throw CLIArgumentError.message("--name 需要值")
                }
                name = arguments[index + 1]
                index += 2
            case "--commands":
                guard index + 1 < arguments.count else {
                    throw CLIArgumentError.message("--commands 需要值")
                }
                let rawItems = arguments[index + 1]
                    .split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                guard !rawItems.isEmpty else {
                    throw CLIArgumentError.message("--commands 不能为空")
                }
                if !rawItems.contains("all") {
                    let allowed = Set(RemoteCommand.allCases.map(\.rawValue))
                    let invalid = rawItems.filter { !allowed.contains($0) }
                    if !invalid.isEmpty {
                        throw CLIArgumentError.message("未知命令: \(invalid.joined(separator: ","))")
                    }
                }
                commands = ClientGrantStore.normalizeCommands(rawItems)
                index += 2
            case "--mcp":
                commands = ControlScope.commands(for: ControlScope.mcpDefaultScopes)
                if name == "Client" {
                    name = "MCP Client"
                }
                index += 1
            case "--token":
                guard index + 1 < arguments.count else {
                    throw CLIArgumentError.message("--token 需要值")
                }
                existingToken = arguments[index + 1]
                index += 2
            case "--ttl":
                guard index + 1 < arguments.count else {
                    throw CLIArgumentError.message("--ttl 需要值")
                }
                ttl = arguments[index + 1]
                index += 2
            default:
                throw CLIArgumentError.message("未知参数: \(arguments[index])")
            }
        }

        let ttlMs: Int64
        if let ttl {
            ttlMs = try parseDurationMilliseconds(ttl)
        } else {
            ttlMs = ClientGrantStore.defaultTtlMs
        }

        return GrantCreateArguments(
            name: name,
            commands: commands,
            ttlMs: ttlMs,
            existingToken: existingToken
        )
    }

    static func parseDurationMilliseconds(_ raw: String) throws -> Int64 {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw CLIArgumentError.message("--ttl 格式无效，示例: 30d、12h、45m 或毫秒数")
        }
        let parsed: Int64?
        if trimmed.hasSuffix("d"), let days = Int64(String(trimmed.dropLast())) {
            parsed = days * 24 * 60 * 60 * 1000
        } else if trimmed.hasSuffix("h"), let hours = Int64(String(trimmed.dropLast())) {
            parsed = hours * 60 * 60 * 1000
        } else if trimmed.hasSuffix("m"), let minutes = Int64(String(trimmed.dropLast())) {
            parsed = minutes * 60 * 1000
        } else {
            parsed = Int64(trimmed)
        }
        guard let value = parsed, value > 0 else {
            throw CLIArgumentError.message("--ttl 无效或必须大于 0（示例: 30d、12h、45m）")
        }
        return value
    }

    static func durationMilliseconds(_ raw: String?) -> Int64 {
        guard let raw, !raw.isEmpty else {
            return ClientGrantStore.defaultTtlMs
        }
        if let days = Int64(String(raw.dropLast())), raw.hasSuffix("d") {
            return days * 24 * 60 * 60 * 1000
        }
        if let hours = Int64(String(raw.dropLast())), raw.hasSuffix("h") {
            return hours * 60 * 60 * 1000
        }
        if let minutes = Int64(String(raw.dropLast())), raw.hasSuffix("m") {
            return minutes * 60 * 1000
        }
        return Int64(raw) ?? ClientGrantStore.defaultTtlMs
    }

    static func optionalValue(_ arguments: [String], flag: String) throws -> String? {
        guard let index = arguments.firstIndex(of: flag) else { return nil }
        guard index + 1 < arguments.count else {
            throw CLIArgumentError.message("\(flag) 需要值")
        }
        return arguments[index + 1]
    }

    static func firstUnknownFlag(_ arguments: [String], allowed: Set<String>) -> String? {
        var index = 0
        while index < arguments.count {
            let item = arguments[index]
            if item.hasPrefix("--") {
                if !allowed.contains(item) { return item }
                index += 2
            } else {
                return item
            }
        }
        return nil
    }
}

enum CLIOutputFormatter {
    static func json(_ object: Any) -> String {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(
                  withJSONObject: object,
                  options: [.prettyPrinted, .sortedKeys]
              ),
              let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }
}

enum CLIArgumentError: Error, CustomStringConvertible {
    case message(String)

    var description: String {
        switch self {
        case let .message(message):
            return message
        }
    }
}
