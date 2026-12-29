import Foundation

/// Cicada 的防护层配置。
public struct SentryConfiguration: Codable, Equatable, Hashable {
    public var sentryTriggersLidEnabled: Bool
    public var sentryTriggersInternetEnabled: Bool
    public var sentryTriggersPowerEnabled: Bool

    public var sentryAlarmsSoundsEnabled: Bool
    public var sentryAlarmsNotificationType: NotificationType
    public var sentryNotificationConfigBark: NotificationConfiguration_Bark
    public var sentryRecordingEnabled: Bool
    public var sentryRecordingDevice: String?

    public enum NotificationType: String, Codable, Equatable, Hashable {
        case none
        case bark
    }

    public struct NotificationConfiguration_Bark: Codable, Equatable, Hashable {
        public var endpoint: String

        public init(endpoint: String = "") {
            self.endpoint = endpoint
        }
    }

    public init(
        sentryTriggersLidEnabled: Bool = false,
        sentryTriggersInternetEnabled: Bool = false,
        sentryTriggersPowerEnabled: Bool = false,
        sentryAlarmsSoundsEnabled: Bool = false,
        sentryAlarmsNotificationType: NotificationType = .none,
        sentryNotificationConfigBark: NotificationConfiguration_Bark = .init(),
        sentryRecordingEnabled: Bool = false,
        sentryRecordingDevice: String? = nil
    ) {
        self.sentryTriggersLidEnabled = sentryTriggersLidEnabled
        self.sentryTriggersInternetEnabled = sentryTriggersInternetEnabled
        self.sentryTriggersPowerEnabled = sentryTriggersPowerEnabled
        self.sentryAlarmsSoundsEnabled = sentryAlarmsSoundsEnabled
        self.sentryAlarmsNotificationType = sentryAlarmsNotificationType
        self.sentryNotificationConfigBark = sentryNotificationConfigBark
        self.sentryRecordingEnabled = sentryRecordingEnabled
        self.sentryRecordingDevice = sentryRecordingDevice
    }

    // MARK: - 计算属性（从现有 SentryConfigurationManager 提取）

    /// 是否有任意触发器已启用。
    public var hasTriggerEnabled: Bool {
        enabledTriggerCount > 0
    }

    /// 引导页、控制中心和单次守护共用同一组机型适用的触发条件。
    public mutating func setDefaultTriggers(enabled: Bool) {
        sentryTriggersLidEnabled = enabled && !MacHardwareProfile.current.isDesktop
        sentryTriggersPowerEnabled = enabled
        sentryTriggersInternetEnabled = enabled
    }

    /// 已启用的触发器数量（lid / internet / power）。
    public var enabledTriggerCount: Int {
        var count = 0
        if sentryTriggersLidEnabled { count += 1 }
        if sentryTriggersInternetEnabled { count += 1 }
        if sentryTriggersPowerEnabled { count += 1 }
        return count
    }

    /// Bark 推送地址是否为合法的 http(s) 绝对 URL（含非空主机名）。
    public var hasValidBarkEndpoint: Bool {
        let trimmed = sentryNotificationConfigBark.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let comps = URLComponents(string: trimmed),
              let scheme = comps.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = comps.host, !host.isEmpty
        else {
            return false
        }
        return true
    }

    /// 是否有真正可用的通知方式已配置（本机告警音，或已填有效地址的 Bark 推送）。
    public var hasNotificationEnabled: Bool {
        sentryAlarmsSoundsEnabled || (sentryAlarmsNotificationType == .bark && hasValidBarkEndpoint)
    }

    /// 当前实际启用的触发条件中文摘要（自动适配机型，台式机不展示「合盖」）。
    public var activeTriggersSummary: String {
        activeTriggersSummary(isDesktop: MacHardwareProfile.current.isDesktop)
    }

    public func activeTriggersSummary(isDesktop: Bool) -> String {
        var items: [String] = []
        if sentryTriggersLidEnabled && !isDesktop {
            items.append("合盖")
        }
        if sentryTriggersPowerEnabled {
            items.append("断电")
        }
        if sentryTriggersInternetEnabled {
            items.append("断网")
        }
        guard !items.isEmpty else {
            return "未开启报警触发条件，可在设置中按需开启"
        }
        if items.count == 1 {
            return "\(items[0])将立即报警"
        }
        let leading = items.dropLast().joined(separator: "、")
        return "\(leading)或\(items.last!)将立即报警"
    }

    /// 是否已启用录像。
    public var hasRecordingEnabled: Bool {
        sentryRecordingEnabled
    }

    /// 是否满足激活条件（触发器 + 通知都就绪）。
    public var canActivate: Bool {
        hasTriggerEnabled && hasNotificationEnabled
    }
}
