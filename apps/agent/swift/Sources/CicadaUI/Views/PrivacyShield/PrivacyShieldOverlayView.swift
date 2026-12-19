import AppKit
import LocalAuthentication
import LocalAuthenticationEmbeddedUI
import SwiftUI

/// 原生 macOS 窗口背后光学模糊材质桥接（`NSVisualEffectView.BlendingMode.behindWindow`），
/// 让底层真实桌面与运行中的窗口透过半透明幕帘产生光学模糊，同时保持 WindowServer 持续活跃。
struct BehindWindowBlurView: NSViewRepresentable {
    var material: NSVisualEffectView.Material
    var appearance: NSAppearance.Name?

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.blendingMode = .behindWindow
        view.state = .active
        view.material = material
        if let appearance {
            view.appearance = NSAppearance(named: appearance)
        }
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.appearance = appearance.flatMap { NSAppearance(named: $0) }
    }
}

/// 全屏透明光学隐私幕帘：底层直接透出真实窗口，天光与天气全自动随定位/时钟演进。
public struct PrivacyShieldOverlayView: View {
    @ObservedObject public var model: PrivacyShieldModel
    public let enablePassiveTouchID: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var peekFraction: CGFloat = 0
    @State private var loupeNormPoint: CGPoint?
    @State private var recondenseNonce: Int = 0
    @State private var isUnlocking: Bool = false
    @State private var passiveTouchIDArmed: Bool = false

    public init(model: PrivacyShieldModel, enablePassiveTouchID: Bool = false) {
        self.model = model
        self.enablePassiveTouchID = enablePassiveTouchID
    }

