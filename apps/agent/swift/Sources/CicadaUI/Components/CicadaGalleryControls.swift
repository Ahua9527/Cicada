import AppKit
import SwiftUI

// MARK: - 蝉翼翡翠青 & 哨兵熔岩琥珀品牌色系

public enum CicadaPalette {
    // 蝉翼翡翠青（Forest Jade）— 主操作、液态玻璃租约滑块、流体开关 ON、Onboarding 进度条
    public static let jadeDeep = Color(red: 0.039, green: 0.447, blue: 0.314)       // #0A7250
    public static let jadeMid = Color(red: 0.071, green: 0.604, blue: 0.427)        // #129A6D
    public static let jadeBright = Color(red: 0.204, green: 0.788, blue: 0.592)     // #34C997
    /// 浅色模式下专供文字/图标使用的高对比翡翠色（在纯白/浅灰底上 ≥ 4.8:1，满足 WCAG AA）。
    public static let jadeInkLight = Color(red: 0.043, green: 0.478, blue: 0.333)   // #0B7A55

    public static let jadeDarkDeep = Color(red: 0.047, green: 0.463, blue: 0.329)   // #0C7654
    public static let jadeDarkMid = Color(red: 0.082, green: 0.639, blue: 0.455)    // #15A374
    public static let jadeDarkBright = Color(red: 0.239, green: 0.863, blue: 0.655) // #3DDCA7

    // 哨兵熔岩琥珀（Sentry Amber-Ember）— 滑动锁屏、警戒虹膜光晕
    public static let emberDeep = Color(red: 0.722, green: 0.231, blue: 0.043)      // #B83B0B
    public static let emberMid = Color(red: 0.918, green: 0.345, blue: 0.047)       // #EA580C
    public static let emberBright = Color(red: 0.984, green: 0.573, blue: 0.235)    // #FB923C

    // 警告琥珀（服务待机 / 需授权）
    public static let amberLight = Color(red: 0.706, green: 0.325, blue: 0.035)     // #B45309
    public static let amberDark = Color(red: 0.961, green: 0.620, blue: 0.043)      // #F59E0B

    // 危险红（系统锁屏激活态 / 撤销）
    public static let crimsonDeep = Color(red: 0.72, green: 0.11, blue: 0.14)
    public static let crimsonMid = Color(red: 0.863, green: 0.149, blue: 0.149)
    public static let crimsonLightText = Color(red: 0.784, green: 0.118, blue: 0.118) // #C81E1E
    public static let crimsonBright = Color(red: 0.973, green: 0.443, blue: 0.443)    // #F87171

    // MARK: - 建筑画廊三层表面色系（与 iOS GalleryPalette 完全同源）

    /// 最底层画廊底布：微冷建筑瓷灰（Light `#F4F5F7`）/ 黑曜石（Dark `#0B0C10`），让瓷质卡片真正浮起。
    public static func canvas(isDark: Bool) -> Color {
        isDark
            ? Color(red: 0.043, green: 0.047, blue: 0.063)
            : Color(red: 0.957, green: 0.961, blue: 0.969)
    }

    /// 抬升态主卡片表面：纯白瓷面（Light `#FFFFFF`）/ 深炭曜石（Dark `#15171E`）。
    public static func elevatedCard(isDark: Bool) -> Color {
        isDark
            ? Color(red: 0.082, green: 0.090, blue: 0.118)
            : Color.white
    }

    /// 内凹槽/次级容器表面：石英柔灰（Light `#ECEEF2`）/ 暗岩灰（Dark `#1C1E26`）。
    public static func recessedWell(isDark: Bool) -> Color {
        isDark
            ? Color(red: 0.110, green: 0.118, blue: 0.149)
            : Color(red: 0.925, green: 0.933, blue: 0.949)
    }

    /// 主文字墨色（Light `#111318` / Dark `#F5F7FA`，对比度 > 16:1）。
    public static func inkPrimary(isDark: Bool) -> Color {
        isDark
            ? Color(red: 0.961, green: 0.969, blue: 0.980)
            : Color(red: 0.067, green: 0.075, blue: 0.094)
    }

    /// 次级正文墨色（Light `#525866` / Dark `#9CA3B2`，对比度 > 6.3:1）。
    public static func inkSecondary(isDark: Bool) -> Color {
        isDark
            ? Color(red: 0.612, green: 0.639, blue: 0.698)
            : Color(red: 0.322, green: 0.345, blue: 0.400)
    }

    /// 辅助/元数据墨色（Light `#666D7C` / Dark `#7E8696`，满足 WCAG AA ≥ 4.6:1）。
    public static func inkTertiary(isDark: Bool) -> Color {
        isDark
            ? Color(red: 0.494, green: 0.525, blue: 0.588)
            : Color(red: 0.400, green: 0.427, blue: 0.486)
    }

    /// 极细轮廓边线。
    public static func hairline(isDark: Bool) -> Color {
        isDark ? Color.white.opacity(0.09) : Color.black.opacity(0.07)
    }

    /// 交互焦点/悬停强化边线。
    public static func hairlineStrong(isDark: Bool) -> Color {
        isDark ? Color.white.opacity(0.16) : Color.black.opacity(0.13)
    }

    public static func jadeGradient(isDark: Bool) -> LinearGradient {
        LinearGradient(
            colors: isDark
                ? [jadeDarkDeep, jadeDarkMid, jadeDarkBright]
                : [jadeDeep, jadeMid, jadeBright],
            startPoint: .leading,
            endPoint: .trailing
        )
    }

    /// 无限防合盖模式下的深玉青极光渐变（右端保持高对比度，确保纯白 `∞` 矢量图标清晰通透）。
    public static func jadeInfiniteGradient(isDark: Bool) -> LinearGradient {
        LinearGradient(
            colors: isDark
                ? [
                    Color(red: 0.035, green: 0.408, blue: 0.290), // #09684A
                    Color(red: 0.071, green: 0.584, blue: 0.420), // #12956B
                    Color(red: 0.141, green: 0.722, blue: 0.537), // #24B889
                    Color(red: 0.063, green: 0.549, blue: 0.482), // #108C7B
                ]
                : [
                    Color(red: 0.031, green: 0.380, blue: 0.267), // #086144
                    Color(red: 0.055, green: 0.529, blue: 0.376), // #0E8760
                    Color(red: 0.122, green: 0.678, blue: 0.494), // #1FAD7E
                    Color(red: 0.051, green: 0.522, blue: 0.451), // #0D8573
                ],
            startPoint: .leading,
            endPoint: .trailing
        )
    }

