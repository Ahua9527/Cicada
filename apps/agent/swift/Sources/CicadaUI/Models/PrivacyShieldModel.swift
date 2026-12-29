import Foundation

/// Privacy Shield 三大物理光学材质主题。
public enum PrivacyShieldTheme: String, CaseIterable, Codable, Identifiable, Sendable {
    /// 日照透光白纱，可从中间拉开至半屏。
    case sheerSilk = "sheer_silk"
    /// 长虹玻璃，指针拂过时各片绕竖直中轴旋转。
    case flutedGlass = "fluted_glass"
    /// 交互擦雾雨窗（水汽结雾 + 雨痕微珠 + 指尖擦雾 4 秒自动复愈）
    case rainFog = "rain_fog"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .sheerSilk: return "日照白纱"
        case .flutedGlass: return "长虹玻璃"
        case .rainFog: return "擦雾雨窗"
        }
    }

    public var shortSubtitle: String {
        switch self {
        case .sheerSilk: return "柔光微风白纱，持续遮蔽桌面内容"
        case .flutedGlass: return "竖纹长虹棱镜，持续防窥保护"
        case .rainFog: return "水雾雨窗遮挡，擦拭雾面自动复原"
        }
    }

    public var unlockPrompt: String {
        switch self {
        case .sheerSilk: return "轻触指纹即可解除幕帘"
        case .flutedGlass: return "轻触指纹即可恢复清晰"
        case .rainFog: return "轻触指纹即可散去水雾"
        }
    }
}

public enum SolarSlot: String, CaseIterable, Codable, Identifiable, Sendable {
    case auto, dawn, noon, sunset, night

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .auto: return "实时"
        case .dawn: return "清晨"
        case .noon: return "正午"
        case .sunset: return "日落"
        case .night: return "月夜"
        }
    }
}

public enum WindMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case gentle, gust, still

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .gentle: return "微风"
        case .gust: return "阵风"
        case .still: return "静风"
        }
    }

    public var next: WindMode {
        switch self {
        case .gentle: return .gust
        case .gust: return .still
        case .still: return .gentle
        }
    }
}

public enum FlutedFinish: String, CaseIterable, Codable, Identifiable, Sendable {
    case ice, bronze, obsidian

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .ice: return "冰晶白"
        case .bronze: return "暖烟茶"
        case .obsidian: return "极夜灰"
        }
    }
}

public enum FlutedVoltage: String, CaseIterable, Codable, Identifiable, Sendable {
    case v12, v24, v48

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .v12: return "12V 轻雾"
        case .v24: return "24V 长虹"
        case .v48: return "48V 乳白"
        }
    }

    public var blurRadius: Double {
        switch self {
        case .v12: return 8
        case .v24: return 15
        case .v48: return 28
        }
    }

    public var next: FlutedVoltage {
        switch self {
        case .v24: return .v48
        case .v48: return .v12
        case .v12: return .v24
        }
    }
}

public enum RainClimate: String, CaseIterable, Codable, Identifiable, Sendable {
    case rain, cafe, frost

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .rain: return "雨夜微雾"
        case .cafe: return "暖室蒸汽"
        case .frost: return "晨露霜花"
        }
    }
}

/// 实时太阳方位角/高度角光学参数（供日照白纱与单元测试共用）。
public struct SolarLighting: Equatable, Sendable {
    public let resolvedHour: Double
    public let sunX: Double      // 0.0 ... 1.0
    public let sunY: Double      // 0.0 ... 1.0
    public let beamDegrees: Double
    public let isNight: Bool
    public let isGolden: Bool
    public let isWest: Bool

