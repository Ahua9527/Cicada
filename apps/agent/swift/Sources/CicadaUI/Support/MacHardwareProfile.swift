import CicadaCore
import Foundation

/// 向宿主应用（如 `OnboardingPermissionsSheet`）暴露 `CicadaUI` 的资产 Bundle，
/// 共享 `MacBookProSilkVeil`、`MacStudioCutout`、`MacMiniCutout` 透视机身资源。
public enum CicadaUIAssetBundle {
    public static var bundle: Bundle { .module }
}

public typealias MacHardwareProfile = CicadaCore.MacHardwareProfile

extension MacHardwareProfile.FormFactor {
    public var displayName: String {
        switch self {
        case .macBookPro: return "MacBook Pro"
        case .macBookAir: return "MacBook Air"
        case .macStudio: return "Mac Studio"
        case .macMini: return "Mac mini"
        case .desktopOther: return "Mac 台式机"
        }
    }

    public var assetName: String {
        switch self {
        case .macBookPro, .macBookAir:
            return "MacBookProSilkVeil"
        case .macStudio, .desktopOther:
            return "MacStudioCutout"
        case .macMini:
            return "MacMiniCutout"
        }
    }

    public var symbolName: String {
        switch self {
        case .macBookPro, .macBookAir:
            return "laptopcomputer"
        case .macStudio:
            return "macstudio"
        case .macMini:
            return "macmini"
        case .desktopOther:
            return "desktopcomputer"
        }
    }
}

extension MacHardwareProfile {
    public var displayName: String { formFactor.displayName }
    public var assetName: String { formFactor.assetName }
    public var symbolName: String { formFactor.symbolName }

    /// 控制中心 Bento 1 标题：笔记本显示「防合盖」，台式机显示「防休眠」。
    public var sleepTileTitle: String {
        isDesktop ? "防休眠" : "防合盖"
    }

    /// 控制中心 Bento 1 活跃文案。
    public var sleepTileActiveSubtitle: String {
        isDesktop ? "熄屏不休眠" : "合盖不休眠"
    }

    /// Onboarding Step 2 标题（2–4 字）。
    public var onboardingSleepTitle: String {
        isDesktop ? "熄屏运行" : "合盖运行"
    }

    /// Onboarding Step 2 副标题（≤ 20 字）。
    public var onboardingSleepSubtitle: String {
        isDesktop
            ? "显示器息屏也不休眠，后台任务不中断"
            : "合上屏幕也不休眠，后台任务不中断"
    }

    /// 引导中的锁屏自动守护开关。
    public var barkTriggerTitle: String {
        "锁屏时自动守护"
    }

    public var barkTriggerSubtitle: String {
        isDesktop
            ? "锁屏后，断电或断网会触发警报"
            : "锁屏后，合盖、断电或断网会触发警报"
    }
}
