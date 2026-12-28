import AppKit
import Combine
import LocalAuthentication
import LocalAuthenticationEmbeddedUI
import SwiftUI

/// 幕帘内的本机手势。坐标原点在当前屏幕左上角，单位为点。
public enum ShieldPointerEvent {
    case moved(CGPoint), pressed(CGPoint), dragged(CGPoint)
    case released, exited
}

private struct ShieldControl {
    let frame: CGRect
    let action: () -> Void
}

private struct ShieldControlsKey: PreferenceKey {
    static var defaultValue: [ShieldControl] { [] }

    static func reduce(value: inout [ShieldControl], nextValue: () -> [ShieldControl]) {
        value += nextValue()
    }
}

extension View {
    /// 在不接管远程窗口焦点的情况下，按实际布局接收本机指针。绝不向系统重放点击。
    func shieldPointerAction(enabled: Bool = true, _ action: @escaping () -> Void) -> some View {
        background(GeometryReader { geometry in
            Color.clear.preference(
                key: ShieldControlsKey.self,
                value: enabled ? [ShieldControl(frame: geometry.frame(in: .named("curtain")), action: action)] : []
            )
        })
    }
}

func shieldButton<Label: View>(
    enabled: Bool = true, action: @escaping () -> Void, @ViewBuilder label: () -> Label
) -> some View {
    Button(action: action, label: label).shieldPointerAction(enabled: enabled, action)
}

/// 每块屏幕各自接收事件。按下和松开都在同一个控件内才触发，擦过按钮不会误触。
private final class ShieldPointerRouter {
    let surface = PassthroughSubject<ShieldPointerEvent, Never>()
    private var pressed: CGRect?

    func route(_ event: ShieldPointerEvent, controls: [ShieldControl]) {
        switch event {
        case let .pressed(point):
            pressed = controls.last { $0.frame.contains(point) }?.frame
            if pressed != nil { return }
        case let .dragged(point):
            if let pressed {
                if !pressed.contains(point) { self.pressed = nil }
                return
            }
        case .released:
            if let pressed {
                self.pressed = nil
                controls.last { $0.frame == pressed }?.action()
                return
            }
        case .exited: pressed = nil
        case .moved: break
        }
        surface.send(event)
    }
}

/// 幕帘只接收本机手势，远程桌面保留自己的指针和键盘焦点。
public struct PrivacyShieldOverlayView: View {
    @ObservedObject public var model: PrivacyShieldModel
    public let enablePassiveTouchID: Bool
    private let pointer: PassthroughSubject<ShieldPointerEvent, Never>
    @State private var router = ShieldPointerRouter()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var isRevealing = false
    @State private var controlHintDismissed = false
    @State private var recondenseNonce: Int = 0
    @State private var passiveTouchIDArmed: Bool = false
    @State private var supportsBiometry: Bool = Self.detectBiometrySupport()
    @State private var clockScheduleAnchor: Date = Self.alignedMinuteStart()

    public init(
        model: PrivacyShieldModel,
        enablePassiveTouchID: Bool = false,
        pointer: PassthroughSubject<ShieldPointerEvent, Never> = .init()
    ) {
        self.pointer = pointer
        self.model = model
        self.enablePassiveTouchID = enablePassiveTouchID
    }

    private static func alignedMinuteStart(from date: Date = Date()) -> Date {
        let minuteFloor = floor(date.timeIntervalSinceReferenceDate / 60.0) * 60.0
        return Date(timeIntervalSinceReferenceDate: minuteFloor)
    }

    private static func detectBiometrySupport() -> Bool {
        let context = LAContext()
        var error: NSError?
        return context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
    }

    private var captionFade: Animation {
        .easeInOut(duration: isRevealing || reduceMotion ? 0.14 : 0.48)
    }

