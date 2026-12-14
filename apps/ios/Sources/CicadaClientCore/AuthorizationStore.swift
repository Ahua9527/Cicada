import Foundation
import Security

public enum ClientScope: String, Codable, CaseIterable, Sendable {
    case readStatus = "read:status"
    case controlWorkSession = "control:work_session"
    case controlPrivacyShield = "control:privacy_shield"
    case runTests = "run:tests"
    case readTestLogs = "read:test_logs"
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
}

public enum KeychainStoreError: Error, Equatable {
    case osStatus(OSStatus)
}

/// 生产环境 Apple Keychain 存储（iOS/macOS 通用，kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly）。
public final class SecurityKeychainStore: KeychainStoring, @unchecked Sendable {
    private let service: String

    public init(service: String = "com.cicada.ios.client.grants") {
        self.service = service
    }

    public func save(data: Data, for account: String) throws {
        do {
            try delete(account: account)
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account,
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
                kSecValueData as String: data,
            ]
            let status = SecItemAdd(query as CFDictionary, nil)
            guard status == errSecSuccess else {
                throw KeychainStoreError.osStatus(status)
            }
        } catch KeychainStoreError.osStatus(errSecMissingEntitlement) {
            #if targetEnvironment(simulator)
            try saveSimulatorFallback(data: data, for: account)
            #else
            throw KeychainStoreError.osStatus(errSecMissingEntitlement)
            #endif
        }
    }

    public func load(account: String) throws -> Data? {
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
}

/// 按目标 Mac 隔离存储授权凭据与能力范围。
public final class AuthorizationStore: @unchecked Sendable {
    private let keychain: any KeychainStoring
    private let lock = NSLock()
    private var index: Set<String> = []

    public init(keychain: any KeychainStoring = SecurityKeychainStore()) {
        self.keychain = keychain
    }

    public func save(_ grant: DeviceAuthorizationGrant) throws {
        let data = try JSONEncoder().encode(grant)
        try keychain.save(data: data, for: accountKey(for: grant.deviceId))
        lock.lock()
        index.insert(grant.deviceId)
        lock.unlock()
    }

    public func grant(for deviceId: String) -> DeviceAuthorizationGrant? {
        guard let data = try? keychain.load(account: accountKey(for: deviceId)),
              let grant = try? JSONDecoder().decode(DeviceAuthorizationGrant.self, from: data)
        else {
            return nil
        }
        return grant
    }

    public func activeGrant(for deviceId: String, now: Date = Date()) -> DeviceAuthorizationGrant? {
        guard let grant = grant(for: deviceId), grant.isActive(at: now) else {
            return nil
        }
        return grant
    }

    public func revoke(deviceId: String) throws {
        try keychain.delete(account: accountKey(for: deviceId))
        lock.lock()
        index.remove(deviceId)
        lock.unlock()
    }

    public func authorizedDeviceIds() -> [String] {
        lock.lock()
        let snapshot = Array(index)
        lock.unlock()
        return snapshot.filter { activeGrant(for: $0) != nil }.sorted()
    }

    private func accountKey(for deviceId: String) -> String {
        "grant.\(deviceId)"
    }
}
