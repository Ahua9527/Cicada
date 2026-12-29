import Foundation

/// 本机可持久化的控制与安全策略（独立于 Relay 配置，仅本机生效）。
public struct LocalPolicy: Codable, Equatable, Sendable {
    public var bonjourEnabled: Bool
    public var defaultLeaseMinutes: Int
    public var autoLockOnLeaseExpiry: Bool

    public init(
        bonjourEnabled: Bool = true,
        defaultLeaseMinutes: Int = 150,
        autoLockOnLeaseExpiry: Bool = false
    ) {
        self.bonjourEnabled = bonjourEnabled
        self.defaultLeaseMinutes = min(max(defaultLeaseMinutes, 30), 240)
        self.autoLockOnLeaseExpiry = autoLockOnLeaseExpiry
    }

    enum CodingKeys: String, CodingKey {
        case bonjourEnabled
        case defaultLeaseMinutes
        case autoLockOnLeaseExpiry
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let bonjour = try c.decodeIfPresent(Bool.self, forKey: .bonjourEnabled) ?? true
        let lease = try c.decodeIfPresent(Int.self, forKey: .defaultLeaseMinutes) ?? 150
        let autoLock = try c.decodeIfPresent(Bool.self, forKey: .autoLockOnLeaseExpiry) ?? false
        self.init(
            bonjourEnabled: bonjour,
            defaultLeaseMinutes: lease,
            autoLockOnLeaseExpiry: autoLock
        )
    }
}

public final class LocalPolicyStore: @unchecked Sendable {
    private let path: String
    private let fm: FileManager
    private let lock = NSLock()
    private let decoder = JSONDecoder()
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()
    private var cachedStatKey: FileStatKey?
    private var cachedPolicy: LocalPolicy?

    public init(path: String = RuntimePaths.localPolicyPath, fileManager: FileManager = .default) {
        self.path = path
        self.fm = fileManager
    }

    public func load() -> LocalPolicy {
        lock.withLock {
            switch FileStatKey.probe(path: path) {
            case .missing:
                cachedStatKey = nil
                cachedPolicy = nil
                return LocalPolicy()
            case let .present(statKey):
                if let cached = cachedPolicy, cachedStatKey == statKey {
                    return cached
                }
                guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
                      let decoded = try? decoder.decode(LocalPolicy.self, from: data)
                else {
                    cachedStatKey = nil
                    cachedPolicy = nil
                    return LocalPolicy()
                }
                cachedStatKey = statKey
                cachedPolicy = decoded
                return decoded
            case .error:
                guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
                      let decoded = try? decoder.decode(LocalPolicy.self, from: data)
                else {
                    return LocalPolicy()
                }
                return decoded
            }
        }
    }

    public func save(_ policy: LocalPolicy) throws {
        let clamped = LocalPolicy(
            bonjourEnabled: policy.bonjourEnabled,
            defaultLeaseMinutes: policy.defaultLeaseMinutes,
            autoLockOnLeaseExpiry: policy.autoLockOnLeaseExpiry
        )
        try lock.withLock {
            let data = try encoder.encode(clamped)
            do {
                try AtomicFileWriter.writePrivate(data, to: path, fileManager: fm)
            } catch {
                cachedStatKey = nil
                cachedPolicy = nil
                throw error
            }
            if case let .present(statKey) = FileStatKey.probe(path: path) {
                cachedStatKey = statKey
                cachedPolicy = clamped
            } else {
                cachedStatKey = nil
                cachedPolicy = nil
            }
        }
    }
}

/// 等待 Mac 本机用户显式确认的配对请求（局域网发现绝不自动授权）。
public struct PendingPairingRequest: Codable, Equatable, Identifiable, Sendable {
    public var id: String { requestId }
    public let requestId: String
    public let clientId: String
    public let clientName: String
    public let clientFingerprint: String
    public let clientEphemeralPublicKey: String?
    public let createdAtMs: Int64
    public let expiresAtMs: Int64

    public init(
        requestId: String,
        clientId: String,
        clientName: String,
        clientFingerprint: String,
        clientEphemeralPublicKey: String? = nil,
        createdAtMs: Int64,
        expiresAtMs: Int64
    ) {
        self.requestId = requestId
        self.clientId = clientId
        self.clientName = clientName
        self.clientFingerprint = clientFingerprint
        self.clientEphemeralPublicKey = clientEphemeralPublicKey
        self.createdAtMs = createdAtMs
        self.expiresAtMs = expiresAtMs
    }
}
