import Foundation

public enum MacFormFactor: String, Codable, CaseIterable, Sendable {
    case macBookPro = "macbook_pro"
    case macStudio = "mac_studio"
    case macMini = "mac_mini"

    public var displayLabel: String {
        switch self {
        case .macBookPro: return "MacBook Pro"
        case .macStudio: return "Mac Studio"
        case .macMini: return "Mac mini"
        }
    }

    public var symbolName: String {
        switch self {
        case .macBookPro: return "laptopcomputer"
        case .macStudio: return "macstudio"
        case .macMini: return "macmini"
        }
    }

    public var cutoutResourceName: String {
        switch self {
        case .macBookPro: return "mbp_14_silk_cutout"
        case .macStudio: return "mac_studio_cutout"
        case .macMini: return "mac_mini_cutout"
        }
    }
}

public enum RouteChannel: String, Codable, CaseIterable, Sendable, Comparable {
    case lan
    case vpn
    case relay

    public var priority: Int {
        switch self {
        case .lan: return 0
        case .vpn: return 1
        case .relay: return 2
        }
    }

    public var label: String {
        switch self {
        case .lan: return "同网直连"
        case .vpn: return "专网直连"
        case .relay: return "远程连接"
        }
    }

    public static func < (lhs: RouteChannel, rhs: RouteChannel) -> Bool {
        lhs.priority < rhs.priority
    }
}

public enum ProtectionVisualMode: String, Codable, CaseIterable, Sendable {
    case awake = "awake"
    case privacyShield = "privacy_shield"
    case systemLock = "system_lock"

    public var label: String {
        switch self {
        case .awake: return "常亮"
        case .privacyShield: return "幕帘"
        case .systemLock: return "锁屏"
        }
    }
}

public enum ShieldMaterialTheme: String, Codable, CaseIterable, Sendable {
    case sheerSilk = "sheer_silk"
    case flutedGlass = "fluted_glass"
    case rainFog = "rain_fog"

    public var displayName: String {
        switch self {
        case .sheerSilk: return "日照白纱"
        case .flutedGlass: return "长虹玻璃"
        case .rainFog: return "擦雾雨窗"
        }
    }
}

public struct MacDeviceRecord: Codable, Equatable, Identifiable, Sendable {
    public var id: String { deviceId }

    public let deviceId: String
    public var displayName: String
    public var formFactor: MacFormFactor
    public var publicKeyFingerprint: String
    public var lanEndpoint: URL?
    public var vpnEndpoint: URL?
    public var relayEndpoint: URL?
    public internal(set) var relayManagedByMac: Bool
    public var isOnline: Bool
    public var authorizationExpired: Bool
    public var activeRoute: RouteChannel
    public var latencyMs: Int?
    public var protectionMode: ProtectionVisualMode
    public var shieldTheme: ShieldMaterialTheme
    public var leaseMinutes: Int
    public var lidCloseGuardEnabled: Bool
    public var sentryArmed: Bool
    public var sentryAlarming: Bool
    public var lastSeenAt: Date

    public init(
        deviceId: String,
        displayName: String,
        formFactor: MacFormFactor,
        publicKeyFingerprint: String,
        lanEndpoint: URL? = nil,
        vpnEndpoint: URL? = nil,
        relayEndpoint: URL? = nil,
        relayManagedByMac: Bool = false,
        isOnline: Bool = false,
        authorizationExpired: Bool = false,
        activeRoute: RouteChannel = .relay,
        latencyMs: Int? = nil,
        protectionMode: ProtectionVisualMode = .awake,
        shieldTheme: ShieldMaterialTheme = .sheerSilk,
        leaseMinutes: Int = 120,
        lidCloseGuardEnabled: Bool = true,
        sentryArmed: Bool = false,
        sentryAlarming: Bool = false,
        lastSeenAt: Date = Date()
    ) {
        self.deviceId = deviceId
        self.displayName = displayName
        self.formFactor = formFactor
        self.publicKeyFingerprint = publicKeyFingerprint
        self.lanEndpoint = lanEndpoint
        self.vpnEndpoint = vpnEndpoint
        self.relayEndpoint = relayEndpoint
        self.relayManagedByMac = relayManagedByMac
        self.isOnline = isOnline
        self.authorizationExpired = authorizationExpired
        self.activeRoute = activeRoute
        self.latencyMs = latencyMs
        self.protectionMode = protectionMode
        self.shieldTheme = shieldTheme
        self.leaseMinutes = leaseMinutes
        self.lidCloseGuardEnabled = lidCloseGuardEnabled
        self.sentryArmed = sentryArmed
        self.sentryAlarming = sentryAlarming
        self.lastSeenAt = lastSeenAt
    }

