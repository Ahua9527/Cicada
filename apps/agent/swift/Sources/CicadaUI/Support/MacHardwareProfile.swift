import Foundation
#if canImport(IOKit.ps)
import IOKit.ps
#endif

/// 向宿主应用（如 `OnboardingPermissionsSheet`）暴露 `CicadaUI` 的资产 Bundle，
/// 共享 `MacBookProSilkVeil`、`MacStudioCutout`、`MacMiniCutout` 透视机身资源。
public enum CicadaUIAssetBundle {
    public static var bundle: Bundle { .module }
}

/// 自动识别当前 Mac 的硬件形态（MacBook Pro / MacBook Air / Mac Studio / Mac mini / 台式机），
/// 驱动 Onboarding 引导页与主控制中心展示匹配的机身透视剪影与文案（如笔记本「防合盖」vs 台式机「防休眠」）。
public struct MacHardwareProfile: Equatable, Hashable, Sendable {
    public enum FormFactor: String, CaseIterable, Equatable, Hashable, Sendable {
        case macBookPro
        case macBookAir
        case macStudio
        case macMini
        case desktopOther

        public var isDesktop: Bool {
            switch self {
            case .macBookPro, .macBookAir:
                return false
            case .macStudio, .macMini, .desktopOther:
                return true
            }
        }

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

        /// 与 iOS `MacFormFactor` 对齐的配对二维码 `model=` 参数值。
        public var pairingModelTag: String {
            switch self {
            case .macBookPro, .macBookAir:
                return "macbook_pro"
            case .macStudio, .desktopOther:
                return "mac_studio"
            case .macMini:
                return "mac_mini"
            }
        }
    }

    public let formFactor: FormFactor
    public let modelIdentifier: String
    public let hasBuiltInBattery: Bool

    public init(formFactor: FormFactor, modelIdentifier: String, hasBuiltInBattery: Bool) {
        self.formFactor = formFactor
        self.modelIdentifier = modelIdentifier
        self.hasBuiltInBattery = hasBuiltInBattery
    }

    public var isDesktop: Bool { formFactor.isDesktop }
    public var displayName: String { formFactor.displayName }
    public var assetName: String { formFactor.assetName }
    public var symbolName: String { formFactor.symbolName }
    public var pairingModelTag: String { formFactor.pairingModelTag }

    /// 控制中心 Bento 1 标题：笔记本显示「防合盖」，台式机显示「防休眠」。
    public var sleepTileTitle: String {
        isDesktop ? "防休眠" : "防合盖"
    }

    /// 控制中心 Bento 1 活跃文案。
    public var sleepTileActiveSubtitle: String {
        isDesktop ? "熄屏保持运行" : "合盖保持唤醒"
    }

    /// Onboarding Step 2 标题。
    public var onboardingSleepTitle: String {
        isDesktop ? "熄屏持续运行" : "合盖持续运行"
    }

    /// Onboarding Step 2 副标题。
    public var onboardingSleepSubtitle: String {
        isDesktop
            ? "即使显示器息屏，AI Agent、自动化构建与远端连接仍持续活跃"
            : "合上笔记本盖后仍保持系统与网络活跃，不中断自动化构建与远程控制"
    }

    /// 告警配置与 Sentry 触发器标题。
    public var barkTriggerTitle: String {
        isDesktop ? "电源与外设异动告警" : "合盖与电源异动告警"
    }

    public var barkTriggerSubtitle: String {
        isDesktop
            ? "检测到断电、网络中断或未经授权的唤醒时立即推送 Bark 告警"
            : "检测到非本人合盖、拔掉电源或断网时立即推送 Bark 告警"
    }

    /// 探测本机真实硬件形态（带内存缓存，避免重复 syscall）。
    public static let current: MacHardwareProfile = detectCurrent()

    public static func detectCurrent() -> MacHardwareProfile {
        let identifier = readSysctlString("hw.model")
        let hasBattery = detectInternalBattery()
        return classify(modelIdentifier: identifier, hasBuiltInBattery: hasBattery)
    }