    public static func compute(
        slot: SolarSlot,
        date: Date = Date(),
        calendar: Calendar = .current
    ) -> SolarLighting {
        let comps = calendar.dateComponents([.hour, .minute], from: date)
        let liveHour = Double(comps.hour ?? 12) + Double(comps.minute ?? 0) / 60.0
        let hour: Double
        switch slot {
        case .auto: hour = liveHour
        case .dawn: hour = 7.53
        case .noon: hour = 12.72
        case .sunset: hour = 17.78
        case .night: hour = 22.25
        }

        let isNight = hour < 5.75 || hour >= 19.25
        let isGolden = !isNight && (hour < 8.6 || hour >= 16.0)
        let isWest = hour >= 12.5
        let dayProgress = max(0, min(1, (hour - 6.0) / 12.5))
        let sunX = isNight ? 0.78 : (0.12 + dayProgress * 0.76)
        let sunY = isNight ? 0.16 : (0.34 - sin(dayProgress * .pi) * 0.28)
        let beamDeg = isNight ? 215.0 : (126.0 + dayProgress * 108.0)

        return SolarLighting(
            resolvedHour: hour,
            sunX: sunX,
            sunY: sunY,
            beamDegrees: beamDeg,
            isNight: isNight,
            isGolden: isGolden,
            isWest: isWest
        )
    }
}

/// 指尖擦雾记录点（归一化坐标 0...1，便于多屏分辨率适配）。
public struct FogWipePoint: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let x: Double
    public let y: Double
    public let radius: Double

    public init(id: UUID = UUID(), x: Double, y: Double, radius: Double = 78) {
        self.id = id
        self.x = x
        self.y = y
        self.radius = radius
    }
}

/// 幕帘可见并不代表本机输入已被过滤。只有宿主确认过滤器生效后才允许远端操作。
public enum PrivacyShieldInputMode: Equatable, Sendable {
    case inactive
    case localInteractive
    case remote
    /// 远程输入过滤失败，允许本机验证和锁屏，但不允许透视。
    case localOnly(String)
    case authenticating
    case suspended

    public var allowsLocalControls: Bool {
        switch self {
        case .localInteractive, .localOnly: return true
        default: return false
        }
    }

    var statusText: String {
        switch self {
        case .inactive: return "正在开启幕帘"
        case .localInteractive, .remote: return "幕帘已开启"
        case .localOnly: return "仅本机遮挡"
        case .authenticating: return "正在验证身份"
        case .suspended: return "远程操作已暂停"
        }
    }
}

/// 隐私幕帘身份验证结果：区分认证成功、用户主动取消与真实认证失败。
public enum PrivacyShieldAuthOutcome: Equatable, Sendable {
    case authenticated
    case cancelled
    case failed(String?)
}

/// Privacy Shield 全局状态模型（由 AppModel 持有，服务控制仪、菜单栏与全屏幕帘窗口）。
@MainActor
public final class PrivacyShieldModel: ObservableObject {
    @Published public private(set) var isEngaged: Bool = false
    public var prefersLocalInteraction: Bool { inputMode == .localInteractive }
    @Published public var inputMode: PrivacyShieldInputMode = .inactive
    @Published public var activeTheme: PrivacyShieldTheme = .sheerSilk
    @Published public var isThemeHubOpen: Bool = false

    /// 是否可以穿过材质查看。底层桌面始终不接收本机输入。
    public var allowsDesktopReveal: Bool {
        guard isEngaged, !isUnlocking, !isThemeHubOpen else { return false }
        return inputMode == .localInteractive || inputMode == .remote
    }

    // 日照白纱参数
    @Published public var solarSlot: SolarSlot = .auto
    @Published public var windMode: WindMode = .gentle

    // 长虹玻璃参数
    @Published public var flutedFinish: FlutedFinish = .ice
    @Published public var flutedVoltage: FlutedVoltage = .v24

    // 擦雾雨窗参数
    @Published public var rainClimate: RainClimate = .rain
    /// 保留只读数组以兼容既有调用与单测；不再直接 `@Published`，避免擦雾拖动每 26px 触发全屏 SwiftUI 重建。
    public private(set) var wipePoints: [FogWipePoint] = []
    /// 仅在 `empty ↔ non-empty` 状态翻转时发布变更，消除擦雾期间多屏 SwiftUI 重绘风暴。
    @Published public private(set) var hasActiveWipes: Bool = false