    public var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { timeline in
            let atmosphere = CircadianAtmosphere.compute(date: timeline.date, slotOverride: model.solarSlot, environment: model.environment)
            let isDark = atmosphere.isDark

            ZStack {
                PrivacyShieldSurface(model: model, isDark: isDark, peekFraction: $peekFraction, loupeNormPoint: $loupeNormPoint,
                                     recondenseNonce: recondenseNonce, bottomInset: 88)
                if let weather = model.environment.currentWeather(at: timeline.date) {
                    WeatherCredit(weather: weather, shield: model, isDark: isDark)
                        .padding(DesignMetrics.Spacing.s6)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                }

                // ========== LAYER 2：极净居中时刻与状态胶囊 ==========
                if peekFraction < 0.08 && loupeNormPoint == nil {
                    VStack(spacing: DesignMetrics.Spacing.s3) {
                        Text(formattedClock(from: timeline.date))
                            .font(.system(size: 82, weight: .light))
                            .monospacedDigit()
                            .tracking(-2.4)
                            .foregroundStyle(isDark ? Color(white: 0.98) : Color(red: 0.07, green: 0.08, blue: 0.10))
                            .shadow(
                                color: isDark ? .black.opacity(0.42) : .white.opacity(0.88),
                                radius: 18,
                                y: 2
                            )

                        if !model.isThemeHubOpen {
                            HStack(spacing: 7) {
                                Circle()
                                    .fill(model.authErrorMessage == nil ? CicadaPalette.jadeAccent(isDark: isDark) : CicadaPalette.crimsonAccent(isDark: isDark))
                                    .frame(width: 6, height: 6)
                                    .shadow(
                                        color: (model.authErrorMessage == nil ? CicadaPalette.jadeBright : CicadaPalette.crimsonMid).opacity(0.70),
                                        radius: 4
                                    )
                                Text(statusCaption(atmosphere: atmosphere, date: timeline.date))
                                    .font(CicadaTypography.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(isDark ? Color.white.opacity(0.88) : CicadaPalette.inkPrimary(isDark: false).opacity(0.84))
                            }
                            .padding(.horizontal, DesignMetrics.Spacing.s4)
                            .frame(height: 32)
                            .background(glassBackground(isDark: isDark))
                            .clipShape(Capsule())
                            .overlay(glassBorder(isDark: isDark, shape: Capsule()))
                            .shadow(color: .black.opacity(isDark ? 0.34 : 0.08), radius: 12, y: 4)
                        }

                        if let err = model.authErrorMessage {
                            Text(err)
                                .font(CicadaTypography.caption)
                                .foregroundStyle(CicadaPalette.crimsonAccent(isDark: isDark))
                                .padding(.horizontal, DesignMetrics.Spacing.s3)
                                .padding(.vertical, 6)
                                .background(glassBackground(isDark: isDark))
                                .clipShape(Capsule())
                                .padding(.top, DesignMetrics.Spacing.s1)
                        }
                    }
                    .padding(.bottom, model.isThemeHubOpen ? 390 : 80)
                    .animation(reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.36, dampingFraction: 0.88), value: model.isThemeHubOpen)
                    .allowsHitTesting(false)
                }

                // ========== LAYER 3：底部居中 Touch ID 无感直解胶囊（保留 LAAuthenticationView 被动传感常驻） ==========
                let showUnlockPill = !model.isThemeHubOpen && peekFraction < 0.08 && loupeNormPoint == nil
                VStack {
                    Spacer()
                    Button {
                        guard !isUnlocking else { return }
                        isUnlocking = true
                        Task {
                            await model.requestUnlock()
                            isUnlocking = false
                        }
                    } label: {
                        HStack(spacing: 10) {
                            if enablePassiveTouchID {
                                EmbeddedPassiveTouchIDView(
                                    isEnabled: model.isEngaged,
                                    isPaused: isUnlocking,
                                    onArmedChanged: { armed in
                                        passiveTouchIDArmed = armed
                                    },
                                    onAuthenticated: {
                                        model.completeAuthenticatedUnlock()
                                    },
                                    onFailedAttempt: {
                                        model.recordFailedUnlockAttempt(reason: "指纹未匹配")
                                    },
                                    onBiometryLockedOut: {
                                        passiveTouchIDArmed = false
                                        model.authErrorMessage = "指纹已锁定，轻点此处输入密码"
                                    }
                                )
                                .frame(width: passiveTouchIDArmed ? 24 : 0, height: 24)
                                .opacity(passiveTouchIDArmed ? 1 : 0)
                            }
                            if !passiveTouchIDArmed {
                                Image(systemName: "touchid")
                                    .font(.system(size: 16, weight: .medium))
                                    .foregroundStyle(CicadaPalette.jadeAccent(isDark: isDark))
                            }
                            Text(unlockCapsuleText)
                                .font(.system(size: 13, weight: .medium))
                        }
                        .foregroundStyle(isDark ? .white : Color(white: 0.06))
                        .padding(.horizontal, 20)
                        .frame(height: 46)
                        .background(glassBackground(isDark: isDark))
                        .clipShape(Capsule())
                        .overlay(glassBorder(isDark: isDark, shape: Capsule()))
                        .shadow(color: .black.opacity(isDark ? 0.45 : 0.14), radius: 22, y: 10)
                    }
                    .buttonStyle(CicadaTactileButtonStyle(pressedScale: 0.96, hoverScale: 1.02))
                    .padding(.bottom, 30)
                }
                .opacity(showUnlockPill ? 1 : 0)
                .allowsHitTesting(showUnlockPill)
                .animation(.easeOut(duration: 0.18), value: showUnlockPill)

                // ========== LAYER 4：内置 Cut-Crystal 液态玻璃「主题中心」 ==========
                if model.isThemeHubOpen {
                    Color.black.opacity(0.001)
                        .ignoresSafeArea()
                        .onTapGesture {
                            withAnimation(.spring(response: 0.32, dampingFraction: 0.88)) {
                                model.isThemeHubOpen = false
                            }
                        }

                    VStack {
                        Spacer()
                        PrivacyShieldThemeHubView(model: model, isDark: isDark)
                            .padding(.bottom, 76)
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
                    }
                }

                // ========== LAYER 5：左右下角极简纯图标液态玻璃圆钮（零文字，无 4 框框） ==========
                VStack {
                    Spacer()
                    HStack {
                        bottomLeftThemeOrb(isDark: isDark)
                        Spacer()
                        bottomRightActionOrbs(isDark: isDark)
                    }
                    .padding(.horizontal, 26)
                    .padding(.bottom, 22)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea()
        }
    }

    private var unlockCapsuleText: String {
        if isUnlocking {
            return "正在验证…"
        }
        if passiveTouchIDArmed {
            return "轻触指纹解锁，或点此输密码"
        }
        return model.activeTheme.unlockPrompt
    }

    // MARK: - Bottom Corner Icon-Only Liquid Glass Orbs (42×42)

    private func bottomLeftThemeOrb(isDark: Bool) -> some View {
        Button {
            withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.34, dampingFraction: 0.84)) {
                model.isThemeHubOpen.toggle()
            }
        } label: {
            Image(systemName: "paintpalette.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(
                    model.isThemeHubOpen
                        ? Color.white
                        : (isDark ? Color.white.opacity(0.90) : Color(white: 0.10))
                )
                .frame(width: 42, height: 42)
                .background(
                    Group {
                        if model.isThemeHubOpen {
                            CicadaPalette.jadeButtonGradient(isDark: isDark)
                        } else {
                            glassBackground(isDark: isDark)
                        }
                    }
                )
                .clipShape(Circle())
                .overlay(glassBorder(isDark: isDark, shape: Circle()))
                .shadow(
                    color: (model.isThemeHubOpen ? CicadaPalette.jadeMid : .black).opacity(isDark ? 0.44 : 0.15),
                    radius: 14,
                    y: 6
                )
        }
        .buttonStyle(CicadaTactileButtonStyle(pressedScale: 0.90, hoverScale: 1.06))
        .help("切换材质")
        .accessibilityLabel("切换材质")
    }

    private func bottomRightActionOrbs(isDark: Bool) -> some View {
        HStack(spacing: 10) {
            if model.activeTheme == .rainFog && !model.wipePoints.isEmpty {
                Button {
                    model.clearWipes()
                    recondenseNonce += 1
                } label: {
                    Image(systemName: "drop.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(CicadaPalette.jadeAccent(isDark: isDark))
                        .frame(width: 42, height: 42)
                        .background(glassBackground(isDark: isDark))
                        .clipShape(Circle())
                        .overlay(glassBorder(isDark: isDark, shape: Circle()))
                        .shadow(color: .black.opacity(isDark ? 0.40 : 0.13), radius: 14, y: 6)
                }
                .buttonStyle(CicadaTactileButtonStyle(pressedScale: 0.90, hoverScale: 1.06))
                .help("恢复水雾")
                .accessibilityLabel("恢复水雾")
                .transition(.scale.combined(with: .opacity))
            }

            Button {
                model.onEscalateToSystemLock?()
            } label: {
                Image(systemName: "lock.fill")
                    .font(.system(size: 15.5, weight: .semibold))
                    .foregroundStyle(isDark ? Color.white.opacity(0.90) : Color(white: 0.10))
                    .frame(width: 42, height: 42)
                    .background(glassBackground(isDark: isDark))
                    .clipShape(Circle())
                    .overlay(glassBorder(isDark: isDark, shape: Circle()))
                    .shadow(color: .black.opacity(isDark ? 0.40 : 0.13), radius: 14, y: 6)
            }
            .buttonStyle(CicadaTactileButtonStyle(pressedScale: 0.90, hoverScale: 1.06))
            .help("立即锁屏")
            .accessibilityLabel("立即锁屏")
        }
        .animation(.spring(response: 0.30, dampingFraction: 0.80), value: model.wipePoints.isEmpty)
    }

    // MARK: - Helpers

    private func formattedClock(from date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }

    private func statusCaption(atmosphere: CircadianAtmosphere, date: Date) -> String {
        if let weather = model.environment.currentWeather(at: date) {
            let temp = String(format: "%.0f°C", weather.celsius)
            let cond = weather.kind == .dry ? "晴好" : weather.kind.rawValue
            return "\(model.activeTheme.displayName) · \(cond) \(temp)"
        }
        switch model.activeTheme {
        case .sheerSilk:
            return atmosphere.goldenFactor > 0.45 ? "日照白纱 · 暖阳柔光" : "日照白纱 · 自然光影"
        case .flutedGlass:
            return "长虹玻璃 · 屏幕防窥中"
        case .rainFog:
            return model.wipePoints.isEmpty ? "擦雾雨窗 · 滑动可临时看桌面" : "即将自动恢复水雾"
        }
    }

    private func glassBackground(isDark: Bool) -> some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial)
            LinearGradient(
                colors: isDark
                    ? [Color(red: 0.10, green: 0.12, blue: 0.16).opacity(0.72), Color(red: 0.06, green: 0.07, blue: 0.10).opacity(0.82)]
                    : [Color.white.opacity(0.82), Color.white.opacity(0.62)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }

    private func glassBorder<S: InsettableShape>(isDark: Bool, shape: S) -> some View {
        shape.strokeBorder(
            LinearGradient(
                colors: isDark
                    ? [Color.white.opacity(0.24), Color.white.opacity(0.08)]
                    : [Color.white, Color.black.opacity(0.08)],
                startPoint: .top,
                endPoint: .bottom
            ),
            lineWidth: 1
        )
    }
}