    private enum CodingKeys: String, CodingKey {
        case deviceId, displayName, formFactor, publicKeyFingerprint
        case lanEndpoint, vpnEndpoint, relayEndpoint, relayManagedByMac
        case isOnline, authorizationExpired, activeRoute, latencyMs
        case protectionMode, shieldTheme, leaseMinutes
        case lidCloseGuardEnabled, sentryArmed, sentryAlarming
        case lastSeenAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.deviceId = try c.decode(String.self, forKey: .deviceId)
        self.displayName = try c.decode(String.self, forKey: .displayName)
        self.formFactor = try c.decode(MacFormFactor.self, forKey: .formFactor)
        self.publicKeyFingerprint = try c.decode(String.self, forKey: .publicKeyFingerprint)
        self.lanEndpoint = try c.decodeIfPresent(URL.self, forKey: .lanEndpoint)
        self.vpnEndpoint = try c.decodeIfPresent(URL.self, forKey: .vpnEndpoint)
        self.relayEndpoint = try c.decodeIfPresent(URL.self, forKey: .relayEndpoint)
        self.relayManagedByMac = try c.decodeIfPresent(Bool.self, forKey: .relayManagedByMac) ?? false
        self.isOnline = try c.decodeIfPresent(Bool.self, forKey: .isOnline) ?? false
        self.authorizationExpired = try c.decodeIfPresent(Bool.self, forKey: .authorizationExpired) ?? false
        self.activeRoute = try c.decodeIfPresent(RouteChannel.self, forKey: .activeRoute) ?? .relay
        self.latencyMs = try c.decodeIfPresent(Int.self, forKey: .latencyMs)
        self.protectionMode = try c.decodeIfPresent(ProtectionVisualMode.self, forKey: .protectionMode) ?? .awake
        self.shieldTheme = try c.decodeIfPresent(ShieldMaterialTheme.self, forKey: .shieldTheme) ?? .sheerSilk
        self.leaseMinutes = try c.decodeIfPresent(Int.self, forKey: .leaseMinutes) ?? 120
        self.lidCloseGuardEnabled = try c.decodeIfPresent(Bool.self, forKey: .lidCloseGuardEnabled) ?? true
        self.sentryArmed = try c.decodeIfPresent(Bool.self, forKey: .sentryArmed) ?? false
        self.sentryAlarming = try c.decodeIfPresent(Bool.self, forKey: .sentryAlarming) ?? false
        self.lastSeenAt = try c.decodeIfPresent(Date.self, forKey: .lastSeenAt) ?? Date()
    }
}

/// 多 Mac 设备目录（iOS 主控端唯一设备状态源，支持 JSON 磁盘持久化）。
public final class DeviceDirectory: @unchecked Sendable {
    private struct PersistedState: Codable {
        let orderedIds: [String]
        let selectedDeviceId: String?
        let records: [MacDeviceRecord]
    }

    private let lock = NSLock()
    private let ioLock = NSLock()
    private let storageURL: URL?
    private var records: [String: MacDeviceRecord] = [:]
    private var orderedIds: [String] = []
    private var selectedDeviceId: String?

