import AppKit
import SwiftUI

// MARK: - 蝉翼翡翠青 & 哨兵熔岩琥珀品牌色系

public enum CicadaPalette {
    // 蝉翼翡翠青（Forest Jade）— 主操作、液态玻璃租约滑块、流体开关 ON、Onboarding 进度条
    public static let jadeDeep = Color(red: 0.039, green: 0.447, blue: 0.314)       // #0A7250
    public static let jadeMid = Color(red: 0.071, green: 0.604, blue: 0.427)        // #129A6D
    public static let jadeBright = Color(red: 0.204, green: 0.788, blue: 0.592)     // #34C997

    public static let jadeDarkDeep = Color(red: 0.047, green: 0.463, blue: 0.329)   // #0C7654
    public static let jadeDarkMid = Color(red: 0.082, green: 0.639, blue: 0.455)    // #15A374
    public static let jadeDarkBright = Color(red: 0.239, green: 0.863, blue: 0.655) // #3DDCA7

    // 哨兵熔岩琥珀（Sentry Amber-Ember）— 滑动锁屏、警戒虹膜光晕
    public static let emberDeep = Color(red: 0.722, green: 0.231, blue: 0.043)      // #B83B0B
    public static let emberMid = Color(red: 0.918, green: 0.345, blue: 0.047)       // #EA580C
    public static let emberBright = Color(red: 0.984, green: 0.573, blue: 0.235)    // #FB923C

    // 危险红（系统锁屏激活态 / 撤销）
    public static let crimsonDeep = Color(red: 0.72, green: 0.11, blue: 0.14)
    public static let crimsonMid = Color(red: 0.863, green: 0.149, blue: 0.149)
    public static let crimsonBright = Color(red: 0.96, green: 0.36, blue: 0.34)