/// 窗口背后光学模糊 + 全自动 Metal 物理覆层（底层直接透出用户真实窗口）。
struct PrivacyShieldSurface: View {
    @ObservedObject var model: PrivacyShieldModel
    let isDark: Bool
    @Binding var peekFraction: CGFloat
    @Binding var loupeNormPoint: CGPoint?
    let recondenseNonce: Int
    let bottomInset: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var cursorNormPoint = CGPoint(x: 0.42, y: 0.45)
    @State private var lastWipeNormPoint: CGPoint?
    @State private var wipeSegment: (prev: CGPoint, curr: CGPoint, nonce: Int)?
    @State private var wipeNonce: Int = 0

    var body: some View {
        GeometryReader { geo in
            ZStack {
                // 底层原生 macOS 窗口背后光学模糊（在白纱拉开、长虹 0V 透视镜、雨窗擦开处同步挖空通透，直接露出真实桌面窗口）
                BehindWindowBlurView(
                    material: isDark ? .hudWindow : .underWindowBackground,
                    appearance: isDark ? .darkAqua : .aqua
                )
                .mask {
                    ZStack {
                        Rectangle().fill(.white)
                        if model.activeTheme == .sheerSilk && peekFraction > 0.01 {
                            let gapW = geo.size.width * peekFraction * 0.92
                            Rectangle()
                                .fill(.black)
                                .frame(width: gapW, height: geo.size.height)
                                .blur(radius: 12)
                                .blendMode(.destinationOut)
                        } else if model.activeTheme == .flutedGlass, let pt = loupeNormPoint {
                            let diameter = geo.size.height * 0.23
                            Circle()
                                .fill(.black)
                                .frame(width: diameter, height: diameter)
                                .blur(radius: 10)
                                .position(x: pt.x * geo.size.width, y: pt.y * geo.size.height)
                                .blendMode(.destinationOut)
                        } else if model.activeTheme == .rainFog {
                            ForEach(model.wipePoints) { pt in
                                Circle()
                                    .fill(.black)
                                    .frame(width: pt.radius * 2, height: pt.radius * 2)
                                    .blur(radius: 18)
                                    .position(x: pt.x * geo.size.width, y: pt.y * geo.size.height)
                                    .blendMode(.destinationOut)
                            }
                        }
                    }
                    .compositingGroup()
                }
                .allowsHitTesting(false)

                MetalPrivacyShieldView(
                    activeTheme: model.activeTheme,
                    solarSlot: model.solarSlot,
                    peekFraction: peekFraction,
                    cursorPoint: cursorNormPoint,
                    loupePoint: loupeNormPoint,
                    environment: model.environment,
                    reduceMotion: reduceMotion,
                    wipeSegment: wipeSegment,
                    recondenseNonce: recondenseNonce
                )
                .allowsHitTesting(false)

                // 全屏物理交互热区（避开底部 88pt 图标圆钮与 Touch ID 胶囊）
                if !model.isThemeHubOpen {
                    Color.clear
                        .contentShape(Rectangle())
                        .padding(.bottom, bottomInset)
                        .onContinuousHover { phase in
                            if model.activeTheme != .rainFog, case .active(let loc) = phase {
                                let w = max(1, geo.size.width)
                                let h = max(1, geo.size.height)
                                let nx = max(0, min(1, loc.x / w))
                                let ny = max(0, min(1, loc.y / h))
                                cursorNormPoint = CGPoint(x: nx, y: ny)
                            }
                        }
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { value in
                                    let w = max(1, geo.size.width)
                                    let h = max(1, geo.size.height)
                                    let nx = max(0, min(1, value.location.x / w))
                                    let ny = max(0, min(1, value.location.y / h))
                                    cursorNormPoint = CGPoint(x: nx, y: ny)

                                    switch model.activeTheme {
                                    case .sheerSilk:
                                        let dist = abs(value.translation.width)
                                        if dist > 6 {
                                            peekFraction = min(0.40, max(0.03, dist / (w * 0.5)))
                                        }
                                    case .flutedGlass:
                                        loupeNormPoint = CGPoint(x: nx, y: ny)
                                    case .rainFog:
                                        let curr = CGPoint(x: nx, y: ny)
                                        let prev = lastWipeNormPoint ?? curr
                                        lastWipeNormPoint = curr
                                        wipeNonce += 1
                                        wipeSegment = (prev: prev, curr: curr, nonce: wipeNonce)
                                        model.appendWipePoint(normalizedX: Double(nx), normalizedY: Double(ny))
                                    }
                                }
                                .onEnded { _ in
                                    switch model.activeTheme {
                                    case .sheerSilk:
                                        withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.58, dampingFraction: 0.80)) {
                                            peekFraction = 0
                                        }
                                    case .flutedGlass:
                                        loupeNormPoint = nil
                                    case .rainFog:
                                        lastWipeNormPoint = nil
                                    }
                                }
                        )
                }
            }
        }
    }
}

