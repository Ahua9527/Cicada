import Foundation
import Security

public enum ClientScope: String, Codable, CaseIterable, Sendable {
    case readStatus = "read:status"
    case controlWorkSession = "control:work_session"
    case controlPrivacyShield = "control:privacy_shield"
    case systemHighRisk = "system:high_risk"
}

public struct DeviceAuthorizationGrant: Codable, Equatable, Sendable {
    public let grantId: String
    public let deviceId: String
    public let publicKeyFingerprint: String
    public let bearerToken: String
    public let scopes: [ClientScope]
    public let grantedAt: Date
    public let expiresAt: Date
    public var revokedAt: Date?

    public init(
        grantId: String,
        deviceId: String,
        publicKeyFingerprint: String,
        bearerToken: String,
        scopes: [ClientScope],
        grantedAt: Date = Date(),
        expiresAt: Date,
        revokedAt: Date? = nil
    ) {
        self.grantId = grantId
        self.deviceId = deviceId
        self.publicKeyFingerprint = publicKeyFingerprint
        self.bearerToken = bearerToken
        self.scopes = scopes
        self.grantedAt = grantedAt
        self.expiresAt = expiresAt
        self.revokedAt = revokedAt
    }

    public func isActive(at now: Date = Date()) -> Bool {
        revokedAt == nil && expiresAt > now
    }

    public func allows(_ scope: ClientScope, at now: Date = Date()) -> Bool {
        isActive(at: now) && scopes.contains(scope)
    }
}

public protocol KeychainStoring: AnyObject, Sendable {
    func save(data: Data, for account: String) throws
    func load(account: String) throws -> Data?
    func delete(account: String) throws
    func listAccounts() -> [String]
}

public extension KeychainStoring {
    func listAccounts() -> [String] { [] }
}

public enum KeychainStoreError: Error, Equatable {
    case osStatus(OSStatus)
}

/// 生产环境 Apple Keychain 存储（iOS/macOS 通用，kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly）。
public final class SecurityKeychainStore: KeychainStoring, @unchecked Sendable {
    private let service: String
    private let lock = NSLock()

    public init(service: String = "com.cicada.ios.client.grants") {
        self.service = service
    }

    public func save(data: Data, for account: String) throws {
        lock.lock()
        defer { lock.unlock() }

        let matchQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let updateAttributes: [String: Any] = [
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: data,
        ]

        // 优先使用原子 SecItemUpdate 覆写，避免 delete-then-add 窗口内异常或并发读导致有效授权永久丢失。
        let updateStatus = SecItemUpdate(matchQuery as CFDictionary, updateAttributes as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }
        if updateStatus == errSecMissingEntitlement {
            #if targetEnvironment(simulator)
            try saveSimulatorFallback(data: data, for: account)
            return
            #else
            throw KeychainStoreError.osStatus(errSecMissingEntitlement)
            #endif
        }
        if updateStatus == errSecItemNotFound {
            var addQuery = matchQuery
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            addQuery[kSecValueData as String] = data
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            if addStatus == errSecSuccess {
                return
            }
            if addStatus == errSecDuplicateItem {
                let retryStatus = SecItemUpdate(matchQuery as CFDictionary, updateAttributes as CFDictionary)
                if retryStatus == errSecSuccess {
                    return
                }
                throw KeychainStoreError.osStatus(retryStatus)
            }
            if addStatus == errSecMissingEntitlement {
                #if targetEnvironment(simulator)
                try saveSimulatorFallback(data: data, for: account)
                return
                #else
                throw KeychainStoreError.osStatus(errSecMissingEntitlement)
                #endif
            }
            throw KeychainStoreError.osStatus(addStatus)
        }
        throw KeychainStoreError.osStatus(updateStatus)
    }