    public static func jadeButtonGradient(isDark: Bool) -> LinearGradient {
        LinearGradient(
            colors: isDark
                ? [jadeDarkMid, jadeDarkDeep]
                : [jadeMid, jadeDeep],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    public static var emberGradient: LinearGradient {
        LinearGradient(
            colors: [emberDeep, emberMid, emberBright],
            startPoint: .leading,
            endPoint: .trailing
        )
    }

    public static var crimsonGradient: LinearGradient {
        LinearGradient(
            colors: [crimsonDeep, crimsonMid, crimsonBright],
            startPoint: .leading,
            endPoint: .trailing
        )
    }

    /// 高对比品牌翡翠青前景色（用于文字、图标、徽章）。
    public static func jadeAccent(isDark: Bool) -> Color {
        isDark ? jadeDarkBright : jadeInkLight
    }

    /// 高对比状态琥珀前景色。
    public static func amberAccent(isDark: Bool) -> Color {
        isDark ? amberDark : amberLight
    }

    /// 高对比告警/错误前景色。
    public static func crimsonAccent(isDark: Bool) -> Color {
        isDark ? crimsonBright : crimsonLightText
    }
}

// MARK: - 统一瓷质画廊卡片材质修饰符（顶部微倒角高光 + 双层物理阴影）

public struct CicadaGalleryCardModifier: ViewModifier {
    let isDark: Bool
    let cornerRadius: CGFloat
    let emphasized: Bool
    let recessed: Bool
    let isHovered: Bool

    public func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let fillColor: Color = recessed
            ? CicadaPalette.recessedWell(isDark: isDark)
            : CicadaPalette.elevatedCard(isDark: isDark)

        let borderGradient: LinearGradient = {
            if emphasized {
                return LinearGradient(
                    colors: [
                        CicadaPalette.jadeMid.opacity(isDark ? 0.52 : 0.42),
                        CicadaPalette.jadeMid.opacity(isDark ? 0.22 : 0.18),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            if recessed {
                return LinearGradient(
                    colors: [
                        CicadaPalette.hairline(isDark: isDark),
                        CicadaPalette.hairline(isDark: isDark),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            return LinearGradient(
                colors: isDark
                    ? [Color.white.opacity(isHovered ? 0.19 : 0.13), Color.white.opacity(0.04)]
                    : [Color.white, Color.black.opacity(isHovered ? 0.11 : 0.075)],
                startPoint: .top,
                endPoint: .bottom
            )
        }()

        content
            .background(fillColor)
            .clipShape(shape)
            .overlay(shape.strokeBorder(borderGradient, lineWidth: emphasized ? 1.2 : 1))
            .shadow(
                color: recessed ? .clear : Color.black.opacity(isDark ? 0.26 : 0.035),
                radius: 2,
                y: 1
            )
            .shadow(
                color: recessed
                    ? .clear
                    : (emphasized ? CicadaPalette.jadeDeep : Color.black)
                        .opacity(isDark ? (emphasized ? 0.28 : 0.34) : (emphasized ? 0.11 : (isHovered ? 0.08 : 0.05))),
                radius: isHovered ? 18 : (emphasized ? 16 : 12),
                y: isHovered ? 7 : (emphasized ? 6 : 4)
            )
    }
}

public extension View {
    /// 施加统一的瓷质/黑曜石画廊卡片表面、顶部光学倒角描边与双层物理阴影。
    func cicadaGalleryCard(
        isDark: Bool,
        cornerRadius: CGFloat = DesignMetrics.Radius.xl,
        emphasized: Bool = false,
        recessed: Bool = false,
        isHovered: Bool = false
    ) -> some View {
        modifier(
            CicadaGalleryCardModifier(
                isDark: isDark,
                cornerRadius: cornerRadius,
                emphasized: emphasized,
                recessed: recessed,
                isHovered: isHovered
            )
        )
    }
}

// MARK: - macOS Force Touch 触感反馈引擎

public enum CicadaHaptics {
    public static func tap() {
        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
    }

    public static func tick() {
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    public static func confirm() {
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
    }

    /// 突破 4h 门线进入 `∞` 无限模式的重量级双拍落锁触感（明显重于普通定时确认）。
    public static func infiniteEngage() {
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.055) {
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        }
    }
}

// MARK: - 全套微交互按钮样式（确保每一个按钮按下/悬停/释放都有物理反馈）

/// 通用触感弹性微交互按钮样式：悬停轻浮 + 按下物理压感 + 释放弹性回弹 + 触感反馈。
public struct CicadaTactileButtonStyle: ButtonStyle {
    public var pressedScale: CGFloat
    public var hoverScale: CGFloat
    public var hapticEnabled: Bool

    public init(pressedScale: CGFloat = 0.955, hoverScale: CGFloat = 1.015, hapticEnabled: Bool = true) {
        self.pressedScale = pressedScale
        self.hoverScale = hoverScale
        self.hapticEnabled = hapticEnabled
    }

    public func makeBody(configuration: Configuration) -> some View {
        TactileBody(
            configuration: configuration,
            pressedScale: pressedScale,
            hoverScale: hoverScale,
            hapticEnabled: hapticEnabled
        )
    }

    private struct TactileBody: View {
        let configuration: Configuration
        let pressedScale: CGFloat
        let hoverScale: CGFloat
        let hapticEnabled: Bool
        @State private var isHovered = false
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            configuration.label
                .scaleEffect(configuration.isPressed ? pressedScale : (isHovered ? hoverScale : 1.0))
                .brightness(configuration.isPressed ? -0.025 : (isHovered ? 0.018 : 0))
                .animation(
                    reduceMotion ? .easeOut(duration: 0.1) : .spring(response: 0.24, dampingFraction: 0.66),
                    value: configuration.isPressed
                )
                .animation(
                    reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.28, dampingFraction: 0.78),
                    value: isHovered
                )
                .onHover { isHovered = $0 }
                .onChange(of: configuration.isPressed) { pressed in
                    if pressed && hapticEnabled {
                        CicadaHaptics.tap()
                    }
                }
        }
    }
}

/// 蝉翼翡翠青主操作按钮样式（Onboarding 主 CTA、保存重连、测试推送等）。
public struct CicadaPrimaryJadeButtonStyle: ButtonStyle {
    public var isDark: Bool
    public var height: CGFloat
    public var cornerRadius: CGFloat?

    public init(isDark: Bool, height: CGFloat = 38, cornerRadius: CGFloat? = nil) {
        self.isDark = isDark
        self.height = height
        self.cornerRadius = cornerRadius
    }

    public func makeBody(configuration: Configuration) -> some View {
        JadeBody(configuration: configuration, isDark: isDark, height: height, cornerRadius: cornerRadius)
    }

    private struct JadeBody: View {
        let configuration: Configuration
        let isDark: Bool
        let height: CGFloat
        let cornerRadius: CGFloat?
        @State private var isHovered = false
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            let radius = cornerRadius ?? (height / 2)
            let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)

            configuration.label
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(height: height)
                .background(
                    ZStack {
                        CicadaPalette.jadeButtonGradient(isDark: isDark)
                        LinearGradient(
                            colors: [.white.opacity(isHovered ? 0.24 : 0.14), .clear],
                            startPoint: .top,
                            endPoint: .center
                        )
                    }
                )
                .clipShape(shape)
                .overlay(
                    shape.strokeBorder(.white.opacity(isHovered ? 0.34 : 0.22), lineWidth: 1)
                )
                .shadow(
                    color: CicadaPalette.jadeMid.opacity(isEnabled ? (configuration.isPressed ? 0.18 : (isHovered ? 0.38 : 0.26)) : 0),
                    radius: configuration.isPressed ? 5 : (isHovered ? 16 : 11),
                    y: configuration.isPressed ? 2 : (isHovered ? 6 : 4)
                )
                .opacity(isEnabled ? 1 : 0.45)
                .scaleEffect(configuration.isPressed ? 0.962 : (isHovered ? 1.015 : 1.0))
                .animation(
                    reduceMotion ? .easeOut(duration: 0.1) : .spring(response: 0.24, dampingFraction: 0.64),
                    value: configuration.isPressed
                )
                .animation(
                    reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.28, dampingFraction: 0.78),
                    value: isHovered
                )
                .onHover { isHovered = $0 }
                .onChange(of: configuration.isPressed) { pressed in
                    if pressed { CicadaHaptics.tap() }
                }
        }
    }
}

/// 圆形陶瓷/液态玻璃图标按钮样式（顶栏操作图标、隐私幕帘四角图标圆钮）。
public struct CicadaIconCircleButtonStyle: ButtonStyle {
    public var size: CGFloat
    public var isDark: Bool
    public var accentTint: Color?

    public init(size: CGFloat = 34, isDark: Bool, accentTint: Color? = nil) {
        self.size = size
        self.isDark = isDark
        self.accentTint = accentTint
    }

    public func makeBody(configuration: Configuration) -> some View {
        IconCircleBody(configuration: configuration, size: size, isDark: isDark, accentTint: accentTint)
    }

    private struct IconCircleBody: View {
        let configuration: Configuration
        let size: CGFloat
        let isDark: Bool
        let accentTint: Color?
        @State private var isHovered = false
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            let fill: Color = {
                if let accentTint {
                    return accentTint.opacity(configuration.isPressed ? 0.22 : (isHovered ? 0.16 : 0.11))
                }
                if isDark {
                    return CicadaPalette.elevatedCard(isDark: true)
                        .opacity(configuration.isPressed ? 0.95 : (isHovered ? 1.0 : 0.88))
                }
                return configuration.isPressed
                    ? CicadaPalette.recessedWell(isDark: false)
                    : CicadaPalette.elevatedCard(isDark: false)
            }()

            let stroke: Color = {
                if let accentTint {
                    return accentTint.opacity(isHovered ? 0.44 : 0.28)
                }
                return isHovered ? CicadaPalette.hairlineStrong(isDark: isDark) : CicadaPalette.hairline(isDark: isDark)
            }()

            configuration.label
                .frame(width: size, height: size)
                .background(fill)
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(stroke, lineWidth: 1))
                .shadow(
                    color: Color.black.opacity(isDark ? 0.28 : 0.04),
                    radius: 2,
                    y: 1
                )
                .shadow(
                    color: (accentTint ?? .black).opacity(isHovered ? (isDark ? 0.28 : 0.10) : (isDark ? 0.16 : 0.03)),
                    radius: isHovered ? 10 : 6,
                    y: isHovered ? 4 : 2
                )
                .scaleEffect(configuration.isPressed ? 0.90 : (isHovered ? 1.05 : 1.0))
                .animation(
                    reduceMotion ? .easeOut(duration: 0.1) : .spring(response: 0.22, dampingFraction: 0.62),
                    value: configuration.isPressed
                )
                .animation(
                    reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.28, dampingFraction: 0.76),
                    value: isHovered
                )
                .onHover { isHovered = $0 }
                .onChange(of: configuration.isPressed) { pressed in
                    if pressed { CicadaHaptics.tap() }
                }
        }
    }
}