    /// 最近一次解锁失败提示与连续失败次数（达上限后自动升级系统锁屏防试探）。
    @Published public var authErrorMessage: String?
    @Published public private(set) var failedUnlockAttempts: Int = 0
    /// 跨多块显示器共享的解锁并发锁：避免副屏与主屏同时发起两个 `LAContext` 认证导致重复扣次或弹窗打架。
    @Published public private(set) var isUnlocking: Bool = false
    public let maxFailedUnlocksBeforeEscalation: Int

    @Published public var environment = ShieldEnvironment(.clock)
    public var supportsWeatherKit = false
    public var onRequestWeather: (() -> Void)?
    public var onStopWeather: (() -> Void)?

    public func selectScene(_ scene: ShieldScene) {
        onStopWeather?()
        environment = ShieldEnvironment(scene)
        clearWipes()
    }

    /// 宿主挂载钩子：开启/关闭全屏无边框窗口。
    public var onEngageChanged: ((Bool) -> Void)?
    /// 缺少本机输入权限时，由宿主提供系统设置入口。
    public var onOpenControlSettings: (() -> Void)?
    /// 宿主挂载钩子：带细粒度结果的 Touch ID / 系统认证（优先于 `onAuthenticateUnlock`，取消不计入失败次数）。
    public var onAuthenticateUnlockOutcome: (() async -> PrivacyShieldAuthOutcome)?
    /// 宿主挂载钩子：Touch ID / 系统认证（返回 true 即解除幕帘，兼容旧调用与单元测试）。
    public var onAuthenticateUnlock: (() async -> Bool)?
    /// 宿主挂载钩子：升级至真实系统锁屏（⌘⌃Q）。
    public var onEscalateToSystemLock: (() -> Void)?

    private var healTask: Task<Void, Never>?
    private var healDeadlineUptimeNs: UInt64 = 0
    private var unlockID: UUID?
    private let autoHealNanoseconds: UInt64

    public init(autoHealNanoseconds: UInt64 = 4_200_000_000, maxFailedUnlocksBeforeEscalation: Int = 3) {
        self.autoHealNanoseconds = autoHealNanoseconds
        self.maxFailedUnlocksBeforeEscalation = max(1, maxFailedUnlocksBeforeEscalation)
    }

    /// 所有入口共用同一幕帘，宿主根据系统权限接管本机输入。
    public func engage(theme: PrivacyShieldTheme? = nil) {
        if let theme {
            activeTheme = theme
        }
        if isEngaged {
            onEngageChanged?(true)
            return
        }
        authErrorMessage = nil
        failedUnlockAttempts = 0
        isThemeHubOpen = false
        isEngaged = true
        onEngageChanged?(true)
    }

    /// 解除 Privacy Shield（停止后台天气轮询但保留未过期的实况缓存，避免每次重新开启重复请求定位与 WeatherKit）。
    public func disengage() {
        cancelUnlock()
        inputMode = .inactive
        if environment.scene == .live {
            onStopWeather?()
        }
        healTask?.cancel()
        healTask = nil
        healDeadlineUptimeNs = 0
        wipePoints = []
        if hasActiveWipes {
            hasActiveWipes = false
        }
        isThemeHubOpen = false
        authErrorMessage = nil
        failedUnlockAttempts = 0
        isEngaged = false
        onEngageChanged?(false)
    }

    public func toggle() {
        if isEngaged {
            Task { await requestUnlock() }
        } else {
            engage()
        }
    }

    /// 生物识别或系统密码鉴权成功后立即解除幕帘。
    public func completeAuthenticatedUnlock() {
        disengage()
    }