/// 仅切换光学材质（天光与天气全自动随定位/时钟演进，零手动选项）。选中即生效，轻点外部即可收起。
struct PrivacyShieldThemeHubView: View {
    @ObservedObject var model: PrivacyShieldModel
    let isDark: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: DesignMetrics.Spacing.s4) {
            VStack(alignment: .leading, spacing: DesignMetrics.Spacing.s1) {
                Text("幕帘材质")
                    .font(CicadaTypography.sectionTitle)
                    .tracking(-0.3)
                    .foregroundStyle(inkPrimary)
                Text("光影随所在时间与天气自动变化，点选即切换。")
                    .font(CicadaTypography.caption)
                    .foregroundStyle(inkSecondary)
            }

            HStack(spacing: DesignMetrics.Spacing.s4) {
                ForEach(PrivacyShieldTheme.allCases) { theme in
                    themeCard(theme)
                }
            }
        }
        .padding(DesignMetrics.Spacing.s6)
        .frame(width: 740)
        .background(
            ZStack {
                Rectangle().fill(.ultraThinMaterial)
                LinearGradient(
                    colors: isDark
                        ? [Color(red: 0.10, green: 0.12, blue: 0.16).opacity(0.84), Color(red: 0.06, green: 0.07, blue: 0.10).opacity(0.92)]
                        : [Color.white.opacity(0.88), Color.white.opacity(0.74)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: DesignMetrics.Radius.x2l, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DesignMetrics.Radius.x2l, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: isDark
                            ? [Color.white.opacity(0.22), Color.white.opacity(0.08)]
                            : [Color.white, Color.black.opacity(0.08)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 1
                )
        )
        .shadow(color: .black.opacity(isDark ? 0.56 : 0.16), radius: 36, y: 16)
    }

    private func themeCard(_ theme: PrivacyShieldTheme) -> some View {
        let selected = model.activeTheme == theme
        let jade = CicadaPalette.jadeAccent(isDark: isDark)
        let dotColor: Color = selected ? jade : (isDark ? Color.white.opacity(0.20) : Color.black.opacity(0.15))
        let bgColor: Color = selected
            ? (isDark ? CicadaPalette.jadeMid.opacity(0.14) : Color.white.opacity(0.96))
            : (isDark ? Color.white.opacity(0.03) : Color.white.opacity(0.55))
        let borderColor: Color = selected
            ? jade.opacity(isDark ? 0.82 : 0.72)
            : (isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.08))

        return Button {
            CicadaHaptics.tick()
            withAnimation(.spring(response: 0.30, dampingFraction: 0.78)) {
                model.activeTheme = theme
            }
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                thumbnail(for: theme)
                    .frame(height: 112)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(Color.black.opacity(0.08), lineWidth: 0.6)
                    )

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(theme.displayName)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(inkPrimary)
                        Text(theme.shortSubtitle)
                            .font(.system(size: 11.5))
                            .foregroundStyle(inkSecondary)
                    }
                    Spacer()
                    ZStack {
                        if selected {
                            Circle()
                                .fill(jade.opacity(0.20))
                                .frame(width: 16, height: 16)
                        }
                        Circle()
                            .fill(dotColor)
                            .frame(width: 7, height: 7)
                    }
                }
                .padding(.horizontal, 2)
            }
            .padding(DesignMetrics.Spacing.s3)
            .background(bgColor)
            .clipShape(RoundedRectangle(cornerRadius: DesignMetrics.Radius.lg, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: DesignMetrics.Radius.lg, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: selected ? 1.5 : 1)
            )
        }
        .buttonStyle(CicadaTactileButtonStyle(pressedScale: 0.965, hoverScale: 1.02))
    }

    @ViewBuilder
    private func thumbnail(for theme: PrivacyShieldTheme) -> some View {
        switch theme {
        case .sheerSilk:
            ZStack {
                LinearGradient(
                    colors: [Color(red: 0.94, green: 0.91, blue: 0.87), Color(red: 0.97, green: 0.87, blue: 0.76)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                HStack(spacing: 12) {
                    RoundedRectangle(cornerRadius: 8).fill(.white.opacity(0.55)).frame(width: 60, height: 66).blur(radius: 4)
                    RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.20)).frame(width: 82, height: 68).blur(radius: 5)
                }
            }
        case .flutedGlass:
            ZStack {
                LinearGradient(
                    colors: [Color(red: 0.58, green: 0.64, blue: 0.72), Color(red: 0.16, green: 0.21, blue: 0.30)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(LinearGradient(colors: [.white, Color.blue.opacity(0.45), Color.yellow.opacity(0.45), Color.green.opacity(0.45)], startPoint: .top, endPoint: .bottom))
                        .frame(width: 64, height: 70)
                        .blur(radius: 5)
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.black.opacity(0.65))
                        .frame(width: 82, height: 72)
                        .blur(radius: 4)
                }
                Canvas { context, size in
                    let pitch: CGFloat = 10
                    for x in stride(from: CGFloat(0), to: size.width, by: pitch) {
                        let rect = CGRect(x: x, y: 0, width: pitch, height: size.height)
                        context.fill(
                            Path(rect),
                            with: .linearGradient(
                                Gradient(colors: [.white.opacity(0.48), .clear, .black.opacity(0.22)]),
                                startPoint: CGPoint(x: x, y: 0),
                                endPoint: CGPoint(x: x + pitch, y: 0)
                            )
                        )
                    }
                }
            }
        case .rainFog:
            ZStack {
                LinearGradient(
                    colors: [Color(red: 0.22, green: 0.30, blue: 0.42), Color(red: 0.08, green: 0.12, blue: 0.20)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 8).fill(.white.opacity(0.28)).frame(width: 58, height: 64).blur(radius: 6)
                    RoundedRectangle(cornerRadius: 8).fill(Color.cyan.opacity(0.20)).frame(width: 78, height: 68).blur(radius: 7)
                }
                Canvas { context, size in
                    let drops: [(CGFloat, CGFloat, CGFloat)] = [
                        (0.22, 0.30, 5.0), (0.48, 0.22, 6.5), (0.74, 0.42, 5.5),
                        (0.32, 0.68, 4.5), (0.64, 0.72, 6.0), (0.82, 0.20, 4.0),
                    ]
                    for (nx, ny, r) in drops {
                        let rect = CGRect(x: nx * size.width - r, y: ny * size.height - r * 1.15, width: r * 2, height: r * 2.3)
                        context.fill(Path(ellipseIn: rect), with: .color(.white.opacity(0.28)))
                        let spec = CGRect(x: rect.minX + r * 0.45, y: rect.minY + r * 0.35, width: r * 0.5, height: r * 0.5)
                        context.fill(Path(ellipseIn: spec), with: .color(.white.opacity(0.85)))
                    }
                }
            }
        }
    }

    private var inkPrimary: Color { CicadaPalette.inkPrimary(isDark: isDark) }
    private var inkSecondary: Color { CicadaPalette.inkSecondary(isDark: isDark) }
}