/// 柔白陶瓷次级胶囊按钮样式（上一步、取消、次级动作）。
public struct CicadaSoftPillButtonStyle: ButtonStyle {
    public var isDark: Bool
    public var height: CGFloat

    public init(isDark: Bool, height: CGFloat = 36) {
        self.isDark = isDark
        self.height = height
    }

    public func makeBody(configuration: Configuration) -> some View {
        SoftPillBody(configuration: configuration, isDark: isDark, height: height)
    }

    private struct SoftPillBody: View {
        let configuration: Configuration
        let isDark: Bool
        let height: CGFloat
        @State private var isHovered = false
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            configuration.label
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(CicadaPalette.inkPrimary(isDark: isDark))
                .frame(height: height)
                .background(
                    isDark
                        ? Color.white.opacity(configuration.isPressed ? 0.16 : (isHovered ? 0.12 : 0.07))
                        : (configuration.isPressed ? Color(red: 0.89, green: 0.90, blue: 0.93) : (isHovered ? Color.white : CicadaPalette.recessedWell(isDark: false)))
                )
                .clipShape(Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(
                            isHovered ? CicadaPalette.hairlineStrong(isDark: isDark) : CicadaPalette.hairline(isDark: isDark),
                            lineWidth: 1
                        )
                )
                .shadow(
                    color: isDark ? .clear : Color.black.opacity(isHovered ? 0.06 : 0.02),
                    radius: isHovered ? 6 : 2,
                    y: isHovered ? 2 : 1
                )
                .scaleEffect(configuration.isPressed ? 0.955 : (isHovered ? 1.015 : 1.0))
                .animation(
                    reduceMotion ? .easeOut(duration: 0.1) : .spring(response: 0.22, dampingFraction: 0.65),
                    value: configuration.isPressed
                )
                .animation(.easeOut(duration: 0.14), value: isHovered)
                .onHover { isHovered = $0 }
                .onChange(of: configuration.isPressed) { pressed in
                    if pressed { CicadaHaptics.tap() }
                }
        }
    }
}

// MARK: - 1. 瓷白石英液态玻璃分段胶囊（Porcelain-Quartz Liquid Glass Segmented Capsule）

public struct CicadaSegmentOption<Value: Hashable>: Identifiable {
    public let value: Value
    public let title: String
    public let systemImage: String?
    public let activeSystemImage: String?
    public let tintOverride: Color?

    public var id: Value { value }

    public init(
        value: Value,
        title: String,
        systemImage: String? = nil,
        activeSystemImage: String? = nil,
        tintOverride: Color? = nil
    ) {
        self.value = value
        self.title = title
        self.systemImage = systemImage
        self.activeSystemImage = activeSystemImage
        self.tintOverride = tintOverride
    }
}

/// 瓷白石英液态玻璃分段胶囊：
/// - 干净内凹陶瓷底槽（彻底杜绝外围脏色光晕与文字重影）
/// - 内嵌式瓷白石英玻璃透镜（支持点选与左右连续跟手滑选）
/// - 速度耦合弹性拉伸（滑动中轻盈拉宽压扁，到达目标档位回弹定焦 + 触感刻度）
public struct CicadaGlassSegmentedControl<Value: Hashable>: View {
    public let options: [CicadaSegmentOption<Value>]
    @Binding public var selection: Value
    public var height: CGFloat
    public var isDark: Bool
    public var onSelect: ((Value) -> Void)?