    public func load(account: String) throws -> Data? {
        lock.lock()
        defer { lock.unlock() }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
            #if targetEnvironment(simulator)
            return loadSimulatorFallback(account: account)
            #else
            return nil
            #endif
        }
        if status == errSecMissingEntitlement {
            #if targetEnvironment(simulator)
            return loadSimulatorFallback(account: account)
            #else
            throw KeychainStoreError.osStatus(status)
            #endif
        }
        guard status == errSecSuccess else {
            throw KeychainStoreError.osStatus(status)
        }
        return item as? Data
    }

    public func delete(account: String) throws {
        lock.lock()
        defer { lock.unlock() }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        if status == errSecMissingEntitlement {
            #if targetEnvironment(simulator)
            deleteSimulatorFallback(account: account)
            return
            #else
            throw KeychainStoreError.osStatus(status)
            #endif
        }
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainStoreError.osStatus(status)
        }
        #if targetEnvironment(simulator)
        deleteSimulatorFallback(account: account)
        #endif
    }

    public func listAccounts() -> [String] {
        lock.lock()
        defer { lock.unlock() }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess, let rows = result as? [[String: Any]] {
            return rows.compactMap { $0[kSecAttrAccount as String] as? String }
        }
        #if targetEnvironment(simulator)
        if status == errSecMissingEntitlement || status == errSecItemNotFound {
            return listSimulatorFallbackAccounts()
        }
        #endif
        return []
    }

    #if targetEnvironment(simulator)
    private func simulatorFallbackURL(for account: String) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("Cicada/sim-keychain", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safe = account.replacingOccurrences(of: "/", with: "_")
        return dir.appendingPathComponent("\(service).\(safe).bin")
    }

    private func saveSimulatorFallback(data: Data, for account: String) throws {
        let url = simulatorFallbackURL(for: account)
        try data.write(to: url, options: .atomic)
    }

    private func loadSimulatorFallback(account: String) -> Data? {
        try? Data(contentsOf: simulatorFallbackURL(for: account))
    }

    private func deleteSimulatorFallback(account: String) {
        try? FileManager.default.removeItem(at: simulatorFallbackURL(for: account))
    }

    private func listSimulatorFallbackAccounts() -> [String] {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("Cicada/sim-keychain", isDirectory: true)
        guard let items = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return [] }
        let prefix = "\(service)."
        let suffix = ".bin"
        return items.compactMap { name in
            guard name.hasPrefix(prefix), name.hasSuffix(suffix) else { return nil }
            let start = name.index(name.startIndex, offsetBy: prefix.count)
            let end = name.index(name.endIndex, offsetBy: -suffix.count)
            return start < end ? String(name[start..<end]) : nil
        }
    }
    #endif
}

public final class InMemoryKeychainStore: KeychainStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: Data] = [:]

    public init() {}

    public func save(data: Data, for account: String) throws {
        lock.lock()
        storage[account] = data
        lock.unlock()
    }

    public func load(account: String) throws -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return storage[account]
    }

    public func delete(account: String) throws {
        lock.lock()
        storage.removeValue(forKey: account)
        lock.unlock()
    }

    public func listAccounts() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return Array(storage.keys)
    }
}

/// 按目标 Mac 隔离存储授权凭据与能力范围。
public final class AuthorizationStore: @unchecked Sendable {
    private let keychain: any KeychainStoring
    private let writeLock = NSLock()
    private let lock = NSLock()
    private var index: Set<String> = []
    /// 写通内存缓存：键不存在表示未加载，`.some(nil)` 表示负缓存（确认 Keychain 中无记录）。
    private var cache: [String: DeviceAuthorizationGrant?] = [:]
    private var allAccountsHydrated = false
    private var cacheGeneration: UInt64 = 0

    public init(keychain: any KeychainStoring = SecurityKeychainStore()) {
        self.keychain = keychain
    }

    public func invalidateCache() {
        lock.withLock {
            cache.removeAll()
            index.removeAll()
            allAccountsHydrated = false
            cacheGeneration &+= 1
        }
    }