    public static func jadeGradient(isDark: Bool) -> LinearGradient {
        LinearGradient(
            colors: isDark
                ? [jadeDarkDeep, jadeDarkMid, jadeDarkBright]
                : [jadeDeep, jadeMid, jadeBright],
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

    public static func jadeAccent(isDark: Bool) -> Color {
        isDark ? jadeDarkBright : jadeMid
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
                    return Color.white.opacity(configuration.isPressed ? 0.16 : (isHovered ? 0.11 : 0.06))
                }
                return Color(white: configuration.isPressed ? 0.90 : (isHovered ? 0.93 : 0.955))
            }()

            let stroke: Color = {
                if let accentTint {
                    return accentTint.opacity(isHovered ? 0.44 : 0.28)
                }
                return isDark ? .white.opacity(isHovered ? 0.20 : 0.11) : .black.opacity(isHovered ? 0.10 : 0.05)
            }()

            configuration.label
                .frame(width: size, height: size)
                .background(fill)
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(stroke, lineWidth: 1))
                .shadow(
                    color: (accentTint ?? .black).opacity(isHovered ? (isDark ? 0.26 : 0.10) : 0),
                    radius: 8,
                    y: 3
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
                .foregroundStyle(isDark ? Color(white: 0.92) : Color(white: 0.12))
                .frame(height: height)
                .background(
                    isDark
                        ? Color.white.opacity(configuration.isPressed ? 0.16 : (isHovered ? 0.12 : 0.07))
                        : Color(white: configuration.isPressed ? 0.90 : (isHovered ? 0.93 : 0.955))
                )
                .clipShape(Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(
                            isDark ? .white.opacity(isHovered ? 0.22 : 0.12) : .black.opacity(isHovered ? 0.12 : 0.06),
                            lineWidth: 1
                        )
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
    public let tintOverride: Color?

    public var id: Value { value }

    public init(value: Value, title: String, systemImage: String? = nil, tintOverride: Color? = nil) {
        self.value = value
        self.title = title
        self.systemImage = systemImage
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
                    .fill(
                        isDark
                            ? Color(red: 0.10, green: 0.11, blue: 0.14)
                            : Color(red: 0.941, green: 0.949, blue: 0.961)
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                isDark ? .white.opacity(0.08) : .black.opacity(0.055),
                                lineWidth: 1
                            )
                    )
                    .overlay(
                        // 极微弱内凹顶影，增强陶瓷蚀刻质感
                        Capsule()
                            .stroke(Color.black.opacity(isDark ? 0.28 : 0.045), lineWidth: 1.5)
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
                                    ? [Color(red: 0.21, green: 0.23, blue: 0.27), Color(red: 0.16, green: 0.18, blue: 0.22)]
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
                                    .white.opacity(isDark ? 0.18 : 0.85),
                                    .white.opacity(0.0),
                                ],
                                startPoint: .top,
                                endPoint: UnitPoint(x: 0.5, y: 0.52)
                            )
                        )
                        .padding(1)
                    // 光学倒角亮边 + 底部极细翡翠/冷白反光丝
                    Capsule()
                        .strokeBorder(
                            LinearGradient(
                                colors: isDark
                                    ? [.white.opacity(0.32), .white.opacity(0.10)]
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
                    color: (activeOption.tintOverride ?? .black).opacity(isDark ? 0.36 : 0.10),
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
                        let activeTint = item.tintOverride ?? (isDark ? Color(white: 0.98) : Color(red: 0.05, green: 0.06, blue: 0.08))
                        let inactiveTint = isDark
                            ? Color.white.opacity(isHovered ? 0.82 : 0.56)
                            : Color(white: isHovered ? 0.24 : 0.44)

                        HStack(spacing: 5) {
                            if let symbol = item.systemImage {
                                Image(systemName: symbol)
                                    .font(.system(size: height >= 40 ? 12 : 11, weight: isActive ? .semibold : .medium))
                            }
                            Text(item.title)
                                .font(.system(size: height >= 40 ? 12.5 : 12, weight: isActive ? .semibold : .medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(isActive ? activeTint : inactiveTint)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                        .onHover { inside in
                            hoveredValue = inside ? item.value : (hoveredValue == item.value ? nil : hoveredValue)
                        }
                    }
                }
                .padding(inset)
            }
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
        .accessibilityLabel(isOn ? "已开启" : "已关闭")
        .accessibilityAddTraits(.isButton)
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

// MARK: - 3. 一体成型液态玻璃胶囊时间滑块（Monolithic Forest Jade Liquid Capsule Slider）

/// 吸收参考 GIF 精髓的一体成型液态玻璃时间滑块：
/// - 取消传统凸起圆钮；整条是一枚车削瓷白/黑曜石光学玻璃胶囊
/// - 左侧向右侧充盈的「蝉翼翡翠青」高光流液柱（系统锁屏态自动转为警示红），前沿带微光弯月面与竖向触控拨杆 `|`
/// - 左侧内置表盘图标，指针随拖动时长实时平滑旋转
/// - 槽内隐约分布阶段刻度微点（`• • • •`），右侧终点标注 `4h` 在流液经过时像素级平滑反色为纯白
public struct CicadaLiquidCapsuleSlider: View {
    @Binding public var fraction: Double
    public var isDark: Bool
    public var isDangerMode: Bool
    public var rightLabel: String
    public var height: CGFloat
    public var onCommit: ((Double) -> Void)?

    @State private var isDragging = false
    @State private var isHovered = false
    @State private var lastTickStep: Int = -1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        fraction: Binding<Double>,
        isDark: Bool,
        isDangerMode: Bool = false,
        rightLabel: String = "4h",
        height: CGFloat = 46,
        onCommit: ((Double) -> Void)? = nil
    ) {
        self._fraction = fraction
        self.isDark = isDark
        self.isDangerMode = isDangerMode
        self.rightLabel = rightLabel
        self.height = height
        self.onCommit = onCommit
    }

    public var body: some View {
        GeometryReader { geo in
            let w = max(1, geo.size.width)
            let h = geo.size.height
            let minFillW = h + 8
            let clamped = min(max(fraction, 0), 1)
            let fillW = minFillW + (w - minFillW) * clamped
            let fillGradient = isDangerMode
                ? CicadaPalette.crimsonGradient
                : CicadaPalette.jadeGradient(isDark: isDark)

            ZStack(alignment: .leading) {
                // 1. 外壳一体光学玻璃舱体
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: isDark
                                ? [Color(red: 0.12, green: 0.13, blue: 0.17), Color(red: 0.09, green: 0.10, blue: 0.13)]
                                : [Color(red: 0.935, green: 0.946, blue: 0.960), Color(red: 0.965, green: 0.972, blue: 0.982)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )

                // 2. 轨道内部四个极简阶段微点（1h / 2h / 3h / 3.5h）
                HStack(spacing: 0) {
                    ForEach(0 ..< 4, id: \.self) { idx in
                        Spacer()
                        Circle()
                            .fill(isDark ? Color.white.opacity(0.16) : Color.black.opacity(0.14))
                            .frame(width: 4, height: 4)
                        if idx == 3 { Spacer() }
                    }
                }
                .padding(.horizontal, 48)
                .allowsHitTesting(false)

                // 3. 内部充盈的液态翡翠青（或警示红）流液柱 + 弯月面反光 + 竖向拨杆 `|`
                ZStack(alignment: .trailing) {
                    Capsule()
                        .fill(fillGradient)
                        .overlay(
                            // 液面顶部丝滑弧形光泽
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

                    // 前沿微光弯月面 + 竖向触控拨杆 `|`
                    HStack(spacing: 0) {
                        Spacer()
                        Capsule()
                            .fill(.white.opacity(isDragging ? 0.96 : 0.80))
                            .frame(width: 3, height: isDragging ? h * 0.44 : h * 0.36)
                            .shadow(color: .white.opacity(0.65), radius: 4)
                            .padding(.trailing, 11)
                    }
                }
                .frame(width: fillW, height: h - 4)
                .padding(.horizontal, 2)
                .shadow(
                    color: (isDangerMode ? CicadaPalette.crimsonMid : CicadaPalette.jadeMid)
                        .opacity(isDragging ? 0.42 : 0.24),
                    radius: isDragging ? 14 : 9,
                    y: 3
                )

                // 4. 左侧动态旋转表盘图标
                RotatingClockGlyph(progress: clamped)
                    .frame(width: 18, height: 18)
                    .padding(.leading, 15)
                    .allowsHitTesting(false)

                // 5. 右侧 4h 标签：像素级按液面边界双层裁切反色
                ZStack {
                    rightEndLabel(color: isDark ? .white.opacity(0.54) : Color(white: 0.42))
                    rightEndLabel(color: .white)
                        .mask(
                            HStack(spacing: 0) {
                                Rectangle().frame(width: fillW + 2)
                                Spacer(minLength: 0)
                            }
                        )
                }
                .allowsHitTesting(false)

                // 6. 外壳顶部玻璃折射高光与精致边线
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
                        isDragging = true
                        let usable = max(1, w - minFillW)
                        let raw = (value.location.x - minFillW * 0.5) / usable
                        let clampedFrac = min(max(raw, 0), 1)
                        let step = Int((clampedFrac * 14.0).rounded())
                        let snapped = Double(step) / 14.0
                        if step != lastTickStep {
                            lastTickStep = step
                            CicadaHaptics.tick()
                        }
                        fraction = snapped
                    }
                    .onEnded { _ in
                        isDragging = false
                        CicadaHaptics.confirm()
                        onCommit?(fraction)
                    }
            )
        }
        .frame(height: height)
    }

    private func rightEndLabel(color: Color) -> some View {
        HStack {
            Spacer()
            Text(rightLabel)
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundStyle(color)
                .padding(.trailing, 16)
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
        prompt: String = "滑动确认进入系统锁屏",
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
