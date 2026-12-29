import AppKit
import SwiftUI

/// 监听显示器休眠与所属窗口遮挡状态，供动画视图在息屏或不可见时立即停帧。
private final class DisplayPauseBridgeView: NSView {
    var onPauseChanged: ((Bool) -> Void)?
    private var isScreensAsleep = false
    private var isWindowOccluded = false
    private var lastReportedPause: Bool?
    private var windowObserver: NSObjectProtocol?
    private var workspaceObservers: [NSObjectProtocol] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        installWorkspaceObservers()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        stopObservers()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let windowObserver {
            NotificationCenter.default.removeObserver(windowObserver)
            self.windowObserver = nil
        }
        if let window {
            isWindowOccluded = !window.occlusionState.contains(.visible)
            windowObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification,
                object: window,
                queue: .main
            ) { [weak self] note in
                let occluded = (note.object as? NSWindow).map { !$0.occlusionState.contains(.visible) } ?? false
                Task { @MainActor [weak self] in
                    self?.isWindowOccluded = occluded
                    self?.reportIfChanged()
                }
            }
        } else {
            isWindowOccluded = false
        }
        reportIfChanged()
    }

    func stopObservers() {
        if let windowObserver {
            NotificationCenter.default.removeObserver(windowObserver)
            self.windowObserver = nil
        }
        let ws = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers {
            ws.removeObserver(observer)
        }
        workspaceObservers.removeAll()
    }

    private func installWorkspaceObservers() {
        let ws = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(ws.addObserver(
            forName: NSWorkspace.screensDidSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isScreensAsleep = true
                self?.reportIfChanged()
            }
        })
        workspaceObservers.append(ws.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isScreensAsleep = false
                self?.reportIfChanged()
            }
        })
    }

    private func reportIfChanged() {
        let paused = isScreensAsleep || isWindowOccluded
        guard paused != lastReportedPause else { return }
        lastReportedPause = paused
        onPauseChanged?(paused)
    }
}

private struct DisplayPauseObserverRepresentable: NSViewRepresentable {
    let onPauseChanged: (Bool) -> Void

    func makeNSView(context: Context) -> DisplayPauseBridgeView {
        let view = DisplayPauseBridgeView(frame: .zero)
        view.onPauseChanged = onPauseChanged
        return view
    }

    func updateNSView(_ nsView: DisplayPauseBridgeView, context: Context) {
        nsView.onPauseChanged = onPauseChanged
    }

    static func dismantleNSView(_ nsView: DisplayPauseBridgeView, coordinator: ()) {
        nsView.stopObservers()
        nsView.onPauseChanged = nil
    }
}

public extension View {
    /// 订阅当前窗口遮挡及显示器熄屏状态，便于暂停持续运行的动画或着色器渲染。
    func onDisplayOrWindowPauseChanged(_ action: @escaping (Bool) -> Void) -> some View {
        background(
            DisplayPauseObserverRepresentable(onPauseChanged: action)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
        )
    }
}

/// 警戒眼睛动画视图（支持 `.armed` 熔岩琥珀警戒态 与 `.alarming` 热力绯红告警态）。
///
/// 纯 SwiftUI 实现：外圈光学护环 + 径向虹膜渐变 + `Canvas` 36 条旋转径向细纹（20s/圈）
/// + 24 条内圈微纹 + 脉动深邃瞳孔 + 蓝宝石凸面玻璃穹顶高光反光。
/// `reduceMotion`、息屏或窗口被遮挡时全部动画停止并清理循环动画，保留静态构图不消失。
public struct AlarmEye: View {
    public enum Mode: Sendable, Equatable {
        /// 已布防监控态（熔岩琥珀威慑眼，零荧光绿）
        case armed
        /// 告警触发态（热力绯红高警觉眼）
        case alarming
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public let mode: Mode
    public let isPaused: Bool

    @State private var isDisplayOrWindowPaused: Bool = false
    @State private var rotation: Double = 0
    @State private var pulse: Bool = false
    @State private var shimmer: Bool = false