    /// 纯函数分类器（覆盖 Apple Silicon `Mac14,x` / `Mac15,x` / `Mac16,x` 与 Intel `MacBookPro*` / `Macmini*` 标识）。
    public static func classify(modelIdentifier: String?, hasBuiltInBattery: Bool) -> MacHardwareProfile {
        let raw = (modelIdentifier ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = raw.lowercased()

        // 1. 显式型号前缀匹配（覆盖所有 Intel 与部分命名明确的型号）
        if lower.hasPrefix("macbookpro") {
            return MacHardwareProfile(formFactor: .macBookPro, modelIdentifier: raw, hasBuiltInBattery: true)
        }
        if lower.hasPrefix("macbookair") || lower.hasPrefix("macbook") {
            return MacHardwareProfile(formFactor: .macBookAir, modelIdentifier: raw, hasBuiltInBattery: true)
        }
        if lower.hasPrefix("macmini") {
            return MacHardwareProfile(formFactor: .macMini, modelIdentifier: raw, hasBuiltInBattery: false)
        }
        if lower.hasPrefix("macstudio") {
            return MacHardwareProfile(formFactor: .macStudio, modelIdentifier: raw, hasBuiltInBattery: false)
        }
        if lower.hasPrefix("imac") || lower.hasPrefix("macpro") {
            return MacHardwareProfile(formFactor: .desktopOther, modelIdentifier: raw, hasBuiltInBattery: false)
        }

        // 2. Apple Silicon 统一 `MacXX,Y` 编号映射（M1 Studio / M2 / M3 / M4 系列）
        let appleSiliconMap: [String: FormFactor] = [
            // Mac Studio (M1 Max/Ultra, M2 Max/Ultra, M4 Max / M3 Ultra)
            "mac13,1": .macStudio,
            "mac13,2": .macStudio,
            "mac14,13": .macStudio,
            "mac14,14": .macStudio,
            "mac15,14": .macStudio,
            "mac16,9": .macStudio,
            // Mac mini (M2, M2 Pro, M4, M4 Pro)
            "mac14,3": .macMini,
            "mac14,12": .macMini,
            "mac16,10": .macMini,
            "mac16,11": .macMini,
            // MacBook Air (M2 13/15, M3 13/15, M4 13/15)
            "mac14,2": .macBookAir,
            "mac14,15": .macBookAir,
            "mac15,12": .macBookAir,
            "mac15,13": .macBookAir,
            "mac16,12": .macBookAir,
            "mac16,13": .macBookAir,
            // MacBook Pro (M2/M3/M4 13/14/16)
            "mac14,5": .macBookPro,
            "mac14,6": .macBookPro,
            "mac14,7": .macBookPro,
            "mac14,9": .macBookPro,
            "mac14,10": .macBookPro,
            "mac15,3": .macBookPro,
            "mac15,6": .macBookPro,
            "mac15,7": .macBookPro,
            "mac15,8": .macBookPro,
            "mac15,9": .macBookPro,
            "mac15,10": .macBookPro,
            "mac15,11": .macBookPro,
            "mac16,1": .macBookPro,
            "mac16,5": .macBookPro,
            "mac16,6": .macBookPro,
            "mac16,7": .macBookPro,
            "mac16,8": .macBookPro,
            // iMac / Mac Pro
            "mac14,8": .desktopOther,
            "mac15,4": .desktopOther,
            "mac15,5": .desktopOther,
            "mac16,2": .desktopOther,
            "mac16,3": .desktopOther,
        ]
        if let mapped = appleSiliconMap[lower] {
            return MacHardwareProfile(
                formFactor: mapped,
                modelIdentifier: raw,
                hasBuiltInBattery: !mapped.isDesktop
            )
        }

        // 3. 未来新机型兜底：依赖 IOKit 内置电池检测区分笔记本与台式机
        if hasBuiltInBattery {
            return MacHardwareProfile(formFactor: .macBookPro, modelIdentifier: raw.isEmpty ? "MacBook" : raw, hasBuiltInBattery: true)
        }
        return MacHardwareProfile(formFactor: .macStudio, modelIdentifier: raw.isEmpty ? "Mac" : raw, hasBuiltInBattery: false)
    }

    private static func readSysctlString(_ key: String) -> String? {
        var size: Int = 0
        guard sysctlbyname(key, nil, &size, nil, 0) == 0, size > 0 else {
            return nil
        }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(key, &buffer, &size, nil, 0) == 0 else {
            return nil
        }
        return String(cString: buffer)
    }

    private static func detectInternalBattery() -> Bool {
        #if canImport(IOKit.ps)
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef]
        else {
            return false
        }
        for source in sources {
            guard let desc = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any],
                  let type = desc[kIOPSTypeKey as String] as? String
            else { continue }
            if type == (kIOPSInternalBatteryType as String) {
                return true
            }
        }
        return false
        #else
        return false
        #endif
    }
}