    public init(initialDevices: [MacDeviceRecord] = [], storageURL: URL? = nil) {
        self.storageURL = storageURL
        if let storageURL, let loaded = Self.loadState(from: storageURL) {
            for device in loaded.records {
                records[device.deviceId] = device
            }
            orderedIds = loaded.orderedIds.filter { records[$0] != nil }
            for device in loaded.records where !orderedIds.contains(device.deviceId) {
                orderedIds.append(device.deviceId)
            }
            selectedDeviceId = loaded.selectedDeviceId.flatMap { records[$0] != nil ? $0 : nil } ?? orderedIds.first
        } else {
            for device in initialDevices {
                records[device.deviceId] = device
                orderedIds.append(device.deviceId)
            }
            selectedDeviceId = initialDevices.first?.deviceId
        }
    }

    public static func defaultStorageURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Cicada", isDirectory: true).appendingPathComponent("devices.json")
    }

    public static func persistent(storageURL: URL = defaultStorageURL()) -> DeviceDirectory {
        DeviceDirectory(initialDevices: [], storageURL: storageURL)
    }

    public var allDevices: [MacDeviceRecord] {
        lock.lock()
        defer { lock.unlock() }
        return orderedIds.compactMap { records[$0] }
    }

    public var activeDevice: MacDeviceRecord? {
        lock.lock()
        defer { lock.unlock() }
        if let selectedDeviceId, let match = records[selectedDeviceId] {
            return match
        }
        return orderedIds.first.flatMap { records[$0] }
    }

    public func device(for deviceId: String) -> MacDeviceRecord? {
        lock.lock()
        defer { lock.unlock() }
        return records[deviceId]
    }

    public func upsert(_ device: MacDeviceRecord) {
        ioLock.lock()
        defer { ioLock.unlock() }
        lock.lock()
        if records[device.deviceId] == nil {
            orderedIds.append(device.deviceId)
        }
        records[device.deviceId] = device
        if selectedDeviceId == nil {
            selectedDeviceId = device.deviceId
        }
        let snapshot = makePersistedStateLocked()
        lock.unlock()
        saveStateIfConfigured(snapshot)
    }

    public func remove(deviceId: String) {
        ioLock.lock()
        defer { ioLock.unlock() }
        lock.lock()
        records.removeValue(forKey: deviceId)
        orderedIds.removeAll { $0 == deviceId }
        if selectedDeviceId == deviceId {
            selectedDeviceId = orderedIds.first
        }
        let snapshot = makePersistedStateLocked()
        lock.unlock()
        saveStateIfConfigured(snapshot)
    }

    @discardableResult
    public func select(deviceId: String) -> Bool {
        ioLock.lock()
        defer { ioLock.unlock() }
        lock.lock()
        guard records[deviceId] != nil else {
            lock.unlock()
            return false
        }
        selectedDeviceId = deviceId
        let snapshot = makePersistedStateLocked()
        lock.unlock()
        saveStateIfConfigured(snapshot)
        return true
    }

    public func update(deviceId: String, _ mutate: (inout MacDeviceRecord) -> Void) {
        ioLock.lock()
        defer { ioLock.unlock() }
        lock.lock()
        guard var current = records[deviceId] else {
            lock.unlock()
            return
        }
        mutate(&current)
        records[deviceId] = current
        let snapshot = makePersistedStateLocked()
        lock.unlock()
        saveStateIfConfigured(snapshot)
    }

    private func makePersistedStateLocked() -> PersistedState {
        PersistedState(
            orderedIds: orderedIds,
            selectedDeviceId: selectedDeviceId,
            records: orderedIds.compactMap { records[$0] }
        )
    }

    private func saveStateIfConfigured(_ state: PersistedState) {
        guard let storageURL else { return }
        do {
            let dir = storageURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(state)
            #if os(iOS)
            try data.write(to: storageURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            #else
            try data.write(to: storageURL, options: [.atomic])
            #endif
        } catch {
            // 持久化失败不崩溃，保持内存目录可用。
        }
    }

    private static func loadState(from url: URL) -> PersistedState? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(PersistedState.self, from: data)
    }
}
