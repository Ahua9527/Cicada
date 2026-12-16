import SwiftUI

/// Sentinel 运行状态枚举，供 StatusHeroCard/StatusBadge/NavRow 共用。
enum SentinelState {
    case running
    case warning
    case idle

    /// 状态标题（2–4 字）。
    var title: String {
        switch self {
        case .running: return "正在守护"
        case .warning: return "发现异常"
        case .idle: return "待命"
        }
    }

    /// 状态描述（≤ 20 字）。
    var description: String {
        switch self {
        case .running: return "离席守护已开启，正在保护你的电脑"
        case .warning: return "检测到异常活动，请查看提醒详情"
        case .idle: return "锁定电脑屏幕后自动开启离席守护"
        }
    }

    /// SF Symbol 名称。
    var systemImage: String {
        switch self {
        case .running: return "eye.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .idle: return "eye.slash"
        }
    }

    /// 状态徽章颜色。
    var badgeColor: Color {
        switch self {
        case .running: return .cicadaAccent
        case .warning: return .cicadaWarn
        case .idle: return .cicadaTextTertiary
        }
    }
}