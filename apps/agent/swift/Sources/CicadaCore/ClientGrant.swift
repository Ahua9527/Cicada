import CryptoKit
import Foundation
import Security

public struct ClientGrant: Codable, Equatable, Sendable {
    public let grantId: String
    public let deviceId: String
    public let clientId: String?
    public let name: String
    public let tokenHash: String
    public let tokenPreview: String
    public let allowedCommands: [String]
    public let expiresAt: Int64
    public let revokedAt: Int64?
    public let createdAt: Int64
    public let updatedAt: Int64

    public init(
        grantId: String,
        deviceId: String,
        clientId: String? = nil,
        name: String,
        tokenHash: String,
        tokenPreview: String,
        allowedCommands: [String],
        expiresAt: Int64,
        revokedAt: Int64? = nil,
        createdAt: Int64,
        updatedAt: Int64
    ) {
        self.grantId = grantId
        self.deviceId = deviceId
        self.clientId = clientId
        self.name = name
        self.tokenHash = tokenHash
        self.tokenPreview = tokenPreview
        self.allowedCommands = allowedCommands
        self.expiresAt = expiresAt
        self.revokedAt = revokedAt
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public var active: Bool {
        revokedAt == nil && expiresAt > Int64(Date().timeIntervalSince1970 * 1000)
    }

    public func revoked(now: Int64) -> ClientGrant {
        ClientGrant(
            grantId: grantId,
            deviceId: deviceId,
            clientId: clientId,
            name: name,
            tokenHash: tokenHash,
            tokenPreview: tokenPreview,
            allowedCommands: allowedCommands,
            expiresAt: expiresAt,
            revokedAt: now,
            createdAt: createdAt,
            updatedAt: now
        )
    }
}

public struct ClientGrantCreateResult {
    public let grant: ClientGrant
    public let token: String
    public let supersededGrants: [ClientGrant]

    public init(grant: ClientGrant, token: String, supersededGrants: [ClientGrant] = []) {
        self.grant = grant
        self.token = token
        self.supersededGrants = supersededGrants
    }
}

public struct ClientGrantAuthorization {
    public let allowed: Bool
    public let code: String?
    public let error: String?
    public internal(set) var allowedCommands: [String] = []
}

public final class ClientGrantStore {
    public static let tokenPrefix = "cicada_tk_"
    public static let defaultTtlMs: Int64 = 30 * 24 * 60 * 60 * 1000
    public static let maxTtlMs: Int64 = 180 * 24 * 60 * 60 * 1000

    private let lock = NSLock()
    private let path: String
    private let fm: FileManager

    public init(path: String = RuntimePaths.clientGrantPath, fileManager: FileManager = .default) {
        self.path = path
        self.fm = fileManager
    }

    public func create(
        deviceId: String,
        name: String,
        clientId: String? = nil,
        commands: [String],
        ttlMs: Int64,
        replaceExistingMatchingClient: Bool = false,
        existingToken: String? = nil,
        now: Date = Date()
    ) throws -> ClientGrantCreateResult {
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        let ttl = min(max(ttlMs, 1), Self.maxTtlMs)
        let token: String
        if let provided = existingToken?.trimmingCharacters(in: .whitespacesAndNewlines), !provided.isEmpty {
            guard provided.hasPrefix(Self.tokenPrefix), provided.count >= 24 else {
                throw ClientGrantStoreError.invalidToken
            }
            token = provided
        } else {
            token = "\(Self.tokenPrefix)\(Self.randomBase64URL(byteCount: 32))"
        }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = trimmedName.isEmpty ? "Client" : trimmedName
        let trimmedClientId = clientId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedClientId = (trimmedClientId?.isEmpty == false) ? trimmedClientId : nil

        let grant = ClientGrant(
            grantId: "grant-\(UUID().uuidString.lowercased())",
            deviceId: deviceId,
            clientId: normalizedClientId,
            name: resolvedName,
            tokenHash: Self.hashToken(token),
            tokenPreview: Self.previewToken(token),
            allowedCommands: Self.normalizeCommands(commands),
            expiresAt: nowMs + ttl,
            createdAt: nowMs,
            updatedAt: nowMs
        )
        return try lock.withLock {
            var grants = try listUnlocked()
            var supersededGrants: [ClientGrant] = []
            if replaceExistingMatchingClient {
                for idx in grants.indices {
                    let existing = grants[idx]
                    guard existing.deviceId == deviceId,
                          existing.revokedAt == nil,
                          existing.expiresAt > nowMs
                    else { continue }

                    let matchesByClientId = normalizedClientId != nil && existing.clientId == normalizedClientId
                    let isLegacyClient = existing.clientId == nil || existing.clientId == "ios-client"
                    let matchesLegacyName = isLegacyClient
                        && existing.name.caseInsensitiveCompare(resolvedName) == .orderedSame

                    if matchesByClientId || matchesLegacyName {
                        let revoked = existing.revoked(now: nowMs)
                        grants[idx] = revoked
                        supersededGrants.append(revoked)
                    }
                }
            }
            grants.append(grant)
            try save(grants)
            return ClientGrantCreateResult(grant: grant, token: token, supersededGrants: supersededGrants)
        }
    }