    public func save(_ grant: DeviceAuthorizationGrant) throws {
        let data = try JSONEncoder().encode(grant)
        writeLock.lock()
        defer { writeLock.unlock() }
        try keychain.save(data: data, for: accountKey(for: grant.deviceId))
        lock.lock()
        cache[grant.deviceId] = .some(grant)
        index.insert(grant.deviceId)
        cacheGeneration &+= 1
        lock.unlock()
    }

    public func grant(for deviceId: String) -> DeviceAuthorizationGrant? {
        let (hit, cachedGrant, generation): (Bool, DeviceAuthorizationGrant?, UInt64) = lock.withLock {
            if let existing = cache[deviceId] {
                return (true, existing, cacheGeneration)
            }
            return (false, nil, cacheGeneration)
        }
        if hit {
            return cachedGrant
        }

        let rawData: Data?
        do {
            rawData = try keychain.load(account: accountKey(for: deviceId))
        } catch {
            // 临时性 Keychain 错误（如设备未首次解锁）绝不负缓存。
            return nil
        }

        let decoded: DeviceAuthorizationGrant?
        if let rawData {
            decoded = try? JSONDecoder().decode(DeviceAuthorizationGrant.self, from: rawData)
        } else {
            decoded = nil
        }

        return lock.withLock {
            if cacheGeneration == generation {
                cache[deviceId] = .some(decoded)
                if decoded != nil {
                    index.insert(deviceId)
                }
                return decoded
            }
            if let updated = cache[deviceId] {
                return updated
            }
            return decoded
        }
    }

    public func activeGrant(for deviceId: String, now: Date = Date()) -> DeviceAuthorizationGrant? {
        guard let grant = grant(for: deviceId), grant.isActive(at: now) else {
            return nil
        }
        return grant
    }

    public func revoke(deviceId: String) throws {
        writeLock.lock()
        defer { writeLock.unlock() }
        try keychain.delete(account: accountKey(for: deviceId))
        lock.lock()
        cache[deviceId] = .some(nil)
        index.remove(deviceId)
        cacheGeneration &+= 1
        lock.unlock()
    }

    public func authorizedDeviceIds() -> [String] {
        let now = Date()
        let fastResult: [String]? = lock.withLock {
            guard allAccountsHydrated else { return nil }
            return index.compactMap { id -> String? in
                guard let entry = cache[id], let grant = entry, grant.isActive(at: now) else {
                    return nil
                }
                return id
            }.sorted()
        }
        if let fastResult {
            return fastResult
        }

        let startGeneration = lock.withLock { cacheGeneration }
        let prefix = "grant."
        let persisted = keychain.listAccounts().compactMap { account -> String? in
            guard account.hasPrefix(prefix) else { return nil }
            return String(account.dropFirst(prefix.count))
        }

        let missingIds: [String] = lock.withLock {
            index.formUnion(persisted)
            return index.filter { cache[$0] == nil }
        }

        var hydrated: [(String, DeviceAuthorizationGrant?)] = []
        hydrated.reserveCapacity(missingIds.count)
        var hadLoadError = false
        let decoder = JSONDecoder()
        for id in missingIds {
            do {
                if let data = try keychain.load(account: accountKey(for: id)) {
                    let grant = try? decoder.decode(DeviceAuthorizationGrant.self, from: data)
                    hydrated.append((id, grant))
                } else {
                    hydrated.append((id, nil))
                }
            } catch {
                hadLoadError = true
            }
        }

        let checkNow = Date()
        return lock.withLock {
            if cacheGeneration == startGeneration {
                for (id, grant) in hydrated {
                    cache[id] = .some(grant)
                }
                if !hadLoadError {
                    allAccountsHydrated = true
                }
            } else {
                for (id, grant) in hydrated where cache[id] == nil {
                    cache[id] = .some(grant)
                }
            }
            return index.compactMap { id -> String? in
                guard let entry = cache[id], let grant = entry, grant.isActive(at: checkNow) else {
                    return nil
                }
                return id
            }.sorted()
        }
    }

    private func accountKey(for deviceId: String) -> String {
        "grant.\(deviceId)"
    }
}
