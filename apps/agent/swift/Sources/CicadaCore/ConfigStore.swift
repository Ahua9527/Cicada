import Darwin
import Foundation

enum FileStatProbe {
    case present(FileStatKey)
    case missing
    case error(Int32)
}

/// POSIX `stat(2)` 缓存指纹（mtime + ctime + size + inode + dev），供存储类感知外部进程写入并零延迟失效缓存。
struct FileStatKey: Equatable {
    let mtimeSec: Int
    let mtimeNsec: Int
    let ctimeSec: Int
    let ctimeNsec: Int
    let size: Int64
    let inode: UInt64
    let dev: Int32

    static func probe(path: String) -> FileStatProbe {
        var st = stat()
        let rc = path.withCString { stat($0, &st) }
        if rc == 0 {
            return .present(FileStatKey(
                mtimeSec: st.st_mtimespec.tv_sec,
                mtimeNsec: st.st_mtimespec.tv_nsec,
                ctimeSec: st.st_ctimespec.tv_sec,
                ctimeNsec: st.st_ctimespec.tv_nsec,
                size: st.st_size,
                inode: st.st_ino,
                dev: st.st_dev
            ))
        }
        let err = errno
        if err == ENOENT || err == ENOTDIR {
            return .missing
        }
        return .error(err)
    }
}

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
    private let lock = NSLock()
    private let decoder = JSONDecoder()
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()
    private var cachedStatKey: FileStatKey?
    private var cachedConfig: CicadaConfig?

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
        try lock.withLock {
            try loadUnlocked()
        }
    }

    private func loadUnlocked() throws -> CicadaConfig {
        switch FileStatKey.probe(path: path) {
        case .missing:
            cachedStatKey = nil
            cachedConfig = nil
            throw CicadaError.io("配置文件不存在: \(path)")
        case let .present(statKey):
            if let cached = cachedConfig, cachedStatKey == statKey {
                return cached
            }
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            let config = try decoder.decode(CicadaConfig.self, from: data)
            try config.validate()
            cachedStatKey = statKey
            cachedConfig = config
            return config
        case .error:
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            let config = try decoder.decode(CicadaConfig.self, from: data)
            try config.validate()
            return config
        }
    }

    public func save(_ config: CicadaConfig) throws {
        try config.validate()
        try lock.withLock {
            let data = try encoder.encode(config)
            do {
                try AtomicFileWriter.writePrivate(data, to: path, fileManager: fm)
            } catch {
                cachedStatKey = nil
                cachedConfig = nil
                throw error
            }
            if case let .present(statKey) = FileStatKey.probe(path: path) {
                cachedStatKey = statKey
                cachedConfig = config
            } else {
                cachedStatKey = nil
                cachedConfig = nil
            }
        }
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