    public func list() throws -> [ClientGrant] {
        try lock.withLock {
            try listUnlocked()
        }
    }

    private func listUnlocked() throws -> [ClientGrant] {
        guard fm.fileExists(atPath: path) else {
            return []
        }
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        return try JSONDecoder().decode([ClientGrant].self, from: data)
    }

    public func activeGrants(now: Date = Date()) throws -> [ClientGrant] {
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        return try list().filter { $0.revokedAt == nil && $0.expiresAt > nowMs }
    }

    public func revoke(grantId: String, now: Date = Date()) throws -> ClientGrant {
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        return try lock.withLock {
            var grants = try listUnlocked()
            guard let index = grants.firstIndex(where: { $0.grantId == grantId }) else {
                throw ClientGrantStoreError.notFound
            }
            let revoked = grants[index].revoked(now: nowMs)
            grants[index] = revoked
            try save(grants)
            return revoked
        }
    }

    public func authorize(
        grantId: String,
        deviceId: String? = nil,
        command: String,
        now: Date = Date()
    ) -> ClientGrantAuthorization {
        guard let grants = try? list(),
              let grant = grants.first(where: { $0.grantId == grantId }) else {
            return ClientGrantAuthorization(allowed: false, code: "invalid_token", error: "Client grant is unknown.")
        }
        if let deviceId, grant.deviceId != deviceId {
            return ClientGrantAuthorization(allowed: false, code: "device_mismatch", error: "Client grant is not authorized for this device.")
        }
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        if grant.revokedAt != nil {
            return ClientGrantAuthorization(allowed: false, code: "grant_revoked", error: "Client grant has been revoked.")
        }
        if nowMs >= grant.expiresAt {
            return ClientGrantAuthorization(allowed: false, code: "grant_expired", error: "Client grant has expired.")
        }
        if !grant.allowedCommands.contains(command) {
            return ClientGrantAuthorization(allowed: false, code: "command_not_allowed", error: "Client grant does not allow this command.")
        }
        return ClientGrantAuthorization(allowed: true, code: nil, error: nil, allowedCommands: grant.allowedCommands)
    }

    /// LAN / VPN 直连令牌哈希鉴权。
    public func authorizeToken(
        _ rawToken: String,
        deviceId: String,
        command: String,
        now: Date = Date()
    ) -> ClientGrantAuthorization {
        let trimmed = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix(Self.tokenPrefix), trimmed.count > 12 else {
            return ClientGrantAuthorization(allowed: false, code: "invalid_token", error: "Capability token is missing or malformed.")
        }
        let targetHash = Self.hashToken(trimmed)
        guard let grants = try? list() else {
            return ClientGrantAuthorization(allowed: false, code: "invalid_token", error: "Capability token is unknown.")
        }
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        let matchingGrants = grants.filter { Self.constantTimeEqual($0.tokenHash, targetHash) }
        guard !matchingGrants.isEmpty else {
            return ClientGrantAuthorization(allowed: false, code: "invalid_token", error: "Capability token is unknown.")
        }
        // 优先命中同设备且仍有效的授权，避免使用 --token 重新签发时被历史已撤销条目遮蔽。
        let grant = matchingGrants.first(where: { $0.deviceId == deviceId && $0.revokedAt == nil && nowMs < $0.expiresAt })
            ?? matchingGrants.last(where: { $0.deviceId == deviceId })
            ?? matchingGrants.last!
        guard grant.deviceId == deviceId else {
            return ClientGrantAuthorization(allowed: false, code: "device_mismatch", error: "Capability token is not authorized for this device.")
        }
        if grant.revokedAt != nil {
            return ClientGrantAuthorization(allowed: false, code: "grant_revoked", error: "Client grant has been revoked.")
        }
        if nowMs >= grant.expiresAt {
            return ClientGrantAuthorization(allowed: false, code: "grant_expired", error: "Client grant has expired.")
        }
        if !grant.allowedCommands.contains(command) {
            return ClientGrantAuthorization(allowed: false, code: "command_not_allowed", error: "Client grant does not allow this command.")
        }
        return ClientGrantAuthorization(allowed: true, code: nil, error: nil, allowedCommands: grant.allowedCommands)
    }