    /// 记录一次鉴权失败；连续失败达阈值时自动升级真实系统锁屏防试探。
    public func recordFailedUnlockAttempt(reason: String? = nil) {
        failedUnlockAttempts += 1
        if failedUnlockAttempts >= maxFailedUnlocksBeforeEscalation, let escalate = onEscalateToSystemLock {
            // 只有宿主确认 macOS 已接管屏幕后才能撤帘。
            escalate()
        } else {
            let left = max(0, maxFailedUnlocksBeforeEscalation - failedUnlockAttempts)
            let prefix = reason ?? "验证未通过"
            authErrorMessage = "\(prefix)，还可试 \(left) 次"
        }
    }

    /// 通过宿主 Touch ID / 密码鉴权后解除幕帘；主动取消不计入失败次数，仅真实失败达阈值时自动升级真实系统锁屏。
    public func requestUnlock(then afterUnlock: (() -> Void)? = nil) async {
        guard isEngaged, !isUnlocking, unlockID == nil, inputMode != .suspended else { return }
        isUnlocking = true
        let id = UUID()
        unlockID = id
        defer {
            if unlockID == id {
                unlockID = nil
            }
            isUnlocking = false
        }

        authErrorMessage = nil
        if let authenticateOutcome = onAuthenticateUnlockOutcome {
            let outcome = await authenticateOutcome()
            guard unlockID == id, isEngaged else { return }
            switch outcome {
            case .authenticated:
                completeAuthenticatedUnlock()
                afterUnlock?()
            case .cancelled:
                authErrorMessage = nil
            case .failed(let reason):
                recordFailedUnlockAttempt(reason: reason)
            }
            return
        }
        guard let authenticate = onAuthenticateUnlock else {
            authErrorMessage = "无法验证身份，请直接锁屏"
            return
        }
        let ok = await authenticate()
        guard unlockID == id, isEngaged else { return }
        if ok {
            completeAuthenticatedUnlock()
            afterUnlock?()
        } else {
            recordFailedUnlockAttempt()
        }
    }

    /// 关闭、切换登录会话或取消系统验证后，不再接受旧回调。
    public func cancelUnlock() {
        unlockID = nil
    }

    /// 记录一次指尖擦雾点并重置自动复雾计时器。
    public func appendWipePoint(normalizedX: Double, normalizedY: Double, radius: Double = 78) {
        let clampedX = max(0, min(1, normalizedX))
        let clampedY = max(0, min(1, normalizedY))
        if let last = wipePoints.last {
            let dx = (clampedX - last.x) * 1440
            let dy = (clampedY - last.y) * 900
            if hypot(dx, dy) < 26 { return }
        }
        if wipePoints.count >= 28 {
            wipePoints.removeFirst(wipePoints.count - 27)
        }
        wipePoints.append(FogWipePoint(x: clampedX, y: clampedY, radius: radius))
        if !hasActiveWipes {
            hasActiveWipes = true
        }
        scheduleAutoRecondense()
    }

    /// 立即重新凝结清除所有擦痕。
    public func clearWipes() {
        healTask?.cancel()
        healTask = nil
        healDeadlineUptimeNs = 0
        wipePoints = []
        if hasActiveWipes {
            hasActiveWipes = false
        }
    }

    private func scheduleAutoRecondense() {
        let now = DispatchTime.now().uptimeNanoseconds
        let (deadline, overflow) = now.addingReportingOverflow(autoHealNanoseconds)
        healDeadlineUptimeNs = overflow ? .max : deadline
        guard healTask == nil else { return }
        healTask = Task { [weak self] in
            while let self, !Task.isCancelled {
                let current = DispatchTime.now().uptimeNanoseconds
                let target = self.healDeadlineUptimeNs
                if current >= target {
                    self.wipePoints = []
                    if self.hasActiveWipes {
                        self.hasActiveWipes = false
                    }
                    self.healDeadlineUptimeNs = 0
                    self.healTask = nil
                    return
                }
                let remaining = target - current
                try? await Task.sleep(nanoseconds: remaining)
            }
        }
    }
}