// MARK: - Embedded Passive Touch ID / Apple Watch (LAAuthenticationView)

/// 借助 macOS 12+ 原生 `LAAuthenticationView` 将 Touch ID / Apple Watch 生物识别直接内嵌进幕帘底部胶囊：
/// 幕帘出现后自动开始被动监听，用户无需点击按钮，直接把手指轻放在 Touch ID 传感器上即可完成原生指纹解锁（无额外系统弹窗）。
struct EmbeddedPassiveTouchIDView: NSViewRepresentable {
    var isEnabled: Bool
    var isPaused: Bool
    var onArmedChanged: (Bool) -> Void
    var onAuthenticated: () -> Void
    var onFailedAttempt: () -> Void
    var onBiometryLockedOut: () -> Void

    func makeNSView(context: Context) -> PassiveTouchIDContainerView {
        let view = PassiveTouchIDContainerView()
        view.onArmedChanged = onArmedChanged
        view.onAuthenticated = onAuthenticated
        view.onFailedAttempt = onFailedAttempt
        view.onBiometryLockedOut = onBiometryLockedOut
        view.configure(isEnabled: isEnabled, isPaused: isPaused)
        return view
    }

    func updateNSView(_ nsView: PassiveTouchIDContainerView, context: Context) {
        nsView.onArmedChanged = onArmedChanged
        nsView.onAuthenticated = onAuthenticated
        nsView.onFailedAttempt = onFailedAttempt
        nsView.onBiometryLockedOut = onBiometryLockedOut
        nsView.configure(isEnabled: isEnabled, isPaused: isPaused)
    }