    @State private var isDragging = false
    @State private var dragCenterX: CGFloat?
    @State private var stretchAmount: CGFloat = 0
    @State private var lastDragX: CGFloat?
    @State private var hoveredValue: Value?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        options: [CicadaSegmentOption<Value>],
        selection: Binding<Value>,
        height: CGFloat = 38,
        isDark: Bool,
        onSelect: ((Value) -> Void)? = nil
    ) {
        self.options = options
        self._selection = selection
        self.height = height
        self.isDark = isDark
        self.onSelect = onSelect
    }

    private var selectedIndex: Int {
        options.firstIndex(where: { $0.value == selection }) ?? 0
    }

    public var body: some View {
        GeometryReader { geo in
            let inset: CGFloat = 3
            let count = max(1, options.count)
            let innerW = max(1, geo.size.width - inset * 2)
            let segW = innerW / CGFloat(count)
            let lensH = max(1, geo.size.height - inset * 2)
            let targetCenterX = inset + (CGFloat(selectedIndex) + 0.5) * segW
            let currentCenterX = dragCenterX ?? targetCenterX
            let activeHoverIndex = min(max(Int(floor((currentCenterX - inset) / max(1, segW))), 0), count - 1)
            let activeOption = options[activeHoverIndex]

            let scaleX: CGFloat = 1.0 + (isDragging ? 0.045 : 0) + min(0.14, abs(stretchAmount) * 0.14)
            let scaleY: CGFloat = 1.0 - min(0.04, abs(stretchAmount) * 0.04)

            ZStack(alignment: .leading) {
                // 1. 内凹陶瓷底槽（外轮廓绝对干净，零泥色外晕）
                Capsule()
                    .fill(CicadaPalette.recessedWell(isDark: isDark))
                    .overlay(
                        Capsule()
                            .strokeBorder(CicadaPalette.hairline(isDark: isDark), lineWidth: 1)
                    )
                    .overlay(
                        // 极微弱内凹顶影，增强陶瓷蚀刻质感
                        Capsule()
                            .stroke(Color.black.opacity(isDark ? 0.30 : 0.05), lineWidth: 1.5)
                            .blur(radius: 1.5)
                            .offset(y: 0.8)
                            .mask(Capsule())
                    )

                // 2. 瓷白石英液态玻璃透镜（外倒角高光折射，核心区域保持光学通透，绝不撕裂紧凑文字）
                ZStack {
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: isDark
                                    ? [Color(red: 0.20, green: 0.22, blue: 0.27), Color(red: 0.15, green: 0.17, blue: 0.21)]
                                    : [Color.white, Color(red: 0.985, green: 0.988, blue: 0.995)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    // 顶部液态玻璃弧面高光
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [
                                    .white.opacity(isDark ? 0.18 : 0.90),
                                    .white.opacity(0.0),
                                ],
                                startPoint: .top,
                                endPoint: UnitPoint(x: 0.5, y: 0.52)
                            )
                        )
                        .padding(1)
                    // 光学倒角亮边
                    Capsule()
                        .strokeBorder(
                            LinearGradient(
                                colors: isDark
                                    ? [.white.opacity(0.30), .white.opacity(0.09)]
                                    : [.white, Color.black.opacity(0.08)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 1
                        )
                }
                .frame(width: segW, height: lensH)
                .scaleEffect(x: scaleX, y: scaleY)
                .shadow(
                    color: Color.black.opacity(isDark ? 0.24 : 0.04),
                    radius: 2,
                    y: 1
                )
                .shadow(
                    color: (activeOption.tintOverride ?? .black).opacity(isDark ? 0.34 : 0.09),
                    radius: isDragging ? 12 : 7,
                    y: isDragging ? 5 : 3
                )
                .position(x: currentCenterX, y: geo.size.height / 2)
                .animation(
                    isDragging ? nil : (reduceMotion ? .easeOut(duration: 0.14) : .spring(response: 0.34, dampingFraction: 0.74)),
                    value: selectedIndex
                )

                // 3. 清晰等距文字与图标层（像素级高对比，无畸变）
                HStack(spacing: 0) {
                    ForEach(Array(options.enumerated()), id: \.element.id) { idx, item in
                        let isActive = idx == activeHoverIndex
                        let isHovered = hoveredValue == item.value
                        let activeTint = item.tintOverride ?? CicadaPalette.inkPrimary(isDark: isDark)
                        let inactiveTint = isHovered
                            ? CicadaPalette.inkPrimary(isDark: isDark).opacity(0.84)
                            : CicadaPalette.inkSecondary(isDark: isDark)
                        let resolvedSymbol = isActive ? (item.activeSystemImage ?? item.systemImage) : item.systemImage

                        HStack(spacing: 5) {
                            if let symbol = resolvedSymbol {
                                Image(systemName: symbol)
                                    .font(.system(size: height >= 40 ? 12 : 11, weight: isActive ? .semibold : .medium))
                            }
                            Text(item.title)
                                .font(.system(size: height >= 40 ? 13 : 12.5, weight: isActive ? .semibold : .medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(isActive ? activeTint : inactiveTint)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                        .onHover { inside in
                            hoveredValue = inside ? item.value : (hoveredValue == item.value ? nil : hoveredValue)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(item.title)
                        .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : [.isButton])
                        .accessibilityAction {
                            let target = item.value
                            if target != selection {
                                CicadaHaptics.tick()
                                selection = target
                            } else {
                                CicadaHaptics.tap()
                            }
                            onSelect?(target)
                        }
                    }
                }
                .padding(inset)
            }
            .accessibilityElement(children: .contain)
            .contentShape(Capsule())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let minX = inset + segW * 0.5
                        let maxX = geo.size.width - inset - segW * 0.5
                        let clampedX = min(max(value.location.x, minX), maxX)
                        if abs(value.translation.width) > 4 {
                            isDragging = true
                            if let prev = lastDragX {
                                let delta = clampedX - prev
                                stretchAmount = min(1, max(-1, delta / 14))
                            }
                            lastDragX = clampedX
                            dragCenterX = clampedX
                            let hoveredIdx = min(max(Int(floor((clampedX - inset) / max(1, segW))), 0), count - 1)
                            if options[hoveredIdx].value != selection {
                                CicadaHaptics.tick()
                                selection = options[hoveredIdx].value
                                onSelect?(options[hoveredIdx].value)
                            }
                        }
                    }
                    .onEnded { value in
                        let idx = min(max(Int(floor((value.location.x - inset) / max(1, segW))), 0), count - 1)
                        let target = options[idx].value
                        let changed = target != selection
                        withAnimation(reduceMotion ? .easeOut(duration: 0.14) : .spring(response: 0.34, dampingFraction: 0.72)) {
                            isDragging = false
                            dragCenterX = nil
                            stretchAmount = 0
                            lastDragX = nil
                            selection = target
                        }
                        if changed {
                            CicadaHaptics.tick()
                            onSelect?(target)
                        } else if abs(value.translation.width) <= 4 {
                            CicadaHaptics.tap()
                            onSelect?(target)
                        }
                    }
            )
        }
        .frame(height: height)
    }
}

// MARK: - 2. 蝉翼翡翠青液态玻璃流体开关（Forest Jade Liquid Glass Fluid Toggle）

/// 吸收定稿 WebGL2 Fluid Toggle 精髓的原生 SwiftUI 液态玻璃流体开关：
/// - 内凹陶瓷轨道 + 9 条精密竖向刻度线（随翡翠青流液展开实时反色为纯白）
/// - 透明石英水滴球透镜滑钮（透射并折射放大下方刻度线 + 双向 Fresnel 高光边缘）
/// - 切换/拖拽时触发 `smootherstepDeriv` 速度拉伸（横向拉伸 +24%、纵向微压 -4%），落位瞬间弹性回圆
public struct CicadaFluidToggle: View {
    @Binding public var isOn: Bool
    public var isDark: Bool
    public var width: CGFloat
    public var height: CGFloat
    public var onToggle: ((Bool) -> Void)?

    @State private var progress: CGFloat
    @State private var velocityStretch: CGFloat = 0
    @State private var isDragging = false
    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        isOn: Binding<Bool>,
        isDark: Bool,
        width: CGFloat = 54,
        height: CGFloat = 28,
        onToggle: ((Bool) -> Void)? = nil
    ) {
        self._isOn = isOn
        self.isDark = isDark
        self.width = width
        self.height = height
        self.onToggle = onToggle
        self._progress = State(initialValue: isOn.wrappedValue ? 1 : 0)
    }

    public var body: some View {
        let thumbMargin: CGFloat = 3
        let baseDiameter = height - thumbMargin * 2
        let travel = max(1, width - thumbMargin * 2 - baseDiameter)
        let thumbCenterX = thumbMargin + baseDiameter * 0.5 + travel * progress
        let stretchW = baseDiameter * (1.0 + min(0.26, velocityStretch * 0.24))
        let stretchH = baseDiameter * (1.0 - min(0.05, velocityStretch * 0.045))
        let fillW = height + (width - height) * progress

        ZStack(alignment: .leading) {
            // 1. 内凹陶瓷轨道底色
            Capsule()
                .fill(
                    LinearGradient(
                        colors: isDark
                            ? [Color(red: 0.11, green: 0.12, blue: 0.15), Color(red: 0.15, green: 0.17, blue: 0.21)]
                            : [Color(red: 0.89, green: 0.91, blue: 0.94), Color(red: 0.95, green: 0.96, blue: 0.98)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )

            // 2. 蝉翼翡翠青流液填充（随 progress 展开）
            if progress > 0.01 {
                Capsule()
                    .fill(CicadaPalette.jadeGradient(isDark: isDark))
                    .frame(width: max(height, fillW), height: height)
                    .opacity(min(1, progress * 1.45))
            }

            // 3. 9 条精密竖向刻度线（在翡翠青之上自动呈现亮白，在未激活槽内呈现柔和石墨）
            Canvas { context, size in
                let tickCount = 9
                let startX = size.height * 0.36
                let endX = size.width - size.height * 0.36
                let activeEdge = size.height * 0.5 + (size.width - size.height * 0.8) * progress
                for i in 0 ..< tickCount {
                    let u = CGFloat(i) / CGFloat(tickCount - 1)
                    let tx = startX + (endX - startX) * u
                    let isMajor = (i % 2 == 0)
                    let th: CGFloat = isMajor ? size.height * 0.34 : size.height * 0.22
                    let overJade = progress > 0.04 && tx <= activeEdge
                    let color: Color = overJade
                        ? .white.opacity(isMajor ? 0.58 : 0.42)
                        : (isDark ? .white.opacity(isMajor ? 0.22 : 0.14) : Color(red: 0.06, green: 0.09, blue: 0.16).opacity(isMajor ? 0.20 : 0.12))
                    let rect = CGRect(x: tx - 0.65, y: (size.height - th) * 0.5, width: 1.3, height: th)
                    context.fill(Path(roundedRect: rect, cornerRadius: 0.65), with: .color(color))
                }
            }
            .allowsHitTesting(false)

            // 轨道内描边
            Capsule()
                .strokeBorder(
                    progress > 0.5
                        ? CicadaPalette.jadeBright.opacity(0.35)
                        : (isDark ? .white.opacity(0.11) : .black.opacity(0.08)),
                    lineWidth: 1
                )

            // 4. 透明光学石英水滴球滑钮（折射高光穹顶 + 底部翡翠焦散 + Fresnel 亮边）
            ZStack {
                // 半透石英折射主体（能隐约透过并柔和聚焦底部刻度线与翡翠底光）
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(isDark ? 0.90 : 0.94),
                                Color(red: 0.94, green: 0.98, blue: 0.97).opacity(isDark ? 0.72 : 0.78),
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                // 透镜折射内部光晕（球面穹顶光泽）
                Ellipse()
                    .fill(
                        RadialGradient(
                            colors: [.white.opacity(0.95), .white.opacity(0.15), .clear],
                            center: UnitPoint(x: 0.32, y: 0.26),
                            startRadius: 0.5,
                            endRadius: baseDiameter * 0.55
                        )
                    )
                    .padding(1.5)
                // 右下角翡翠色光学焦散边缘
                Capsule()
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                .white,
                                progress > 0.35 ? CicadaPalette.jadeBright.opacity(0.75) : Color.black.opacity(0.14),
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1.15
                    )
            }
            .frame(width: stretchW, height: stretchH)
            .shadow(
                color: (progress > 0.5 ? CicadaPalette.jadeDeep : .black).opacity(isDark ? 0.45 : 0.22),
                radius: isDragging ? 7 : 4.5,
                y: isDragging ? 3 : 2
            )
            .position(x: thumbCenterX, y: height * 0.5)
        }
        .frame(width: width, height: height)
        .scaleEffect(isHovered ? 1.03 : 1.0)
        .animation(.easeOut(duration: 0.14), value: isHovered)
        .contentShape(Capsule())
        .onHover { isHovered = $0 }
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    if abs(value.translation.width) > 3 {
                        isDragging = true
                        let raw = (value.location.x - thumbMargin - baseDiameter * 0.5) / travel
                        let clamped = min(max(raw, 0), 1)
                        let delta = abs(clamped - progress)
                        progress = clamped
                        velocityStretch = min(1.0, max(0.35, delta * 6.5))
                    }
                }
                .onEnded { value in
                    let target: Bool
                    if abs(value.translation.width) <= 3 {
                        target = !isOn
                    } else {
                        target = progress >= 0.5
                    }
                    isDragging = false
                    animateToggle(to: target, emitCallback: true)
                }
        )
        .onChange(of: isOn) { newValue in
            let expected: CGFloat = newValue ? 1 : 0
            if abs(progress - expected) > 0.01 && !isDragging {
                animateToggle(to: newValue, emitCallback: false)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("开关")
        .accessibilityValue(isOn ? "已开启" : "已关闭")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
            animateToggle(to: !isOn, emitCallback: true)
        }
    }

    private func animateToggle(to newValue: Bool, emitCallback: Bool) {
        if emitCallback {
            CicadaHaptics.tick()
            isOn = newValue
            onToggle?(newValue)
        }
        if reduceMotion {
            progress = newValue ? 1 : 0
            velocityStretch = 0
            return
        }
        // 中段加速产生流体拉长，落位瞬间弹性回弹为纯圆石英球
        withAnimation(.easeOut(duration: 0.12)) {
            velocityStretch = 0.92
        }
        withAnimation(.spring(response: 0.34, dampingFraction: 0.70)) {
            progress = newValue ? 1 : 0
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.13) {
            withAnimation(.spring(response: 0.32, dampingFraction: 0.62)) {
                velocityStretch = 0
            }
        }
    }
}

