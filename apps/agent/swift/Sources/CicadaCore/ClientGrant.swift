import CryptoKit
import Darwin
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
    public static let retentionWindowMs: Int64 = 30 * 24 * 60 * 60 * 1000

    private static let lanHMACSalt = Data("cicada-lan-v1".utf8)
    private static let lanHMACInfo = Data("cicada-lan-hmac-v1".utf8)
    private static let validCommandSet = Set(RemoteCommand.allCases.map(\.rawValue))
    private static let nonHighRiskCommands = RemoteCommand.allCases
        .filter { !$0.isHighRisk }
        .map(\.rawValue)

    private struct GrantSnapshot {
        let statKey: FileStatKey?
        let grants: [ClientGrant]
        let byGrantId: [String: ClientGrant]
        let byTokenHash: [String: [ClientGrant]]
    }

    private let lock = NSLock()
    private let path: String
    private let fm: FileManager
    private let decoder = JSONDecoder()
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()
    private var snapshot: GrantSnapshot?
    private var lanHMACKeyByTokenHash: [String: SymmetricKey] = [:]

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
            var grants = try loadSnapshotUnlocked().grants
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
            grants = Self.pruneExpiredAndRevoked(grants, nowMs: nowMs)
            try saveUnlocked(grants)
            return ClientGrantCreateResult(grant: grant, token: token, supersededGrants: supersededGrants)
        }
    }

    public func list() throws -> [ClientGrant] {
        try lock.withLock {
            try loadSnapshotUnlocked().grants
        }
    }

    private func loadSnapshot() throws -> GrantSnapshot {
        try lock.withLock {
            try loadSnapshotUnlocked()
        }
    }

    private func loadSnapshotUnlocked() throws -> GrantSnapshot {
        switch FileStatKey.probe(path: path) {
        case .missing:
            if let cached = snapshot, cached.statKey == nil {
                return cached
            }
            let empty = GrantSnapshot(statKey: nil, grants: [], byGrantId: [:], byTokenHash: [:])
            snapshot = empty
            lanHMACKeyByTokenHash.removeAll(keepingCapacity: false)
            return empty

        case let .present(statKey):
            if let cached = snapshot, cached.statKey == statKey {
                return cached
            }
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            let grants = try decoder.decode([ClientGrant].self, from: data)
            let rebuilt = buildSnapshot(grants: grants, statKey: statKey)
            snapshot = rebuilt
            pruneHMACKeyCache(retaining: rebuilt.byTokenHash)
            return rebuilt

        case .error:
            // 回退到 Foundation 读取，保留原始文件系统错误详情。
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            let grants = try decoder.decode([ClientGrant].self, from: data)
            return buildSnapshot(grants: grants, statKey: nil)
        }
    }

    private func buildSnapshot(grants: [ClientGrant], statKey: FileStatKey?) -> GrantSnapshot {
        var byGrantId: [String: ClientGrant] = [:]
        byGrantId.reserveCapacity(grants.count)
        var byTokenHash: [String: [ClientGrant]] = [:]
        byTokenHash.reserveCapacity(grants.count)

        for grant in grants {
            if byGrantId[grant.grantId] == nil {
                byGrantId[grant.grantId] = grant
            }
            byTokenHash[grant.tokenHash, default: []].append(grant)
        }
        return GrantSnapshot(
            statKey: statKey,
            grants: grants,
            byGrantId: byGrantId,
            byTokenHash: byTokenHash
        )
    }

    private func pruneHMACKeyCache(retaining byTokenHash: [String: [ClientGrant]]) {
        guard !lanHMACKeyByTokenHash.isEmpty else { return }
        lanHMACKeyByTokenHash = lanHMACKeyByTokenHash.filter { byTokenHash[$0.key] != nil }
    }

    private static func pruneExpiredAndRevoked(_ grants: [ClientGrant], nowMs: Int64) -> [ClientGrant] {
        let cutoff = nowMs - retentionWindowMs
        return grants.filter { grant in
            if let revokedAt = grant.revokedAt {
                return revokedAt >= cutoff
            }
            if grant.expiresAt <= nowMs {
                return grant.expiresAt >= cutoff
            }
            return true
        }
    }

    public func activeGrants(now: Date = Date()) throws -> [ClientGrant] {
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        return try list().filter { $0.revokedAt == nil && $0.expiresAt > nowMs }
    }

    public func revoke(grantId: String, now: Date = Date()) throws -> ClientGrant {
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        return try lock.withLock {
            var grants = try loadSnapshotUnlocked().grants
            guard let index = grants.firstIndex(where: { $0.grantId == grantId }) else {
                throw ClientGrantStoreError.notFound
            }
            let revoked = grants[index].revoked(now: nowMs)
            grants[index] = revoked
            grants = Self.pruneExpiredAndRevoked(grants, nowMs: nowMs)
            try saveUnlocked(grants)
            return revoked
        }
    }

    public func authorize(
        grantId: String,
        deviceId: String? = nil,
        command: String,
        now: Date = Date()
    ) -> ClientGrantAuthorization {
        guard let snapshot = try? loadSnapshot(),
              let grant = snapshot.byGrantId[grantId] else {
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
        guard let snapshot = try? loadSnapshot() else {
            return ClientGrantAuthorization(allowed: false, code: "invalid_token", error: "Capability token is unknown.")
        }
        guard let candidates = snapshot.byTokenHash[targetHash], !candidates.isEmpty else {
            return ClientGrantAuthorization(allowed: false, code: "invalid_token", error: "Capability token is unknown.")
        }
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        let matchingGrants = candidates.filter { Self.constantTimeEqual($0.tokenHash, targetHash) }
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
        let lookup: (grant: ClientGrant, hmacKey: SymmetricKey?)? = lock.withLock {
            guard let snapshot = try? loadSnapshotUnlocked(),
                  let grant = snapshot.byGrantId[grantId] else {
                return nil
            }
            return (grant, lanHMACKeyByTokenHash[grant.tokenHash])
        }
        guard let lookup else {
            return ClientGrantAuthorization(allowed: false, code: "invalid_token", error: "Capability grant is unknown.")
        }
        let grant = lookup.grant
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
        let derivedKey: SymmetricKey
        if let cachedKey = lookup.hmacKey {
            derivedKey = cachedKey
        } else {
            let computed = Self.deriveLanHMACKey(tokenHash: grant.tokenHash)
            lock.withLock {
                if snapshot?.byTokenHash[grant.tokenHash] != nil {
                    lanHMACKeyByTokenHash[grant.tokenHash] = computed
                }
            }
            derivedKey = computed
        }
        var messageCopy = signingMessage
        let verified = messageCopy.withUTF8 { msgBuf in
            let mac = HMAC<SHA256>.authenticationCode(for: UnsafeRawBufferPointer(msgBuf), using: derivedKey)
            return Self.constantTimeEqualBytes(mac, providedSig)
        }
        guard verified else {
            return ClientGrantAuthorization(allowed: false, code: "invalid_signature", error: "LAN HMAC signature verification failed.")
        }
        if !grant.allowedCommands.contains(command) {
            return ClientGrantAuthorization(allowed: false, code: "command_not_allowed", error: "Client grant does not allow this command.")
        }
        return ClientGrantAuthorization(allowed: true, code: nil, error: nil, allowedCommands: grant.allowedCommands)
    }

    public static func lanHMACSignature(tokenHash: String, message: String) -> Data {
        let derived = deriveLanHMACKey(tokenHash: tokenHash)
        var messageCopy = message
        return messageCopy.withUTF8 { msgBuf in
            let mac = HMAC<SHA256>.authenticationCode(for: UnsafeRawBufferPointer(msgBuf), using: derived)
            return Data(mac)
        }
    }

    private static func deriveLanHMACKey(tokenHash: String) -> SymmetricKey {
        var copy = tokenHash
        let ikm = copy.withUTF8 { buf in
            SymmetricKey(data: UnsafeRawBufferPointer(buf))
        }
        return HKDF<SHA256>.deriveKey(
            inputKeyMaterial: ikm,
            salt: lanHMACSalt,
            info: lanHMACInfo,
            outputByteCount: 32
        )
    }

    private static func constantTimeEqualBytes<L: ContiguousBytes, R: ContiguousBytes>(_ lhs: L, _ rhs: R) -> Bool {
        lhs.withUnsafeBytes { lhsRaw in
            rhs.withUnsafeBytes { rhsRaw in
                guard lhsRaw.count == rhsRaw.count else { return false }
                let a = lhsRaw.bindMemory(to: UInt8.self)
                let b = rhsRaw.bindMemory(to: UInt8.self)
                var diff: UInt8 = 0
                for i in 0 ..< a.count {
                    diff |= a[i] ^ b[i]
                }
                return diff == 0
            }
        }
    }

    private static func constantTimeEqual(_ lhs: String, _ rhs: String) -> Bool {
        if let result: Bool = lhs.utf8.withContiguousStorageIfAvailable({ lhsBuf in
            rhs.utf8.withContiguousStorageIfAvailable { rhsBuf in
                guard lhsBuf.count == rhsBuf.count else { return false }
                var diff: UInt8 = 0
                for i in 0 ..< lhsBuf.count {
                    diff |= lhsBuf[i] ^ rhsBuf[i]
                }
                return diff == 0
            }
        }) ?? nil {
            return result
        }
        let lhsUTF8 = lhs.utf8
        let rhsUTF8 = rhs.utf8
        guard lhsUTF8.count == rhsUTF8.count else { return false }
        var diff: UInt8 = 0
        var i = lhsUTF8.startIndex
        var j = rhsUTF8.startIndex
        while i < lhsUTF8.endIndex {
            diff |= lhsUTF8[i] ^ rhsUTF8[j]
            lhsUTF8.formIndex(after: &i)
            rhsUTF8.formIndex(after: &j)
        }
        return diff == 0
    }

    private func saveUnlocked(_ grants: [ClientGrant]) throws {
        let data = try encoder.encode(grants)
        do {
            try AtomicFileWriter.writePrivate(data, to: path, fileManager: fm)
        } catch {
            snapshot = nil
            lanHMACKeyByTokenHash.removeAll(keepingCapacity: false)
            throw error
        }
        if case let .present(statKey) = FileStatKey.probe(path: path) {
            let rebuilt = buildSnapshot(grants: grants, statKey: statKey)
            snapshot = rebuilt
            pruneHMACKeyCache(retaining: rebuilt.byTokenHash)
        } else {
            snapshot = nil
            lanHMACKeyByTokenHash.removeAll(keepingCapacity: false)
        }
    }

    public static func normalizeCommands(_ commands: [String]) -> [String] {
        var trimmed: [String] = []
        trimmed.reserveCapacity(commands.count)
        var hasAll = false
        for raw in commands {
            let item = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !item.isEmpty else { continue }
            if item == "all" {
                hasAll = true
            }
            trimmed.append(item)
        }
        if hasAll {
            if trimmed.count == 1 {
                return nonHighRiskCommands
            }
            let named = Set(trimmed)
            return RemoteCommand.allCases
                .filter { !$0.isHighRisk || named.contains($0.rawValue) }
                .map(\.rawValue)
        }
        var seen: Set<String> = []
        seen.reserveCapacity(trimmed.count)
        var unique: [String] = []
        unique.reserveCapacity(trimmed.count)
        for item in trimmed where validCommandSet.contains(item) {
            if seen.insert(item).inserted {
                unique.append(item)
            }
        }
        return unique.isEmpty ? ["ping", "status"] : unique
    }

    public static func hashToken(_ token: String) -> String {
        var copy = token
        let digest = copy.withUTF8 { buf in
            SHA256.hash(data: UnsafeRawBufferPointer(buf))
        }
        return base64URL(digest)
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

    private static let base64URLTable: [UInt8] = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_".utf8)

    private static func base64URL<C: ContiguousBytes>(_ bytes: C) -> String {
        bytes.withUnsafeBytes { raw in
            let src = raw.bindMemory(to: UInt8.self)
            let n = src.count
            guard n > 0 else { return "" }
            let fullGroups = n / 3
            let rem = n % 3
            let outLen = fullGroups * 4 + (rem == 0 ? 0 : rem + 1)
            return String(unsafeUninitializedCapacity: outLen) { out in
                var inIdx = 0
                var outIdx = 0
                let limit = fullGroups * 3
                while inIdx < limit {
                    let b0 = Int(src[inIdx])
                    let b1 = Int(src[inIdx + 1])
                    let b2 = Int(src[inIdx + 2])
                    out[outIdx] = base64URLTable[b0 >> 2]
                    out[outIdx + 1] = base64URLTable[((b0 & 0x03) << 4) | (b1 >> 4)]
                    out[outIdx + 2] = base64URLTable[((b1 & 0x0F) << 2) | (b2 >> 6)]
                    out[outIdx + 3] = base64URLTable[b2 & 0x3F]
                    inIdx += 3
                    outIdx += 4
                }
                if rem == 1 {
                    let b0 = Int(src[inIdx])
                    out[outIdx] = base64URLTable[b0 >> 2]
                    out[outIdx + 1] = base64URLTable[(b0 & 0x03) << 4]
                } else if rem == 2 {
                    let b0 = Int(src[inIdx])
                    let b1 = Int(src[inIdx + 1])
                    out[outIdx] = base64URLTable[b0 >> 2]
                    out[outIdx + 1] = base64URLTable[((b0 & 0x03) << 4) | (b1 >> 4)]
                    out[outIdx + 2] = base64URLTable[(b1 & 0x0F) << 2]
                }
                return outLen
            }
        }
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
