import Foundation

/// 本机白名单无头测试配置项（仅由 Mac 本机配置工作区与工程路径，远程只允许按 profile ID 触发，杜绝任意 Shell）。
public struct LocalTestProfileConfig: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var kind: HeadlessTestProfile
    public var enabled: Bool
    public var workspacePath: String?
    public var packageSubpath: String?
    public var projectSubpath: String?
    public var scheme: String?
    public var destination: String?

    public init(
        id: String,
        kind: HeadlessTestProfile,
        enabled: Bool,
        workspacePath: String? = nil,
        packageSubpath: String? = nil,
        projectSubpath: String? = nil,
        scheme: String? = nil,
        destination: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.enabled = enabled
        self.workspacePath = workspacePath
        self.packageSubpath = packageSubpath
        self.projectSubpath = projectSubpath
        self.scheme = scheme
        self.destination = destination
    }
}

/// 本机可持久化的控制与安全策略（独立于 Relay 配置，仅本机生效）。
public struct LocalPolicy: Codable, Equatable, Sendable {
    public var bonjourEnabled: Bool
    public var swiftpmEnabled: Bool
    public var xcodebuildEnabled: Bool
    public var defaultLeaseMinutes: Int
    public var autoLockOnLeaseExpiry: Bool
    public var defaultWorkspacePath: String?
    public var testProfiles: [LocalTestProfileConfig]

    public init(
        bonjourEnabled: Bool = true,
        swiftpmEnabled: Bool = true,
        xcodebuildEnabled: Bool = false,
        defaultLeaseMinutes: Int = 150,
        autoLockOnLeaseExpiry: Bool = false,
        defaultWorkspacePath: String? = nil,
        testProfiles: [LocalTestProfileConfig]? = nil
    ) {
        self.bonjourEnabled = bonjourEnabled
        self.swiftpmEnabled = swiftpmEnabled
        self.xcodebuildEnabled = xcodebuildEnabled
        self.defaultLeaseMinutes = min(max(defaultLeaseMinutes, 30), 240)
        self.autoLockOnLeaseExpiry = autoLockOnLeaseExpiry
        self.defaultWorkspacePath = defaultWorkspacePath
        self.testProfiles = testProfiles ?? Self.defaultProfiles(
            swiftpmEnabled: swiftpmEnabled,
            xcodebuildEnabled: xcodebuildEnabled,
            workspacePath: defaultWorkspacePath
        )
    }

    public static func defaultProfiles(
        swiftpmEnabled: Bool,
        xcodebuildEnabled: Bool,
        workspacePath: String?
    ) -> [LocalTestProfileConfig] {
        [
            LocalTestProfileConfig(
                id: HeadlessTestProfile.swiftpm.rawValue,
                kind: .swiftpm,
                enabled: swiftpmEnabled,
                workspacePath: workspacePath,
                packageSubpath: "apps/agent/swift"
            ),
            LocalTestProfileConfig(
                id: HeadlessTestProfile.xcodebuild.rawValue,
                kind: .xcodebuild,
                enabled: xcodebuildEnabled,
                workspacePath: workspacePath,
                projectSubpath: "apps/agent/native/sentinel-app/Sentry.xcodeproj",
                scheme: "Sentry",
                destination: "platform=macOS"
            ),
        ]
    }

    enum CodingKeys: String, CodingKey {
        case bonjourEnabled
        case swiftpmEnabled
        case xcodebuildEnabled
        case defaultLeaseMinutes
        case autoLockOnLeaseExpiry
        case defaultWorkspacePath
        case testProfiles
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let bonjour = try c.decodeIfPresent(Bool.self, forKey: .bonjourEnabled) ?? true
        let swiftpm = try c.decodeIfPresent(Bool.self, forKey: .swiftpmEnabled) ?? true
        let xcodebuild = try c.decodeIfPresent(Bool.self, forKey: .xcodebuildEnabled) ?? false
        let lease = try c.decodeIfPresent(Int.self, forKey: .defaultLeaseMinutes) ?? 150
        let autoLock = try c.decodeIfPresent(Bool.self, forKey: .autoLockOnLeaseExpiry) ?? false
        let workspace = try c.decodeIfPresent(String.self, forKey: .defaultWorkspacePath)
        let profiles = try c.decodeIfPresent([LocalTestProfileConfig].self, forKey: .testProfiles)
        self.init(
            bonjourEnabled: bonjour,
            swiftpmEnabled: swiftpm,
            xcodebuildEnabled: xcodebuild,
            defaultLeaseMinutes: lease,
            autoLockOnLeaseExpiry: autoLock,
            defaultWorkspacePath: workspace,
            testProfiles: profiles
        )
    }

    public func isTestProfileAllowed(_ profile: HeadlessTestProfile) -> Bool {
        switch profile {
        case .swiftpm:
            return swiftpmEnabled
        case .xcodebuild:
            return xcodebuildEnabled
        }
    }

    public func profileConfig(for profile: HeadlessTestProfile) -> LocalTestProfileConfig? {
        if var custom = testProfiles.first(where: { $0.id == profile.rawValue || $0.kind == profile }) {
            let trimmed = custom.workspacePath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if trimmed.isEmpty {
                custom.workspacePath = defaultWorkspacePath
            }
            return custom
        }
        return Self.defaultProfiles(
            swiftpmEnabled: swiftpmEnabled,
            xcodebuildEnabled: xcodebuildEnabled,
            workspacePath: defaultWorkspacePath
        ).first(where: { $0.kind == profile })
    }
}

public final class LocalPolicyStore: @unchecked Sendable {
    private let path: String
    private let fm: FileManager

    public init(path: String = RuntimePaths.localPolicyPath, fileManager: FileManager = .default) {
        self.path = path
        self.fm = fileManager
    }

    public func load() -> LocalPolicy {
        guard fm.fileExists(atPath: path),
              let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let decoded = try? JSONDecoder().decode(LocalPolicy.self, from: data)
        else {
            return LocalPolicy()
        }
        return decoded
    }

    public func save(_ policy: LocalPolicy) throws {
        var syncedProfiles = policy.testProfiles
        for idx in syncedProfiles.indices {
            switch syncedProfiles[idx].kind {
            case .swiftpm:
                syncedProfiles[idx].enabled = policy.swiftpmEnabled
            case .xcodebuild:
                syncedProfiles[idx].enabled = policy.xcodebuildEnabled
            }
        }
        let clamped = LocalPolicy(
            bonjourEnabled: policy.bonjourEnabled,
            swiftpmEnabled: policy.swiftpmEnabled,
            xcodebuildEnabled: policy.xcodebuildEnabled,
            defaultLeaseMinutes: policy.defaultLeaseMinutes,
            autoLockOnLeaseExpiry: policy.autoLockOnLeaseExpiry,
            defaultWorkspacePath: policy.defaultWorkspacePath,
            testProfiles: syncedProfiles
        )
        let directory = (path as NSString).deletingLastPathComponent
        try fm.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(clamped)
        let tempPath = path + ".tmp"
        try data.write(to: URL(fileURLWithPath: tempPath), options: .atomic)
        _ = chmod(tempPath, 0o600)
        if fm.fileExists(atPath: path) {
            try fm.removeItem(atPath: path)
        }
        try fm.moveItem(atPath: tempPath, toPath: path)
    }

    public func isProfileAllowed(_ profile: HeadlessTestProfile) -> Bool {
        load().isTestProfileAllowed(profile)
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