// MARK: - 3. 一体成型双区液态玻璃胶囊时间滑块（30m–4h 定时区 + 阻尼越界门 + ∞ 无限舱）

/// 精密闭合双纽线（Lemniscate）矢量 `∞` 路径，光学比例 `28×14`，与左侧旋转表盘保持一致笔触重量。
public struct CicadaInfinityShape: Shape {
    public init() {}

    public func path(in rect: CGRect) -> Path {
        let scale = min(rect.width / 28.0, rect.height / 14.0)
        let ox = rect.midX - 14.0 * scale
        let oy = rect.midY - 7.0 * scale
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: ox + x * scale, y: oy + y * scale)
        }

        var path = Path()
        path.move(to: pt(8.2, 3.2))
        path.addCurve(to: pt(3.0, 7.0), control1: pt(5.0, 3.2), control2: pt(3.0, 5.0))
        path.addCurve(to: pt(8.2, 10.8), control1: pt(3.0, 9.0), control2: pt(5.0, 10.8))
        path.addCurve(to: pt(14.0, 7.0), control1: pt(11.4, 10.8), control2: pt(13.0, 7.8))
        path.addCurve(to: pt(19.8, 3.2), control1: pt(15.0, 6.2), control2: pt(16.6, 3.2))
        path.addCurve(to: pt(25.0, 7.0), control1: pt(23.0, 3.2), control2: pt(25.0, 5.0))
        path.addCurve(to: pt(19.8, 10.8), control1: pt(25.0, 9.0), control2: pt(23.0, 10.8))
        path.addCurve(to: pt(14.0, 7.0), control1: pt(16.6, 10.8), control2: pt(15.0, 7.8))
        path.addCurve(to: pt(8.2, 3.2), control1: pt(13.0, 6.2), control2: pt(11.4, 3.2))
        path.closeSubpath()
        return path
    }
}

private struct AnimatedInfinityGlint: View, Animatable {
    var dashPhase: CGFloat
    let lineWidth: CGFloat

    var animatableData: CGFloat {
        get { dashPhase }
        set { dashPhase = newValue }
    }

    var body: some View {
        CicadaInfinityShape()
            .stroke(
                Color.white,
                style: StrokeStyle(
                    lineWidth: lineWidth + 0.3,
                    lineCap: .round,
                    lineJoin: .round,
                    dash: [14, 58],
                    dashPhase: dashPhase
                )
            )
            .shadow(color: Color.white.opacity(0.85), radius: 3)
    }
}

/// 定制矢量无穷大 `∞` 图标：支持静态高对比显示与无限激活态下的极轻盈巡游微光（后台与减弱动态效果下自动停止，零空闲开销）。
public struct CicadaInfinityGlyph: View {
    public var color: Color
    public var lineWidth: CGFloat
    public var isAnimated: Bool
    public var glowColor: Color?

    @State private var dashPhase: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    public init(
        color: Color,
        lineWidth: CGFloat = 2.0,
        isAnimated: Bool = false,
        glowColor: Color? = nil
    ) {
        self.color = color
        self.lineWidth = lineWidth
        self.isAnimated = isAnimated
        self.glowColor = glowColor
    }

    private var shouldAnimate: Bool {
        isAnimated && !reduceMotion && scenePhase == .active
    }

    public var body: some View {
        ZStack {
            CicadaInfinityShape()
                .stroke(
                    color,
                    style: StrokeStyle(
                        lineWidth: lineWidth,
                        lineCap: .round,
                        lineJoin: .round
                    )
                )
                .shadow(color: (glowColor ?? .clear).opacity(glowColor == nil ? 0 : 0.45), radius: 4)

            if shouldAnimate {
                AnimatedInfinityGlint(dashPhase: dashPhase, lineWidth: lineWidth)
                    .opacity(0.92)
            }
        }
        .onAppear { syncAnimation() }
        .onDisappear { dashPhase = 0 }
        .onChange(of: shouldAnimate) { _ in syncAnimation() }
    }

    private func syncAnimation() {
        dashPhase = 0
        guard shouldAnimate else { return }
        withAnimation(.linear(duration: 2.8).repeatForever(autoreverses: false)) {
            dashPhase = -72
        }
    }
}

private struct InfiniteAuroraSweepView: View {
    let width: CGFloat
    let active: Bool

    @State private var sweepProgress: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    private var shouldAnimate: Bool {
        active && !reduceMotion && scenePhase == .active && width > 40
    }