    /// LAN / VPN 签名鉴权（绝不在局域网传输明文 Bearer Token）：
    /// 使用 `HKDF(SHA256(token), info="cicada-lan-hmac-v1")` 派生对称密钥，对 `POST\n<path>\n<ts>\n<nonce>\n<sha256(body)>` 做 HMAC-SHA256 校验。
    public func authorizeHMAC(
        grantId: String,
        deviceId: String,
        command: String,
        signingMessage: String,
        signatureBase64: String,
        now: Date = Date()
    ) -> ClientGrantAuthorization {
        guard let grants = try? list(),
              let grant = grants.first(where: { $0.grantId == grantId })
        else {
            return ClientGrantAuthorization(allowed: false, code: "invalid_token", error: "Capability grant is unknown.")
        }
        guard grant.deviceId == deviceId else {
            return ClientGrantAuthorization(allowed: false, code: "device_mismatch", error: "Capability grant is not authorized for this device.")
        }
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        if grant.revokedAt != nil {
            return ClientGrantAuthorization(allowed: false, code: "grant_revoked", error: "Client grant has been revoked.")
        }
        if nowMs >= grant.expiresAt {
            return ClientGrantAuthorization(allowed: false, code: "grant_expired", error: "Client grant has expired.")
        }
        guard let providedSig = Data(base64Encoded: signatureBase64) else {
            return ClientGrantAuthorization(allowed: false, code: "invalid_signature", error: "Malformed LAN HMAC signature.")
        }
        let expectedSig = Self.lanHMACSignature(tokenHash: grant.tokenHash, message: signingMessage)
        guard Self.constantTimeEqualData(expectedSig, providedSig) else {
            return ClientGrantAuthorization(allowed: false, code: "invalid_signature", error: "LAN HMAC signature verification failed.")
        }
        if !grant.allowedCommands.contains(command) {
            return ClientGrantAuthorization(allowed: false, code: "command_not_allowed", error: "Client grant does not allow this command.")
        }
        return ClientGrantAuthorization(allowed: true, code: nil, error: nil, allowedCommands: grant.allowedCommands)
    }

    public static func lanHMACSignature(tokenHash: String, message: String) -> Data {
        let ikm = SymmetricKey(data: Data(tokenHash.utf8))
        let derived = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: ikm,
            salt: Data("cicada-lan-v1".utf8),
            info: Data("cicada-lan-hmac-v1".utf8),
            outputByteCount: 32
        )
        let mac = HMAC<SHA256>.authenticationCode(for: Data(message.utf8), using: derived)
        return Data(mac)
    }

    private static func constantTimeEqualData(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var diff: UInt8 = 0
        for i in 0 ..< lhs.count {
            diff |= lhs[i] ^ rhs[i]
        }
        return diff == 0
    }

    private static func constantTimeEqual(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for i in 0 ..< a.count {
            diff |= a[i] ^ b[i]
        }
        return diff == 0
    }

    private func save(_ grants: [ClientGrant]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(grants)
        try AtomicFileWriter.writePrivate(data, to: path, fileManager: fm)
    }

    public static func normalizeCommands(_ commands: [String]) -> [String] {
        let trimmed = commands.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        if trimmed.contains("all") {
            let named = Set(trimmed)
            return RemoteCommand.allCases
                .filter { !$0.isHighRisk || named.contains($0.rawValue) }
                .map(\.rawValue)
        }
        let valid = Set(RemoteCommand.allCases.map(\.rawValue))
        let normalized = trimmed.filter { valid.contains($0) }
        let unique = Array(NSOrderedSet(array: normalized)) as? [String] ?? []
        return unique.isEmpty ? ["ping", "status"] : unique
    }

    public static func hashToken(_ token: String) -> String {
        let digest = SHA256.hash(data: Data(token.utf8))
        return base64URL(Data(digest))
    }

    public static func previewToken(_ token: String) -> String {
        let prefix = token.prefix(14)
        let suffix = token.suffix(4)
        return "\(prefix)...\(suffix)"
    }

    private static func randomBase64URL(byteCount: Int) -> String {
        var bytes = Data(count: byteCount)
        bytes.withUnsafeMutableBytes { buffer in
            _ = SecRandomCopyBytes(kSecRandomDefault, buffer.count, buffer.baseAddress!)
        }
        return base64URL(bytes)
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

public enum ClientGrantStoreError: Error {
    case notFound
    case invalidToken
}

public extension ControlScope {
    static let iosDefaultScopes: [ControlScope] = [
        .readStatus,
        .controlWorkSession,
        .controlPrivacyShield,
        .systemHighRisk,
    ]

    static let mcpDefaultScopes: [ControlScope] = [
        .readStatus,
        .controlWorkSession,
        .controlPrivacyShield,
    ]

    static func commands(for scopes: [ControlScope]) -> [String] {
        var result: [String] = []
        let set = Set(scopes)
        if set.contains(.readStatus) {
            result.append(contentsOf: ["ping", "status", "sentry_status"])
        }
        if set.contains(.controlWorkSession) {
            result.append(contentsOf: ["work_session_start", "work_session_stop", "wake", "sleep_displays"])
        }
        if set.contains(.controlPrivacyShield) {
            result.append(contentsOf: ["privacy_shield_enable", "privacy_shield_disable"])
        }
        if set.contains(.systemHighRisk) {
            result.append(contentsOf: ["lock", "sentry_start", "sentry_stop", "sentry_unlock"])
        }
        return ClientGrantStore.normalizeCommands(result)
    }
}