    static func dismantleNSView(_ nsView: PassiveTouchIDContainerView, coordinator: ()) {
        nsView.stopAll()
    }
}

@MainActor
final class PassiveTouchIDContainerView: NSView {
    var onArmedChanged: ((Bool) -> Void)?
    var onAuthenticated: (() -> Void)?
    var onFailedAttempt: (() -> Void)?
    var onBiometryLockedOut: (() -> Void)?

    private var isEnabled = false
    private var isPaused = false
    private var isEvaluating = false
    private var isBiometryLockedOut = false

    private var laContext: LAContext?
    private var authView: LAAuthenticationView?
    private var evaluationID = UUID()
    private var rearmWorkItem: DispatchWorkItem?
    private var observers: [NSObjectProtocol] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        rearmWorkItem?.cancel()
        laContext?.invalidate()
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func configure(isEnabled: Bool, isPaused: Bool) {
        let wasEnabled = self.isEnabled
        self.isEnabled = isEnabled
        self.isPaused = isPaused

        if !wasEnabled && isEnabled {
            isBiometryLockedOut = false
        }

        if !isEnabled || isPaused {
            teardownEvaluation(notifyUnarmed: !isEnabled)
            return
        }

        if window != nil, !isEvaluating, !isBiometryLockedOut {
            scheduleArm(after: 0.08)
        }
    }