    private let outerSize: CGFloat = 188
    private let irisSize: CGFloat = 166
    private let innerLineScale: CGFloat = 0.74
    private let pupilSize: CGFloat = 52
    private let reflectionSize: CGFloat = 9

    public init(mode: Mode = .alarming, isPaused: Bool = false) {
        self.mode = mode
        self.isPaused = isPaused
    }

    private var shouldPauseAnimations: Bool {
        reduceMotion || isPaused || isDisplayOrWindowPaused
    }

    public var body: some View {
        ZStack {
            // ⓪ 柔和无边界外围光学光晕（置于 clipShape(Circle()) 之外，彻底杜绝方形边界裁切）
            Circle()
                .fill(
                    RadialGradient(
                        gradient: Gradient(stops: [
                            .init(color: glowColor.opacity(mode == .alarming ? 0.44 : 0.30), location: 0.44),
                            .init(color: glowColor.opacity(mode == .alarming ? 0.16 : 0.10), location: 0.70),
                            .init(color: glowColor.opacity(0.0), location: 1.0),
                        ]),
                        center: .center,
                        startRadius: outerSize * 0.36,
                        endRadius: outerSize * 0.5 + 26
                    )
                )
                .frame(width: outerSize + 52, height: outerSize + 52)
                .allowsHitTesting(false)

            ZStack {
                // ① 光学外环与深邃底座
                Circle()
                    .fill(Color.black.opacity(0.72))
                    .frame(width: outerSize, height: outerSize)

                Circle()
                    .stroke(outerRingColor, lineWidth: 6)
                    .frame(width: outerSize - 3, height: outerSize - 3)

                // ② 虹膜径向渐变（熔岩琥珀 / 热力绯红）
                Circle()
                    .fill(
                        RadialGradient(
                            gradient: Gradient(colors: irisColors),
                            center: .center,
                            startRadius: 24,
                            endRadius: irisSize / 2
                        )
                    )
                    .frame(width: irisSize, height: irisSize)

                // ③ 外层 36 条径向细纹（Canvas）+ 慢速光学旋转
                outerLines
                    .rotationEffect(.degrees(rotation))
                    .animation(rotationAnimation, value: rotation)

                // ④ 内层 24 条微光纹理（半径 74%）
                innerLines

                // ⑤ 深邃瞳孔 + 呼吸脉动
                Circle()
                    .fill(
                        RadialGradient(
                            gradient: Gradient(colors: [
                                Color.black,
                                Color.black.opacity(0.95),
                                pupilRimColor,
                            ]),
                            center: .center,
                            startRadius: 4,
                            endRadius: pupilSize / 2
                        )
                    )
                    .frame(width: pupilSize, height: pupilSize)
                    .scaleEffect(shouldPauseAnimations ? 1 : (pulse ? 0.84 : 1.0))
                    .animation(pulseAnimation, value: pulse)

                // ⑥ 蓝宝石凸面玻璃穹顶弧形反光（左上角光学高光）
                Ellipse()
                    .fill(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(mode == .alarming ? 0.34 : 0.28),
                                Color.white.opacity(0.02),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: irisSize * 0.62, height: irisSize * 0.30)
                    .offset(x: -10, y: -irisSize * 0.25)
                    .rotationEffect(.degrees(-14))

                // ⑦ 锐利针尖光学反光点
                Circle()
                    .fill(Color.white.opacity(0.85))
                    .frame(width: reflectionSize, height: reflectionSize)
                    .offset(x: -18, y: -18)
                    .opacity(shouldPauseAnimations ? 0.72 : (shimmer ? 0.92 : 0.45))
                    .animation(shimmerAnimation, value: shimmer)

                // ⑧ 光学镜头内缘倒角高光
                Circle()
                    .strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(0.30), Color.white.opacity(0.04), glowColor.opacity(0.28)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1.2
                    )
                    .frame(width: outerSize, height: outerSize)
            }
            .clipShape(Circle())
            .frame(width: outerSize, height: outerSize)
        }
        .frame(width: outerSize + 52, height: outerSize + 52)
        .onDisplayOrWindowPauseChanged { paused in
            isDisplayOrWindowPaused = paused
        }
        .onAppear {
            syncAnimations()
        }
        .onChange(of: shouldPauseAnimations) { _ in
            syncAnimations()
        }
        .onDisappear {
            stopAnimationsImmediately()
        }
    }