    var body: some View {
        Group {
            if shouldAnimate {
                LinearGradient(
                    colors: [
                        .clear,
                        Color.white.opacity(0.20),
                        Color(red: 0.369, green: 0.918, blue: 0.831).opacity(0.24),
                        .clear,
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .frame(width: max(96, width * 0.38))
                .offset(x: -width * 0.65 + sweepProgress * (width * 1.9))
            }
        }
        .onAppear { syncAnimation() }
        .onDisappear { sweepProgress = 0 }
        .onChange(of: shouldAnimate) { _ in syncAnimation() }
    }

    private func syncAnimation() {
        sweepProgress = 0
        guard shouldAnimate else { return }
        withAnimation(.easeInOut(duration: 4.2).repeatForever(autoreverses: false)) {
            sweepProgress = 1
        }
    }
}

/// 一体成型双区液态玻璃时间滑块（方案 A）：
/// - 左侧 ~82% 为 `30m–4h` 定时区：旋转表盘、3 颗微刻度点、`4h` 微蚀刻分隔门与像素级反色标签（避开前沿白拨杆 `|`）
/// - 右侧 ~18% 为 `∞` 无限舱：矢量双纽线 `∞` 图标；拖至 `4h` 产生阻尼停顿，继续右拉越过刻度门即满格贯通进入无限防合盖
/// - 直接轻点右侧 `∞` 舱可一键开启无限防合盖；在无限状态下再次轻点 `∞` 舱可直接关闭防合盖恢复系统休眠
public struct CicadaLiquidCapsuleSlider: View {
    @Binding public var fraction: Double
    @Binding public var isInfinite: Bool
    public var isDark: Bool
    public var isDangerMode: Bool
    public var rightLabel: String
    public var height: CGFloat
    public var onEditingChanged: ((Bool) -> Void)?
    public var onInfiniteGatePushChanged: ((Bool) -> Void)?
    public var onCommit: ((Double) -> Void)?
    public var onToggleInfinite: ((Bool) -> Void)?

    @State private var isDragging = false
    @State private var isHovered = false
    @State private var lastTickStep: Int = -1
    @State private var didMoveDuringGesture = false
    @State private var dragStartedInInfinite = false
    @State private var gatePushProgress: CGFloat = 0
    @State private var didHitGateDetent = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        fraction: Binding<Double>,
        isInfinite: Binding<Bool> = .constant(false),
        isDark: Bool,
        isDangerMode: Bool = false,
        rightLabel: String = "4h",
        height: CGFloat = 46,
        onEditingChanged: ((Bool) -> Void)? = nil,
        onInfiniteGatePushChanged: ((Bool) -> Void)? = nil,
        onCommit: ((Double) -> Void)? = nil,
        onToggleInfinite: ((Bool) -> Void)? = nil
    ) {
        self._fraction = fraction
        self._isInfinite = isInfinite
        self.isDark = isDark
        self.isDangerMode = isDangerMode
        self.rightLabel = rightLabel
        self.height = height
        self.onEditingChanged = onEditingChanged
        self.onInfiniteGatePushChanged = onInfiniteGatePushChanged
        self.onCommit = onCommit
        self.onToggleInfinite = onToggleInfinite
    }

    public var body: some View {
        GeometryReader { geo in
            let w = max(1, geo.size.width)
            let h = geo.size.height
            let chamberW = min(60, max(48, w * 0.185))
            let gateX = max(h + 24, w - chamberW)
            let minFillW = h + 8
            let maxTimedFillW = max(minFillW, gateX - 4)
            let fullInfiniteFillW = max(minFillW, w - 4)
            let clamped = min(max(fraction, 0), 1)
            let rubberOvershoot = isInfinite ? 0 : min(16, gatePushProgress * 16)
            let fillW: CGFloat = isInfinite
                ? fullInfiniteFillW
                : minFillW + (maxTimedFillW - minFillW) * clamped + rubberOvershoot
            let fillGradient: LinearGradient = {
                if isDangerMode { return CicadaPalette.crimsonGradient }
                return isInfinite
                    ? CicadaPalette.jadeInfiniteGradient(isDark: isDark)
                    : CicadaPalette.jadeGradient(isDark: isDark)
            }()
            let showInfiniteLit = isInfinite && !isDangerMode

            ZStack(alignment: .leading) {
                // 1. 外壳一体光学玻璃舱体（内凹陶瓷底槽 + 微妙顶部内影）
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: isDark
                                ? [Color(red: 0.11, green: 0.12, blue: 0.15), Color(red: 0.085, green: 0.095, blue: 0.125)]
                                : [Color(red: 0.905, green: 0.916, blue: 0.935), Color(red: 0.942, green: 0.950, blue: 0.964)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .overlay(
                        Capsule()
                            .stroke(Color.black.opacity(isDark ? 0.34 : 0.055), lineWidth: 1.6)
                            .blur(radius: 1.6)
                            .offset(y: 0.9)
                            .mask(Capsule())
                    )

                // 2. 定时区内部 3 颗极简阶段微点（1h / 2h / 3h）
                HStack(spacing: 0) {
                    ForEach(0 ..< 3, id: \.self) { idx in
                        Spacer()
                        Circle()
                            .fill(isDark ? Color.white.opacity(0.16) : Color.black.opacity(0.14))
                            .frame(width: 4, height: 4)
                        if idx == 2 { Spacer() }
                    }
                }
                .padding(.leading, 48)
                .padding(.trailing, chamberW + 46)
                .allowsHitTesting(false)

                // 3. 4h / ∞ 微蚀刻分隔门线（未越界时清晰划定 4h 终点，贯通无限时柔和退隐）
                Capsule()
                    .fill(
                        isInfinite
                            ? Color.white.opacity(0.24)
                            : (isDark ? Color.white.opacity(0.16) : Color.black.opacity(0.13))
                    )
                    .frame(width: 1.5, height: max(12, h - 20))
                    .offset(x: gateX - 0.75)
                    .allowsHitTesting(false)

                // 4. 内部充盈的液态翡翠青（无限态深玉青极光 / 锁屏态警示红）流液柱 + 前沿拨杆 `|`
                ZStack(alignment: .trailing) {
                    Capsule()
                        .fill(fillGradient)
                        .overlay(
                            InfiniteAuroraSweepView(width: fillW, active: showInfiniteLit)
                                .clipShape(Capsule())
                        )
                        .overlay(
                            Capsule()
                                .fill(
                                    LinearGradient(
                                        colors: [.white.opacity(0.32), .white.opacity(0.04), .clear],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                                .padding(1)
                        )
                        .overlay(
                            Capsule()
                                .strokeBorder(.white.opacity(0.28), lineWidth: 1)
                        )

                    // 前沿竖向触控拨杆 `|`（定时态清晰可见，进入无限态立即收纳避免遮挡 `∞` 图标）
                    HStack(spacing: 0) {
                        Spacer()
                        Capsule()
                            .fill(.white.opacity(isDragging ? 0.96 : 0.84))
                            .frame(width: 3, height: isDragging ? h * 0.44 : h * 0.36)
                            .shadow(color: .white.opacity(0.65), radius: 4)
                            .padding(.trailing, 10)
                            .opacity(isInfinite ? 0 : 1)
                            .scaleEffect(y: isInfinite ? 0.55 : 1.0)
                    }
                }
                .frame(width: fillW, height: h - 4)
                .padding(.horizontal, 2)
                .shadow(
                    color: (isDangerMode ? CicadaPalette.crimsonMid : CicadaPalette.jadeMid)
                        .opacity(isDragging ? 0.44 : (isInfinite ? 0.36 : 0.24)),
                    radius: isDragging ? 14 : (isInfinite ? 14 : 9),
                    y: 3
                )
                .animation(
                    isDragging ? nil : (reduceMotion ? .easeOut(duration: 0.16) : .spring(response: 0.34, dampingFraction: 0.78)),
                    value: fillW
                )

                // 5. 左侧图标：定时态为动态旋转表盘，无限态平滑交叉淡化为恒亮光环点
                ZStack {
                    RotatingClockGlyph(progress: isInfinite ? 1.0 : clamped)
                        .opacity(isInfinite ? 0 : 1)
                        .scaleEffect(isInfinite ? 0.75 : 1.0)
                    SteadyInfiniteCoreGlyph()
                        .opacity(isInfinite ? 1 : 0)
                        .scaleEffect(isInfinite ? 1.0 : 0.75)
                }
                .frame(width: 18, height: 18)
                .padding(.leading, 15)
                .animation(reduceMotion ? .easeOut(duration: 0.14) : .spring(response: 0.28, dampingFraction: 0.82), value: isInfinite)
                .allowsHitTesting(false)

                // 6. 定时终点 `4h` 标签：位于分隔门线与白拨杆 `|` 左侧，杜绝重叠，无限态自动退隐降权
                ZStack {
                    timedEndLabel(color: CicadaPalette.inkSecondary(isDark: isDark), trailing: chamberW + 22)
                    timedEndLabel(color: .white, trailing: chamberW + 22)
                        .mask(
                            HStack(spacing: 0) {
                                Rectangle().frame(width: fillW + 2)
                                Spacer(minLength: 0)
                            }
                        )
                }
                .opacity(isInfinite ? 0.26 : 1.0)
                .animation(.easeOut(duration: 0.20), value: isInfinite)
                .allowsHitTesting(false)

                // 7. 右侧独立 `∞` 无限舱矢量图标
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    CicadaInfinityGlyph(
                        color: isInfinite
                            ? .white
                            : (gatePushProgress > 0.15
                                ? CicadaPalette.jadeAccent(isDark: isDark)
                                : CicadaPalette.inkSecondary(isDark: isDark)),
                        lineWidth: 2.0,
                        isAnimated: showInfiniteLit,
                        glowColor: showInfiniteLit ? .white : nil
                    )
                    .frame(width: 24, height: 12)
                    .scaleEffect(isInfinite ? 1.04 : (gatePushProgress > 0.15 ? 1.0 + gatePushProgress * 0.08 : 1.0))
                    .frame(width: chamberW, height: h)
                    .animation(reduceMotion ? .easeOut(duration: 0.14) : .spring(response: 0.28, dampingFraction: 0.70), value: isInfinite)
                }
                .allowsHitTesting(false)

                // 8. 外壳顶部玻璃折射高光与精致边线
                Capsule()
                    .strokeBorder(
                        LinearGradient(
                            colors: isDark
                                ? [.white.opacity(isHovered ? 0.24 : 0.15), .white.opacity(0.06)]
                                : [.white, .black.opacity(isHovered ? 0.11 : 0.07)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 1
                    )
                    .allowsHitTesting(false)
            }
            .scaleEffect(x: isDragging ? 1.006 : 1.0, y: isDragging ? 0.975 : 1.0)
            .animation(reduceMotion ? .easeOut(duration: 0.1) : .spring(response: 0.24, dampingFraction: 0.72), value: isDragging)
            .contentShape(Capsule())
            .onHover { isHovered = $0 }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if !isDragging && !didMoveDuringGesture {
                            dragStartedInInfinite = isInfinite
                            didHitGateDetent = false
                        }
                        if abs(value.translation.width) > 4 {
                            didMoveDuringGesture = true
                            if !isDragging {
                                isDragging = true
                                onEditingChanged?(true)
                            }
                            let x = value.location.x
                            if x > gateX {
                                let overshoot = (x - gateX) / max(1, chamberW)
                                if overshoot >= 0.44 || (isInfinite && overshoot >= 0.12) {
                                    if !isInfinite {
                                        isInfinite = true
                                        CicadaHaptics.infiniteEngage()
                                    }
                                    if gatePushProgress != 0 {
                                        gatePushProgress = 0
                                        onInfiniteGatePushChanged?(false)
                                    }
                                    didHitGateDetent = false
                                } else {
                                    if isInfinite {
                                        isInfinite = false
                                        CicadaHaptics.tick()
                                    }
                                    if fraction != 1.0 {
                                        fraction = 1.0
                                        lastTickStep = 14
                                    }
                                    if !didHitGateDetent {
                                        didHitGateDetent = true
                                        CicadaHaptics.tick()
                                    }
                                    let push = min(1, max(0, overshoot / 0.44))
                                    let wasPushing = gatePushProgress > 0.08
                                    let nowPushing = push > 0.08
                                    gatePushProgress = push
                                    if wasPushing != nowPushing {
                                        onInfiniteGatePushChanged?(nowPushing)
                                    }
                                }
                            } else {
                                if isInfinite {
                                    isInfinite = false
                                    CicadaHaptics.tick()
                                }
                                if gatePushProgress != 0 {
                                    gatePushProgress = 0
                                    onInfiniteGatePushChanged?(false)
                                }
                                didHitGateDetent = false
                                let grabberMinX = 2 + minFillW - 11.5
                                let usable = max(1, maxTimedFillW - minFillW)
                                let raw = (x - grabberMinX) / usable
                                let clampedFrac = min(max(raw, 0), 1)
                                let step = Int((clampedFrac * 14.0).rounded())
                                let snapped = Double(step) / 14.0
                                if step != lastTickStep {
                                    lastTickStep = step
                                    CicadaHaptics.tick()
                                }
                                if fraction != snapped {
                                    fraction = snapped
                                }
                            }
                        }
                    }
                    .onEnded { value in
                        let wasDrag = didMoveDuringGesture
                        let startedInf = dragStartedInInfinite
                        let finalInfinite = isInfinite
                        let finalFraction = fraction
                        didMoveDuringGesture = false
                        didHitGateDetent = false
                        if gatePushProgress != 0 {
                            gatePushProgress = 0
                            onInfiniteGatePushChanged?(false)
                        }
                        if isDragging {
                            isDragging = false
                            onEditingChanged?(false)
                        }

                        if !wasDrag {
                            // 轻点交互：点右侧 `∞` 舱一键开启/关闭无限模式；点左侧定时区直达目标时长
                            if value.location.x >= gateX {
                                let targetInfinite = !finalInfinite
                                isInfinite = targetInfinite
                                if targetInfinite {
                                    CicadaHaptics.infiniteEngage()
                                } else {
                                    CicadaHaptics.confirm()
                                }
                                onToggleInfinite?(targetInfinite)
                            } else {
                                let grabberMinX = 2 + minFillW - 11.5
                                let usable = max(1, maxTimedFillW - minFillW)
                                let raw = (value.location.x - grabberMinX) / usable
                                let clampedFrac = min(max(raw, 0), 1)
                                let step = Int((clampedFrac * 14.0).rounded())
                                let snapped = Double(step) / 14.0
                                isInfinite = false
                                fraction = snapped
                                lastTickStep = step
                                CicadaHaptics.confirm()
                                onCommit?(snapped)
                            }
                            return
                        }

                        // 拖拽释放提交（使用结束前快照，避免 onEditingChanged(false) 提前清空拖拽态）
                        if finalInfinite {
                            if !startedInf {
                                onToggleInfinite?(true)
                            }
                        } else {
                            CicadaHaptics.confirm()
                            onCommit?(finalFraction)
                        }
                    }
            )
        }
        .frame(height: height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("唤醒时长")
        .accessibilityValue(isInfinite ? "无限时长" : "\(Int((30.0 + min(max(fraction, 0), 1) * 210.0).rounded())) 分钟")
        .accessibilityAdjustableAction { direction in
            let step = 1.0 / 14.0
            switch direction {
            case .increment:
                if isInfinite { return }
                if fraction >= 1.0 - 0.001 {
                    isInfinite = true
                    CicadaHaptics.infiniteEngage()
                    onToggleInfinite?(true)
                    return
                }
                let next = min(1.0, fraction + step)
                let snapped = Double(Int((next * 14.0).rounded())) / 14.0
                guard snapped != fraction else { return }
                fraction = snapped
                CicadaHaptics.tick()
                onCommit?(snapped)
            case .decrement:
                if isInfinite {
                    isInfinite = false
                    fraction = 1.0
                    CicadaHaptics.tick()
                    onCommit?(1.0)
                    return
                }
                let next = max(0.0, fraction - step)
                let snapped = Double(Int((next * 14.0).rounded())) / 14.0
                guard snapped != fraction else { return }
                fraction = snapped
                CicadaHaptics.tick()
                onCommit?(snapped)
            @unknown default:
                return
            }
        }
    }

    private func timedEndLabel(color: Color, trailing: CGFloat) -> some View {
        HStack {
            Spacer()
            Text(rightLabel)
                .font(.system(size: 12, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(color)
                .padding(.trailing, trailing)
        }
    }
}

private struct SteadyInfiniteCoreGlyph: View {
    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
            let outerR = min(size.width, size.height) * 0.42
            let outerRect = CGRect(
                x: center.x - outerR,
                y: center.y - outerR,
                width: outerR * 2,
                height: outerR * 2
            )
            context.stroke(
                Path(ellipseIn: outerRect),
                with: .color(Color.white.opacity(0.45)),
                lineWidth: 1.4
            )
            let innerR = min(size.width, size.height) * 0.19
            let innerRect = CGRect(
                x: center.x - innerR,
                y: center.y - innerR,
                width: innerR * 2,
                height: innerR * 2
            )
            context.fill(Path(ellipseIn: innerRect), with: .color(.white))
        }
    }
}

private struct RotatingClockGlyph: View {
    let progress: Double

    var body: some View {
        Canvas { context, size in
            drawClock(in: &context, size: size)
        }
    }

    private func drawClock(in context: inout GraphicsContext, size: CGSize) {
        let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
        let radius: CGFloat = min(size.width, size.height) * 0.44
        let circleRect = CGRect(
            x: center.x - radius,
            y: center.y - radius,
            width: radius * 2,
            height: radius * 2
        )
        context.stroke(
            Path(ellipseIn: circleRect),
            with: .color(Color.white.opacity(0.92)),
            lineWidth: 1.5
        )

        // 时针随 30m ~ 4h 转动 120°
        let hourAngle: Double = -Double.pi / 2.0 + (0.5 + progress * 3.5) * (Double.pi / 6.0)
        let hourEnd = handEndpoint(center: center, angle: hourAngle, length: radius * 0.48)
        var hourPath = Path()
        hourPath.move(to: center)
        hourPath.addLine(to: hourEnd)
        context.stroke(
            hourPath,
            with: .color(Color.white),
            style: StrokeStyle(lineWidth: 1.6, lineCap: .round)
        )

        // 分针每 1h 旋转一圈
        let minuteAngle: Double = -Double.pi / 2.0 + progress * Double.pi * 7.0
        let minuteEnd = handEndpoint(center: center, angle: minuteAngle, length: radius * 0.72)
        var minPath = Path()
        minPath.move(to: center)
        minPath.addLine(to: minuteEnd)
        context.stroke(
            minPath,
            with: .color(Color.white.opacity(0.92)),
            style: StrokeStyle(lineWidth: 1.35, lineCap: .round)
        )
    }

    private func handEndpoint(center: CGPoint, angle: Double, length: CGFloat) -> CGPoint {
        let dx = CGFloat(cos(angle)) * length
        let dy = CGFloat(sin(angle)) * length
        return CGPoint(x: center.x + dx, y: center.y + dy)
    }
}

// MARK: - 4. 哨兵熔岩琥珀液态玻璃滑动锁屏（Sentry Amber-Ember Slide-to-Lock）

/// 与时间滑块同源的一体成型液态玻璃滑动锁屏组件：
/// - 熔岩琥珀（`#B83B0B → #EA580C → #FB923C`）高能液柱向右推进
/// - 左侧矢量挂锁随推进进度平滑闭合锁梁
/// - 右侧动画引导箭头 `› ›` 与像素级反色文案
/// - 未达阈值松手触发 C2 弹性回弹，超过 86% 触发触感震动并确认系统锁屏
public struct CicadaSlideToLock: View {
    public var prompt: String
    public var isDark: Bool
    public var height: CGFloat
    public var onConfirmed: () -> Void

    @State private var progress: CGFloat = 0
    @State private var isDragging = false
    @State private var chevronPulse = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        prompt: String = "滑动锁屏",
        isDark: Bool,
        height: CGFloat = 50,
        onConfirmed: @escaping () -> Void
    ) {
        self.prompt = prompt
        self.isDark = isDark
        self.height = height
        self.onConfirmed = onConfirmed
    }

    public var body: some View {
        GeometryReader { geo in
            let w = max(1, geo.size.width)
            let h = geo.size.height
            let minFillW = h + 10
            let fillW = minFillW + (w - minFillW) * progress

            ZStack(alignment: .leading) {
                // 外壳玻璃底槽
                Capsule()
                    .fill(
                        isDark
                            ? Color(red: 0.14, green: 0.10, blue: 0.09)
                            : Color(red: 0.992, green: 0.962, blue: 0.942)
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                CicadaPalette.emberMid.opacity(isDark ? 0.34 : 0.24),
                                lineWidth: 1
                            )
                    )

                // 熔岩琥珀推进流液柱
                ZStack(alignment: .trailing) {
                    Capsule()
                        .fill(CicadaPalette.emberGradient)
                        .overlay(
                            Capsule()
                                .fill(
                                    LinearGradient(
                                        colors: [.white.opacity(0.32), .clear],
                                        startPoint: .top,
                                        endPoint: .center
                                    )
                                )
                                .padding(1)
                        )
                        .overlay(
                            Capsule()
                                .strokeBorder(.white.opacity(0.30), lineWidth: 1)
                        )

                    // 前沿竖向拨杆 `|`
                    Capsule()
                        .fill(.white.opacity(isDragging ? 0.96 : 0.82))
                        .frame(width: 3, height: h * 0.40)
                        .shadow(color: .white.opacity(0.65), radius: 4)
                        .padding(.trailing, 11)
                }
                .frame(width: fillW, height: h - 4)
                .padding(.horizontal, 2)
                .shadow(
                    color: CicadaPalette.emberMid.opacity(isDragging ? 0.45 : 0.25),
                    radius: isDragging ? 14 : 9,
                    y: 3
                )

                // 左侧动态锁梁挂锁图标
                Image(systemName: progress > 0.72 ? "lock.fill" : "lock.open.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .scaleEffect(progress > 0.72 ? 1.08 : 1.0)
                    .padding(.leading, 18)
                    .animation(.spring(response: 0.24, dampingFraction: 0.65), value: progress > 0.72)
                    .allowsHitTesting(false)

                // 居中像素级反色提示文字
                ZStack {
                    promptText(color: isDark ? CicadaPalette.emberBright.opacity(0.88) : CicadaPalette.emberDeep.opacity(0.86))
                    promptText(color: .white)
                        .mask(
                            HStack(spacing: 0) {
                                Rectangle().frame(width: fillW + 2)
                                Spacer(minLength: 0)
                            }
                        )
                }
                .allowsHitTesting(false)

                // 右侧呼吸引导箭头 `› ›`
                HStack(spacing: 2) {
                    Spacer()
                    Image(systemName: "chevron.right")
                        .opacity(chevronPulse ? 0.85 : 0.32)
                    Image(systemName: "chevron.right")
                        .opacity(chevronPulse ? 0.38 : 0.85)
                }
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(isDark ? CicadaPalette.emberBright : CicadaPalette.emberMid)
                .padding(.trailing, 18)
                .opacity(Double(max(0, 1 - progress * 2.2)))
                .allowsHitTesting(false)
            }
            .scaleEffect(y: isDragging ? 0.975 : 1.0)
            .animation(.spring(response: 0.24, dampingFraction: 0.74), value: isDragging)
            .contentShape(Capsule())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        isDragging = true
                        let usable = max(1, w - minFillW)
                        let next = min(max(value.translation.width / usable, 0), 1)
                        if Int(next * 5) != Int(progress * 5) {
                            CicadaHaptics.tick()
                        }
                        progress = next
                    }
                    .onEnded { _ in
                        isDragging = false
                        if progress >= 0.84 {
                            CicadaHaptics.confirm()
                            withAnimation(.spring(response: 0.24, dampingFraction: 0.82)) {
                                progress = 1.0
                            }
                            onConfirmed()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                                progress = 0
                            }
                        } else {
                            withAnimation(reduceMotion ? .easeOut(duration: 0.16) : .spring(response: 0.42, dampingFraction: 0.72)) {
                                progress = 0
                            }
                        }
                    }
            )
        }
        .frame(height: height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(prompt)
        .accessibilityHint("激活以立即锁定电脑屏幕")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
            CicadaHaptics.confirm()
            onConfirmed()
        }
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) {
                chevronPulse = true
            }
        }
    }

    private func promptText(color: Color) -> some View {
        Text(prompt)
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(color)
            .frame(maxWidth: .infinity)
            .padding(.leading, 18)
    }
}