    public var body: some View {
        TimelineView(.periodic(from: clockScheduleAnchor, by: 60)) { timeline in
            let atmosphere = CircadianAtmosphere.compute(date: timeline.date, slotOverride: model.solarSlot, environment: model.environment)
            let isDark = atmosphere.isDark

            ZStack {
                PrivacyShieldSurface(model: model, isRevealing: $isRevealing, recondenseNonce: recondenseNonce, pointer: router.surface)
                    .allowsHitTesting(model.inputMode.allowsLocalControls)
                HStack(alignment: .top) {
                    if model.inputMode.allowsLocalControls, let openSettings = model.onOpenControlSettings,
                       !controlHintDismissed, !model.isThemeHubOpen {
                        controlPermissionHint(isDark: isDark, openSettings: openSettings)
                    }
                    Spacer()
                    WeatherCredit(environment: model.environment, date: timeline.date, isDark: isDark)
                }
                .allowsHitTesting(model.inputMode.allowsLocalControls)
                .padding(DesignMetrics.Spacing.s6)
                .frame(maxHeight: .infinity, alignment: .top)

                // ========== LAYER 2：极净居中时刻与状态胶囊 ==========
                Group {
                    VStack(spacing: DesignMetrics.Spacing.s3) {
                        Text(formattedClock(from: timeline.date))
                            .font(.system(size: 82, weight: .light))
                            .monospacedDigit()
                            .tracking(-2.4)
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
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

                        if case let .localOnly(reason) = model.inputMode {
                            Text(reason)
                                .font(CicadaTypography.bodyStrong)
                                .foregroundStyle(isDark ? Color.white : Color.black)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 18)
                                .padding(.vertical, 10)
                                .background(glassBackground(isDark: isDark))
                                .clipShape(RoundedRectangle(cornerRadius: 14))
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
                .opacity(isRevealing ? 0 : 1)
                .animation(captionFade, value: isRevealing)

                if model.inputMode.allowsLocalControls || model.inputMode == .remote || model.inputMode == .authenticating {
                    localControls(isDark: isDark)
                        .allowsHitTesting(model.inputMode.allowsLocalControls)
                }
                if model.inputMode == .remote {
                    LocalCurtainCursor(pointer: pointer).allowsHitTesting(false)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .coordinateSpace(name: "curtain")
            .overlayPreferenceValue(ShieldControlsKey.self) { controls in
                Color.clear
                    .allowsHitTesting(false)
                    .onReceive(pointer) { event in
                        router.route(event, controls: model.inputMode == .remote ? controls : [])
                    }
            }
            .ignoresSafeArea()
        }
    }

    private func controlPermissionHint(isDark: Bool, openSettings: @escaping () -> Void) -> some View {
        HStack(spacing: DesignMetrics.Spacing.s3) {
            Text("远程操作需要授权")
            Button {
                Task { await model.requestUnlock(then: openSettings) }
            } label: {
                Text("解锁并授权")
                    .fontWeight(.semibold)
                    .foregroundStyle(CicadaPalette.jadeAccent(isDark: isDark))
                    .frame(height: 34)
                    .contentShape(Rectangle())
            }
            Button {
                controlHintDismissed = true
            } label: {
                Image(systemName: "xmark").frame(width: 24, height: 34).contentShape(Rectangle())
            }
            .accessibilityLabel("关闭授权提示")
        }
        .font(CicadaTypography.caption)
        .buttonStyle(.plain)
        .foregroundStyle(isDark ? Color.white : CicadaPalette.inkPrimary(isDark: false))
        .padding(.leading, DesignMetrics.Spacing.s4)
        .padding(.trailing, DesignMetrics.Spacing.s2)
        .background(glassBackground(isDark: isDark))
        .clipShape(Capsule())
        .overlay(glassBorder(isDark: isDark, shape: Capsule()))
    }

    @ViewBuilder
    private func localControls(isDark: Bool) -> some View {
        // ========== LAYER 3：底部居中 Touch ID 无感直解胶囊（保留 LAAuthenticationView 被动传感常驻） ==========
        let showUnlockPill = !model.isThemeHubOpen && (!isRevealing || model.activeTheme == .flutedGlass)
        VStack {
            Spacer()
            shieldButton(enabled: showUnlockPill) {
                Task { await model.requestUnlock() }
            } label: {
                HStack(spacing: 10) {
                    if enablePassiveTouchID {
                        EmbeddedPassiveTouchIDView(
                            isEnabled: model.isEngaged,
                            isPaused: model.isUnlocking,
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
                        Image(systemName: supportsBiometry ? "touchid" : "lock.open.fill")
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
        .animation(captionFade, value: showUnlockPill)

        // ========== LAYER 4：内置 Cut-Crystal 液态玻璃「主题中心」 ==========
        if model.isThemeHubOpen {
            Color.black.opacity(0.001)
                .ignoresSafeArea()
                .onTapGesture { model.isThemeHubOpen = false }
                .shieldPointerAction { model.isThemeHubOpen = false }

            VStack {
                Spacer()
                PrivacyShieldThemeHubView(model: model, isDark: isDark)
                    .padding(.bottom, 76)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
            }

            Button("") {
                withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.32, dampingFraction: 0.88)) {
                    model.isThemeHubOpen = false
                }
            }
            .keyboardShortcut(.cancelAction)
            .opacity(0)
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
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

    private var unlockCapsuleText: String {
        if model.isUnlocking {
            return "正在验证…"
        }
        if passiveTouchIDArmed {
            return "轻触指纹解锁，或点此输密码"
        }
        if supportsBiometry {
            return model.activeTheme.unlockPrompt
        }
        return "点击验证系统密码解除幕帘"
    }

    // MARK: - Bottom Corner Icon-Only Liquid Glass Orbs (42×42)

    private func bottomLeftThemeOrb(isDark: Bool) -> some View {
        shieldButton {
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
                shieldButton {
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

            shieldButton {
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
        date.formatted(date: .omitted, time: .shortened)
    }

    private func statusCaption(atmosphere: CircadianAtmosphere, date: Date) -> String {
        if let weather = model.environment.currentWeather(at: date) {
            let temp = String(format: "%.0f°C", weather.celsius)
            let cond: String
            if weather.kind == .dry {
                if weather.foggy {
                    cond = "雾"
                } else if weather.clouds >= 0.75 {
                    cond = "阴天"
                } else if weather.clouds >= 0.35 {
                    cond = "多云"
                } else {
                    cond = atmosphere.isDark ? "晴夜" : "晴朗"
                }
            } else {
                cond = weather.kind.rawValue
            }
            return "\(model.activeTheme.displayName) · \(cond) \(temp)"
        }
        switch model.activeTheme {
        case .sheerSilk:
            return atmosphere.goldenFactor > 0.45 ? "日照白纱 · 暖阳柔光" : "日照白纱 · 自然光影"
        case .flutedGlass:
            return "长虹玻璃 · 屏幕防窥中"
        case .rainFog:
            return model.wipePoints.isEmpty ? "擦雾雨窗 · 屏幕防窥中" : "水雾正在自动恢复"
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

/// 只有可透视的画面已经上屏后才撤下底色，确保首次打开和无 GPU 时不会露出桌面。
struct PrivacyShieldSurface: View {
    @ObservedObject var model: PrivacyShieldModel
    @Binding var isRevealing: Bool
    let recondenseNonce: Int
    let pointer: PassthroughSubject<ShieldPointerEvent, Never>
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragging = false

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color(red: 0.09, green: 0.13, blue: 0.20)
                    .opacity(model.allowsDesktopReveal && isRevealing ? 0 : 1)
                    .transaction { $0.animation = nil }
                MetalPrivacyShieldView(
                    model: model,
                    pointer: pointer,
                    isRevealing: $isRevealing,
                    reduceMotion: reduceMotion,
                    recondenseNonce: recondenseNonce
                )
                .frame(width: geo.size.width, height: geo.size.height)
                .allowsHitTesting(false)

                if model.allowsDesktopReveal && model.inputMode == .localInteractive {
                    // 即使视觉上拉开，整块幕帘仍是命中区域，最上层的解锁和材质按钮优先响应。
                    Color.clear
                        .contentShape(Rectangle())
                        .onHover { inside in
                            if !inside && !dragging { pointer.send(.exited) }
                        }
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { value in
                                    if !dragging {
                                        dragging = true
                                        pointer.send(.pressed(value.startLocation))
                                        if value.location == value.startLocation { return }
                                    }
                                    pointer.send(.dragged(value.location))
                                }
                                .onEnded { _ in
                                    dragging = false
                                    pointer.send(.released)
                                }
                        )
                        .onDisappear { dragging = false }
                }
            }
        }
        .onChange(of: model.activeTheme) { _ in isRevealing = false }
        .onChange(of: model.inputMode) { _ in isRevealing = false }
        .onChange(of: model.allowsDesktopReveal) { allowed in
            if !allowed { isRevealing = false }
        }
    }
}

/// 远程操作继续使用系统指针。本机只在动鼠标时短暂显示自己的位置。
private struct LocalCurtainCursor: View {
    let pointer: PassthroughSubject<ShieldPointerEvent, Never>
    @State private var position: CGPoint?

    var body: some View {
        let arrow = NSCursor.arrow
        Color.clear
            .overlay(alignment: .topLeading) {
                if let position {
                    Image(nsImage: arrow.image)
                        .offset(x: position.x - arrow.hotSpot.x, y: position.y - arrow.hotSpot.y)
                        .shadow(radius: 2, y: 1)
                }
            }
            .onReceive(pointer) { event in
                switch event {
                case let .moved(point), let .pressed(point), let .dragged(point): position = point
                case .exited: position = nil
                case .released: break
                }
            }
            .task(id: position) {
                guard position != nil else { return }
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                if !Task.isCancelled { position = nil }
            }
            .accessibilityHidden(true)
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

        return shieldButton {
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