    private func syncAnimations() {
        if shouldPauseAnimations {
            stopAnimationsImmediately()
        } else {
            rotation = 360
            pulse = true
            shimmer = true
        }
    }

    private func stopAnimationsImmediately() {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            rotation = 0
            pulse = false
            shimmer = false
        }
    }

    // MARK: - Mode Palette

    private var outerRingColor: Color {
        switch mode {
        case .armed:
            return Color(red: 0.92, green: 0.46, blue: 0.14).opacity(0.42)
        case .alarming:
            return Color(red: 0.95, green: 0.24, blue: 0.22).opacity(0.55)
        }
    }

    private var glowColor: Color {
        switch mode {
        case .armed:
            return Color(red: 0.94, green: 0.48, blue: 0.12)
        case .alarming:
            return Color(red: 0.95, green: 0.20, blue: 0.22)
        }
    }

    private var irisColors: [Color] {
        switch mode {
        case .armed:
            return [
                Color(red: 0.98, green: 0.62, blue: 0.20),
                Color(red: 0.86, green: 0.36, blue: 0.08),
                Color(red: 0.36, green: 0.11, blue: 0.04),
            ]
        case .alarming:
            return [
                Color(red: 1.0, green: 0.42, blue: 0.16),
                Color(red: 0.92, green: 0.16, blue: 0.16),
                Color(red: 0.38, green: 0.02, blue: 0.05),
            ]
        }
    }

    private var pupilRimColor: Color {
        switch mode {
        case .armed:
            return Color(red: 0.96, green: 0.56, blue: 0.16).opacity(0.32)
        case .alarming:
            return Color.red.opacity(0.38)
        }
    }

    private var innerFilamentColor: Color {
        switch mode {
        case .armed:
            return Color(red: 1.0, green: 0.78, blue: 0.42).opacity(0.38)
        case .alarming:
            return Color(red: 1.0, green: 0.45, blue: 0.35).opacity(0.45)
        }
    }

    // MARK: - Canvas Layers

    private var outerLines: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let lineLength: CGFloat = irisSize * 0.46
            for i in 0..<36 {
                let angle = Angle.degrees(Double(i) * 10).radians
                let dx = cos(angle), dy = sin(angle)
                let end = CGPoint(x: center.x + dx * lineLength, y: center.y + dy * lineLength)
                var path = Path()
                path.move(to: center)
                path.addLine(to: end)
                context.stroke(path, with: .color(Color.black.opacity(0.32)), lineWidth: 1)
            }
        }
        .frame(width: irisSize, height: irisSize)
    }

    private var innerLines: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let lineLength: CGFloat = 52 * innerLineScale
            for i in 0..<24 {
                let angle = Angle.degrees(Double(i) * 15).radians
                let dx = cos(angle), dy = sin(angle)
                let end = CGPoint(x: center.x + dx * lineLength, y: center.y + dy * lineLength)
                var path = Path()
                path.move(to: center)
                path.addLine(to: end)
                context.stroke(path, with: .color(innerFilamentColor), lineWidth: 0.6)
            }
        }
        .frame(width: irisSize, height: irisSize)
    }

    // MARK: - Animations

    private var rotationAnimation: Animation? {
        shouldPauseAnimations ? nil : .linear(duration: mode == .alarming ? 16 : 24).repeatForever(autoreverses: false)
    }

    private var pulseAnimation: Animation? {
        shouldPauseAnimations ? nil : .easeInOut(duration: mode == .alarming ? 1.6 : 2.6).repeatForever(autoreverses: true)
    }

    private var shimmerAnimation: Animation? {
        shouldPauseAnimations ? nil : .easeInOut(duration: 2.2).repeatForever(autoreverses: true)
    }
}

#Preview("Armed") {
    AlarmEye(mode: .armed)
        .padding(32)
        .background(.black)
}

#Preview("Alarming") {
    AlarmEye(mode: .alarming)
        .padding(32)
        .background(.black)
}