    func stopAll() {
        isEnabled = false
        removeWindowObservers()
        teardownEvaluation(notifyUnarmed: true)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeWindowObservers()

        guard let win = window else {
            teardownEvaluation(notifyUnarmed: true)
            return
        }

        let center = NotificationCenter.default
        let keyObs = center.addObserver(
            forName: NSWindow.didBecomeKeyNotification,
            object: win,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isEnabled, !self.isPaused, !self.isEvaluating, !self.isBiometryLockedOut else { return }
                self.scheduleArm(after: 0.08)
            }
        }
        let appObs = center.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isEnabled, !self.isPaused, !self.isEvaluating, !self.isBiometryLockedOut else { return }
                self.scheduleArm(after: 0.12)
            }
        }
        observers = [keyObs, appObs]

        if isEnabled, !isPaused, !isBiometryLockedOut {
            scheduleArm(after: 0.12)
        }
    }

    private func removeWindowObservers() {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers.removeAll()
    }

    private func scheduleArm(after delay: TimeInterval) {
        rearmWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                self?.armIfPossible()
            }
        }
        rearmWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func teardownEvaluation(notifyUnarmed: Bool) {
        rearmWorkItem?.cancel()
        rearmWorkItem = nil
        evaluationID = UUID()
        isEvaluating = false

        laContext?.invalidate()
        laContext = nil

        authView?.removeFromSuperview()
        authView = nil

        if notifyUnarmed {
            onArmedChanged?(false)
        }
    }

    private func armIfPossible() {
        guard isEnabled, !isPaused, !isBiometryLockedOut, window != nil else { return }

        teardownEvaluation(notifyUnarmed: false)

        let context = LAContext()
        context.localizedFallbackTitle = ""
        guard let policy = Self.preferredPassivePolicy(for: context) else {
            onArmedChanged?(false)
            return
        }

        let embedded = LAAuthenticationView(context: context, controlSize: .small)
        embedded.translatesAutoresizingMaskIntoConstraints = false
        addSubview(embedded)
        NSLayoutConstraint.activate([
            embedded.centerXAnchor.constraint(equalTo: centerXAnchor),
            embedded.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        let currentID = UUID()
        evaluationID = currentID
        laContext = context
        authView = embedded
        isEvaluating = true
        onArmedChanged?(true)

        // 延迟一个 runloop tick，确保 LAAuthenticationView 已完成窗口挂载与布局，避免回退为系统模态弹窗。
        DispatchQueue.main.async { [weak self] in
            guard let self, self.evaluationID == currentID, self.isEnabled, !self.isPaused else { return }
            context.evaluatePolicy(policy, localizedReason: "解除屏幕防窥") { [weak self] success, error in
                Task { @MainActor [weak self] in
                    guard let self, self.evaluationID == currentID else { return }
                    self.isEvaluating = false

                    if success {
                        // 短暂保留约 220ms 让原生 Touch ID 绿色对勾动效展示完整后再揭开幕帘。
                        try? await Task.sleep(nanoseconds: 220_000_000)
                        guard self.evaluationID == currentID, self.isEnabled else { return }
                        self.onAuthenticated?()
                        return
                    }

                    let code = (error as? LAError)?.code
                    switch code {
                    case .biometryLockout:
                        self.isBiometryLockedOut = true
                        self.teardownEvaluation(notifyUnarmed: true)
                        self.onBiometryLockedOut?()
                    case .authenticationFailed:
                        self.onFailedAttempt?()
                        if self.isEnabled, !self.isPaused {
                            self.scheduleArm(after: 0.55)
                        }
                    case .userCancel, .systemCancel, .appCancel:
                        if self.isEnabled, !self.isPaused, self.window != nil {
                            self.scheduleArm(after: 0.9)
                        }
                    default:
                        self.teardownEvaluation(notifyUnarmed: true)
                    }
                }
            }
        }
    }

    private static func preferredPassivePolicy(for context: LAContext) -> LAPolicy? {
        var error: NSError?
        if #available(macOS 15.0, *) {
            if context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometricsOrCompanion, error: &error) {
                return .deviceOwnerAuthenticationWithBiometricsOrCompanion
            }
        } else {
            if context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometricsOrWatch, error: &error) {
                return .deviceOwnerAuthenticationWithBiometricsOrWatch
            }
        }
        error = nil
        if context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) {
            return .deviceOwnerAuthenticationWithBiometrics
        }
        return nil
    }
}
