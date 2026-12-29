import Darwin
import Foundation

/// POSIX 原子落盘助手：写入同目录唯一临时文件并设 0600 权限，再以 `rename(2)` 原子替换目标文件，
/// 彻底消除 `removeItem + moveItem` 期间的 ENOENT 真空窗口与固定 `.tmp` 并发覆写竞争。
public enum AtomicFileWriter {
    public static func writePrivate(_ data: Data, to path: String, fileManager: FileManager = .default) throws {
        let dir = (path as NSString).deletingLastPathComponent
        try fileManager.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let tempPath = "\(path).\(UUID().uuidString).tmp"
        do {
            try data.write(to: URL(fileURLWithPath: tempPath), options: [])
            _ = chmod(tempPath, 0o600)
            let renamed = tempPath.withCString { src in
                path.withCString { dst in
                    rename(src, dst)
                }
            }
            guard renamed == 0 else {
                let reason = String(cString: strerror(errno))
                throw CicadaError.io("原子替换文件失败 (\(path)): \(reason)")
            }
        } catch {
            try? fileManager.removeItem(atPath: tempPath)
            throw error
        }
    }
}

public final class ConfigStore {
    private let path: String
    private let fm = FileManager.default

    public init(path: String = RuntimePaths.configPath) {
        self.path = path
    }

    public func configPath() -> String {
        path
    }

    public func exists() -> Bool {
        fm.fileExists(atPath: path)
    }

    public func load() throws -> CicadaConfig {
        guard exists() else {
            throw CicadaError.io("配置文件不存在: \(path)")
        }
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        let config = try JSONDecoder().decode(CicadaConfig.self, from: data)
        try config.validate()
        return config
    }

    public func save(_ config: CicadaConfig) throws {
        try config.validate()
        let data = try JSONEncoder.pretty.encode(config)
        try AtomicFileWriter.writePrivate(data, to: path, fileManager: fm)
    }

    public func initializeDefault() throws -> CicadaConfig {
        if exists() {
            return try load()
        }
        let config = CicadaConfig.defaultConfig()
        try save(config)
        return config
    }

    /// 首次启动初始化：若尚未配置 config.json，自动生成本机 deviceId；
    /// 若发布构建配置了默认 Relay 地址（如 `https://cicada-relay.ahua.space`），则默认启用该远程地址（未配对前保持静默待命），
    /// 否则关闭默认 Relay 自动重连，保持仅同网直连。
    public func initializeLocalDefaultIfNeeded(
        defaultRelayURL: String? = RelayURLNormalizer.configuredDefaultRelayURL()
    ) throws -> CicadaConfig {
        if exists() {
            return try load()
        }
        var config = CicadaConfig.defaultConfig()
        if let defaultRelayURL {
            let normalized = RelayURLNormalizer.normalize(defaultRelayURL)
            if !normalized.isEmpty {
                config.relayURL = normalized
                config.autoConnect = !config.isPlaceholderRelayURL
            } else {
                config.autoConnect = false
            }
        } else {
            config.autoConnect = false
        }
        try save(config)
        return config
    }

    public func set(key: String, value: String) throws {
        var config = try load()
        switch key {
        case "relayURL":
            config.relayURL = RelayURLNormalizer.normalize(value)
        case "deviceId":
            config.deviceId = value
        case "autoConnect":
            config.autoConnect = try parseBool(value, key: key)
        case "enableAutoReconnect":
            config.enableAutoReconnect = try parseBool(value, key: key)
        case "reconnectInterval":
            config.reconnectInterval = try parseInt(value, key: key)
        case "heartbeatInterval":
            config.heartbeatInterval = try parseInt(value, key: key)
        case "connectionTimeout":
            config.connectionTimeout = try parseInt(value, key: key)
        default:
            throw CicadaError.validation("不支持的配置项: \(key)")
        }
        try save(config)
    }

    public func getValue(key: String) throws -> String {
        let config = try load()
        switch key {
        case "relayURL":
            return config.relayURL
        case "deviceId":
            return config.deviceId
        case "autoConnect":
            return String(config.autoConnect)
        case "enableAutoReconnect":
            return String(config.enableAutoReconnect)
        case "reconnectInterval":
            return String(config.reconnectInterval)
        case "heartbeatInterval":
            return String(config.heartbeatInterval)
        case "connectionTimeout":
            return String(config.connectionTimeout)
        default:
            throw CicadaError.validation("不支持的配置项: \(key)")
        }
    }

    private func parseBool(_ raw: String, key: String) throws -> Bool {
        switch raw.lowercased() {
        case "true":
            return true
        case "false":
            return false
        default:
            throw CicadaError.validation("\(key) 仅允许 true|false")
        }
    }

    private func parseInt(_ raw: String, key: String) throws -> Int {
        guard let value = Int(raw) else {
            throw CicadaError.validation("\(key) 必须是数字")
        }
        return value
    }
}

private extension JSONEncoder {
    static var pretty: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }
}
