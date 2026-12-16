//
//  OnboardingPermissionsSheet.swift
//  Sentry
//
//  920×600 无框画廊级首启 Onboarding（零框套框 · 固定 92pt 底部导航槽零跳动 · 机型自动识别 · 蝉翼翡翠青主按钮）。
//

import AppKit
import AVFoundation
import CicadaCore
import CicadaUI
import CoreImage.CIFilterBuiltins
import CoreLocation
import PermissionFlow
import ServiceManagement
import SwiftUI
import SystemSettingsKit

/// 引导页专用定位权限控制器：发起系统定位授权弹窗并实时同步权限状态，
/// 授权通过后可立即预热隐私幕帘的本地日照与 Apple Weather 实况引擎。
@MainActor
private final class OnboardingLocationPermissionController: NSObject, ObservableObject, @preconcurrency CLLocationManagerDelegate {
    @Published private(set) var authorizationStatus: CLAuthorizationStatus
    var onAuthorized: (() -> Void)?

    private let manager = CLLocationManager()
    private var didNotifyAuthorized = false

    override init() {
        let initial = manager.authorizationStatus
        self.authorizationStatus = initial
        self.didNotifyAuthorized = (initial == .authorizedAlways)
        super.init()
        manager.desiredAccuracy = kCLLocationAccuracyThreeKilometers
        manager.delegate = self
    }

    var isAuthorized: Bool {
        authorizationStatus == .authorizedAlways
    }

    func refreshStatus() {
        let current = manager.authorizationStatus
        if authorizationStatus != current {
            authorizationStatus = current
        }
        if isAuthorized, !didNotifyAuthorized {
            didNotifyAuthorized = true
            onAuthorized?()
        }
    }

    func requestAuthorization() {
        NSApp.activate(ignoringOtherApps: true)
        authorizationStatus = manager.authorizationStatus
        if authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        } else if isAuthorized, !didNotifyAuthorized {
            didNotifyAuthorized = true
            onAuthorized?()
        }
    }

    func openSystemSettings() {
        SystemSettings.open(.privacy(anchor: .privacyLocationServices))
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        authorizationStatus = manager.authorizationStatus
        if isAuthorized, !didNotifyAuthorized {
            didNotifyAuthorized = true
            onAuthorized?()
        } else if !isAuthorized {
            didNotifyAuthorized = false
        }
    }
}

private enum OnboardingStep: Int, CaseIterable, Identifiable {
    case welcome = 0
    case engine = 1
    case protection = 2
    case pair = 3

    var id: Int { rawValue }
}

struct OnboardingPermissionsSheet: View {
    @ObservedObject var appModel: AppModel
    @ObservedObject private var localInstrument: LocalInstrumentModel
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.launchDaemonInstaller) private var launchDaemonInstaller
    @Environment(\.launchSleepHoldInstaller) private var launchSleepHoldInstaller
    @Environment(\.daemonInstallCommand) private var daemonInstallCommand
    @Environment(\.copyTextToPasteboard) private var copyTextToPasteboard

    private let hardware = MacHardwareProfile.current

    @State private var step: OnboardingStep = .welcome
    @State private var agentSMStatus: SMAppService.Status = .notFound
    @State private var sleepHoldSMStatus: SMAppService.Status = .notFound
    @State private var cameraAuthStatus: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var isDaemonPortReachable = false
    @State private var isSleepHoldSocketReady = false
    @State private var isInstallingAgent = false
    @State private var isInstallingSleepHold = false
    @State private var actionFeedback: String?
    @State private var copiedPairCode = false
    @State private var copiedFallbackCmd = false
    @State private var sleepToggleEnabled = true
    @State private var sentryToggleEnabled = true
    @StateObject private var locationPermission = OnboardingLocationPermissionController()

    init(appModel: AppModel, onClose: @escaping () -> Void) {
        self.appModel = appModel
        self._localInstrument = ObservedObject(wrappedValue: appModel.localInstrument)
        self.onClose = onClose
    }

    private var isDark: Bool { colorScheme == .dark }
    private var canvasBg: Color { isDark ? Color(red: 0.06, green: 0.06, blue: 0.08) : Color.white }
    private var softSurface: Color { isDark ? Color(red: 0.09, green: 0.10, blue: 0.12) : Color(red: 0.96, green: 0.965, blue: 0.975) }
    private var inkPrimary: Color { isDark ? Color(white: 0.97) : Color(white: 0.07) }
    private var inkSecondary: Color { isDark ? Color(red: 0.58, green: 0.60, blue: 0.65) : Color(red: 0.46, green: 0.48, blue: 0.53) }
    private var hairline: Color { isDark ? Color.white.opacity(0.09) : Color.black.opacity(0.07) }

    private var isAgentReady: Bool {
        localInstrument.isLocalDaemonReady || isDaemonPortReachable
    }

    private var isSleepHoldReady: Bool {
        sleepHoldSMStatus == .enabled || isSleepHoldSocketReady
    }

    var body: some View {
        ZStack {
            canvasBg.ignoresSafeArea()

            VStack(spacing: 0) {
                topHeader
                    .frame(height: 58)
                    .padding(.horizontal, 34)

                Group {
                    switch step {
                    case .welcome:
                        welcomeStage
                    case .engine:
                        splitStage(
                            stepLabel: "01 / 03",
                            title: "启动本机后台守护",
                            subtitle: "注册 macOS 原生登录项后台服务，为局域网发现、配对签发与跨网远程控制提供低功耗常驻通道。"
                        ) {
                            engineRightStage
                        }
                    case .protection:
                        splitStage(
                            stepLabel: "02 / 03",
                            title: "授权与离席防护",
                            subtitle: "按需开启 \(hardware.onboardingSleepTitle) 与异常守护权限，随时可在控制中心调整。"
                        ) {
                            protectionRightStage
                        }
                    case .pair:
                        splitStage(
                            stepLabel: "03 / 03",
                            title: "连接你的 iPhone",
                            subtitle: "打开 iPhone 端 Cicada 扫描右侧二维码或输入 6 位短码，所有指令均由本机 Keychain 零信任验签。"
                        ) {
                            pairRightStage
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .animation(reduceMotion ? .easeOut(duration: 0.16) : .spring(response: 0.36, dampingFraction: 0.86), value: step)

                // 固定 92pt 底部导航槽（Steps 1-3 按钮位置完全锁死，绝不跳动）
                if step != .welcome {
                    bottomNavigationDock
                }
            }
        }
        .frame(width: 920, height: 600)
        .onAppear {
            locationPermission.onAuthorized = { [weak appModel] in
                appModel?.privacyShield.onRequestWeather?()
            }
        }
        .task {
            await refreshAllStatuses()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                await refreshAllStatuses()
            }
        }
    }

    // MARK: - Top Minimalist Header

    private var topHeader: some View {
        HStack {
            HStack(spacing: 10) {
                Text("cicada.")
                    .font(.system(size: 17, weight: .bold))
                    .tracking(-0.5)
                    .foregroundStyle(inkPrimary)

                Text(hardware.displayName)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(CicadaPalette.jadeAccent(isDark: isDark))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(CicadaPalette.jadeMid.opacity(isDark ? 0.18 : 0.10))
                    .clipShape(Capsule())
            }
            .frame(width: 240, alignment: .leading)

            Spacer()

            // 四段式翡翠青进度胶囊
            HStack(spacing: 6) {
                ForEach(OnboardingStep.allCases) { item in
                    let active = item.rawValue <= step.rawValue
                    Capsule()
                        .fill(
                            active
                                ? AnyShapeStyle(CicadaPalette.jadeGradient(isDark: isDark))
                                : AnyShapeStyle(isDark ? Color.white.opacity(0.12) : Color.black.opacity(0.08))
                        )
                        .frame(width: item == step ? 34 : 16, height: 4.5)
                        .animation(.spring(response: 0.34, dampingFraction: 0.82), value: step)
                }
            }

            Spacer()

            HStack {
                Spacer()
                Button {
                    onClose()
                } label: {
                    Text(step == .pair ? "完成" : "稍后配置")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(inkSecondary)
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .background(softSurface)
                        .clipShape(Capsule())
                }
                .buttonStyle(CicadaTactileButtonStyle(pressedScale: 0.95, hoverScale: 1.02))
            }
            .frame(width: 240, alignment: .trailing)
        }
    }

    // MARK: - Step 0: 居中无框硬件欢迎页（「开始设置」按钮适度上移）

    private var welcomeStage: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 16)

            ZStack {
                RadialGradient(
                    colors: [
                        CicadaPalette.jadeBright.opacity(isDark ? 0.16 : 0.18),
                        .clear,
                    ],
                    center: .center,
                    startRadius: 12,
                    endRadius: 180
                )
                .frame(width: 360, height: 240)

                Image(hardware.assetName, bundle: CicadaUIAssetBundle.bundle)
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: hardware.isDesktop ? 210 : 235)
                    .shadow(color: .black.opacity(isDark ? 0.62 : 0.12), radius: 26, y: 14)
            }

            VStack(spacing: 10) {
                Text("把你的 \(hardware.displayName) 交给 Cicada")
                    .font(.system(size: 28, weight: .bold))
                    .tracking(-0.7)
                    .foregroundStyle(inkPrimary)

                Text("Metal 物理隐私幕帘、\(hardware.onboardingSleepTitle)与手机零信任远程控制，只需不到 1 分钟完成初始化。")
                    .font(.system(size: 14))
                    .foregroundStyle(inkSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 520)
            }
            .padding(.top, 14)

            // 「开始设置」按钮适度上移，留出优雅呼吸底距
            Button {
                withAnimation(reduceMotion ? .easeOut(duration: 0.16) : .spring(response: 0.36, dampingFraction: 0.86)) {
                    step = .engine
                }
            } label: {
                HStack(spacing: 8) {
                    Text("开始设置")
                    Image(systemName: "arrow.right")
                        .font(.system(size: 13, weight: .semibold))
                }
                .padding(.horizontal, 34)
            }
            .buttonStyle(CicadaPrimaryJadeButtonStyle(isDark: isDark, height: 46))
            .padding(.top, 28)

            Spacer(minLength: 62)
        }
        .padding(.horizontal, 48)
    }

    // MARK: - Unified Split Grid (Steps 1–3, Identical Left Column + Top Baseline)

    private func splitStage<RightContent: View>(
        stepLabel: String,
        title: String,
        subtitle: String,
        @ViewBuilder right: () -> RightContent
    ) -> some View {
        HStack(alignment: .top, spacing: 44) {
            VStack(alignment: .leading, spacing: 14) {
                Text(stepLabel)
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(CicadaPalette.jadeAccent(isDark: isDark))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(CicadaPalette.jadeMid.opacity(isDark ? 0.18 : 0.10))
                    .clipShape(Capsule())

                Text(title)
                    .font(.system(size: 26, weight: .bold))
                    .tracking(-0.6)
                    .foregroundStyle(inkPrimary)

                Text(subtitle)
                    .font(.system(size: 13.5))
                    .foregroundStyle(inkSecondary)
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer()

                // 左下方极简本机机型缩影提示
                HStack(spacing: 12) {
                    Image(hardware.assetName, bundle: CicadaUIAssetBundle.bundle)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 52, height: 38)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(hardware.displayName)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(inkPrimary)
                        Text(hardware.isDesktop ? "已自动适配台式机防休眠策略" : "已自动适配笔记本合盖守护策略")
                            .font(.system(size: 11))
                            .foregroundStyle(inkSecondary)
                    }
                }
                .padding(.vertical, 10)
            }
            .frame(width: 312, alignment: .leading)
            .padding(.top, 24)

            right()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(.top, 24)
        }
        .padding(.horizontal, 42)
        .padding(.bottom, 16)
    }

    // MARK: - Step 1 Right: 后台引擎（零框套框）

    private var engineRightStage: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 16) {
                ZStack {
                    Circle()
                        .fill(isAgentReady ? CicadaPalette.jadeMid.opacity(0.14) : CicadaPalette.emberMid.opacity(0.12))
                        .frame(width: 52, height: 52)
                    Image(systemName: isAgentReady ? "checkmark.circle.fill" : "bolt.horizontal.circle.fill")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(isAgentReady ? CicadaPalette.jadeAccent(isDark: isDark) : CicadaPalette.emberMid)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(isAgentReady ? "后台守护服务已运行" : "尚未启用后台守护")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(inkPrimary)
                    Text(
                        isAgentReady
                            ? "本机控制端口 :\(localInstrument.localControlPort ?? 18787) 响应正常，可随时接收局域网与 Relay 指令。"
                            : "点击下方按钮注册 macOS 原生后台代理（SMAppService），无需打开终端。"
                    )
                    .font(.system(size: 12.5))
                    .foregroundStyle(inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }

            Divider().opacity(0.6)

            if isAgentReady {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(CicadaPalette.jadeAccent(isDark: isDark))
                    Text("cicada-agent 实时在线 · 已就绪，可点击右下角「下一步」继续")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(CicadaPalette.jadeAccent(isDark: isDark))
                }
            } else {
                HStack(spacing: 12) {
                    Button {
                        enableAgentService()
                    } label: {
                        HStack(spacing: 7) {
                            if isInstallingAgent {
                                ProgressView().controlSize(.small).tint(.white)
                            } else {
                                Image(systemName: "bolt.fill").font(.system(size: 12, weight: .semibold))
                            }
                            Text(agentSMStatus == .requiresApproval ? "前往系统设置允许" : "一键启用后台服务")
                        }
                        .padding(.horizontal, 22)
                    }
                    .buttonStyle(CicadaPrimaryJadeButtonStyle(isDark: isDark, height: 42))
                    .disabled(isInstallingAgent)

                    Button {
                        let copy = copyTextToPasteboard ?? MaintenanceHostInjections.copyTextToPasteboard
                        copy(daemonInstallCommand)
                        copiedFallbackCmd = true
                        actionFeedback = "已复制终端备用安装命令到剪贴板"
                    } label: {
                        Text(copiedFallbackCmd ? "已复制备用命令 ✓" : "复制终端命令")
                            .padding(.horizontal, 16)
                    }
                    .buttonStyle(CicadaSoftPillButtonStyle(isDark: isDark, height: 42))
                }
            }

            if let feedback = actionFeedback {
                Text(feedback)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(CicadaPalette.jadeAccent(isDark: isDark))
            }

            Spacer()
        }
        .padding(26)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(softSurface)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(hairline, lineWidth: 1))
    }

    // MARK: - Step 2 Right: 权限与离席防护（单一极简列表，零框套框）

    private var protectionRightStage: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Row 1: 合盖/熄屏防休眠守护
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(hardware.onboardingSleepTitle)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(inkPrimary)
                    Text(hardware.onboardingSleepSubtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 16)
                if isSleepHoldReady {
                    CicadaFluidToggle(
                        isOn: $sleepToggleEnabled,
                        isDark: isDark,
                        width: 52,
                        height: 28
                    ) { enabled in
                        Task {
                            _ = await localInstrument.setLidSleepPreventionAsync(enabled: enabled)
                        }
                    }
                } else {
                    Button {
                        enableSleepHoldService()
                    } label: {
                        Text(isInstallingSleepHold ? "启用中…" : "一键启用")
                            .padding(.horizontal, 16)
                    }
                    .buttonStyle(CicadaPrimaryJadeButtonStyle(isDark: isDark, height: 34))
                    .disabled(isInstallingSleepHold)
                }
            }
            .padding(.vertical, 14)

            Divider().opacity(0.6)

            // Row 2: 实况日照与天气定位权限（供隐私幕帘太阳高度角与 Apple Weather 使用）
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("实况日照与天气定位")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(inkPrimary)
                    Text("用于隐私幕帘计算当地太阳角度并获取 Apple 天气，仅读取粗略位置且不保存坐标")
                        .font(.system(size: 12))
                        .foregroundStyle(inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 16)
                if locationPermission.isAuthorized {
                    readyBadge("已授权")
                } else if locationPermission.authorizationStatus == .notDetermined {
                    Button {
                        locationPermission.requestAuthorization()
                    } label: {
                        Text("请求授权").padding(.horizontal, 16)
                    }
                    .buttonStyle(CicadaPrimaryJadeButtonStyle(isDark: isDark, height: 34))
                } else {
                    Button {
                        locationPermission.openSystemSettings()
                    } label: {
                        Text("前往设置")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(inkPrimary)
                            .padding(.horizontal, 14)
                            .frame(height: 34)
                            .background(canvasBg)
                            .clipShape(Capsule())
                            .overlay(Capsule().strokeBorder(hairline, lineWidth: 1))
                    }
                    .buttonStyle(CicadaTactileButtonStyle(pressedScale: 0.95, hoverScale: 1.02))
                }
            }
            .padding(.vertical, 14)

            Divider().opacity(0.6)

            // Row 3: 摄像头异常抓拍权限（PermissionFlow）
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("摄像头异常抓拍（可选）")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(inkPrimary)
                    Text("仅在哨兵模式检测到非法触碰或异常解锁时录存现场视频")
                        .font(.system(size: 12))
                        .foregroundStyle(inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 16)
                if cameraAuthStatus == .authorized {
                    readyBadge("已授权")
                } else if cameraAuthStatus == .notDetermined {
                    Button {
                        requestCameraAccess()
                    } label: {
                        Text("请求授权").padding(.horizontal, 16)
                    }
                    .buttonStyle(CicadaPrimaryJadeButtonStyle(isDark: isDark, height: 34))
                } else {
                    PermissionFlowButton(pane: .camera) { _ in
                        Text("前往设置")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(inkPrimary)
                            .padding(.horizontal, 14)
                            .frame(height: 34)
                            .background(canvasBg)
                            .clipShape(Capsule())
                            .overlay(Capsule().strokeBorder(hairline, lineWidth: 1))
                    }
                    .buttonStyle(CicadaTactileButtonStyle(pressedScale: 0.95, hoverScale: 1.02))
                }
            }
            .padding(.vertical, 14)

            Divider().opacity(0.6)

            // Row 4: 异常离席哨兵开关
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(hardware.barkTriggerTitle)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(inkPrimary)
                    Text("支持后续在控制中心绑定 Bark 推送实时触达 iPhone")
                        .font(.system(size: 12))
                        .foregroundStyle(inkSecondary)
                }
                Spacer(minLength: 16)
                CicadaFluidToggle(
                    isOn: $sentryToggleEnabled,
                    isDark: isDark,
                    width: 52,
                    height: 28
                ) { enabled in
                    if !hardware.isDesktop {
                        appModel.config.sentry.sentryTriggersLidEnabled = enabled
                    }
                    appModel.config.sentry.sentryTriggersPowerEnabled = enabled
                }
            }
            .padding(.vertical, 14)

            Spacer()
        }
        .padding(.horizontal, 26)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(softSurface)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(hairline, lineWidth: 1))
    }

    // MARK: - Step 3 Right: 阳极氧化黑曜石二维码票据

    private var pairRightStage: some View {
        VStack(spacing: 16) {
            HStack {
                Text("一次性配对票据")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color(white: 0.65))
                Spacer()
                HStack(spacing: 6) {
                    Circle()
                        .fill(localInstrument.hasActiveDaemonChallenge ? CicadaPalette.jadeDarkBright : CicadaPalette.emberBright)
                        .frame(width: 6, height: 6)
                    Text(localInstrument.hasActiveDaemonChallenge ? "扫码即连" : "等待后台服务")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color(white: 0.68))
                }
            }

            Spacer(minLength: 4)

            if localInstrument.hasActiveDaemonChallenge,
               let qrImage = makeQRCodeImage(
                   from: localInstrument.pairingQRPayload(
                       deviceId: appModel.config.draft.deviceId,
                       relayURL: appModel.config.draft.relayURL
                   )
               )
            {
                Image(nsImage: qrImage)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 148, height: 148)
                    .padding(12)
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .shadow(color: .black.opacity(0.45), radius: 18, y: 8)

                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(localInstrument.pairingCode, forType: .string)
                    copiedPairCode = true
                } label: {
                    VStack(spacing: 4) {
                        Text(localInstrument.pairingCode)
                            .font(.system(size: 26, weight: .semibold))
                            .monospacedDigit()
                            .tracking(4)
                            .foregroundStyle(.white)
                        Text(copiedPairCode ? "已复制 6 位配对码 ✓" : "点击复制短码 · 或直接用 iPhone 扫码")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color(white: 0.62))
                    }
                }
                .buttonStyle(CicadaTactileButtonStyle(pressedScale: 0.96, hoverScale: 1.02))
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "qrcode")
                        .font(.system(size: 42, weight: .ultraLight))
                        .foregroundStyle(Color(white: 0.55))
                    Text("请先在上一步启用后台服务以生成配对二维码")
                        .font(.system(size: 13))
                        .foregroundStyle(Color(white: 0.68))
                    Button {
                        enableAgentService()
                    } label: {
                        Text("立即启用后台服务").padding(.horizontal, 18)
                    }
                    .buttonStyle(CicadaPrimaryJadeButtonStyle(isDark: true, height: 36))
                }
            }

            Spacer(minLength: 4)

            if !localInstrument.authorizedClients.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(CicadaPalette.jadeDarkBright)
                    Text("已成功授权 \(localInstrument.authorizedClients.count) 台设备")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            LinearGradient(
                colors: [Color(red: 0.11, green: 0.12, blue: 0.15), Color(red: 0.05, green: 0.06, blue: 0.08)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Color.white.opacity(0.10), lineWidth: 1))
        .onAppear {
            localInstrument.ensurePairingChallenge()
        }
    }

    // MARK: - Fixed 92pt Bottom Navigation Dock（按钮位置完全锁死，零跳动）

    private var bottomNavigationDock: some View {
        VStack(spacing: 0) {
            Divider().opacity(0.55)
            HStack {
                Button {
                    withAnimation(reduceMotion ? .easeOut(duration: 0.16) : .spring(response: 0.34, dampingFraction: 0.86)) {
                        if let prev = OnboardingStep(rawValue: step.rawValue - 1) {
                            step = prev
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.left")
                            .font(.system(size: 12, weight: .semibold))
                        Text("上一步")
                    }
                    .padding(.horizontal, 20)
                }
                .buttonStyle(CicadaSoftPillButtonStyle(isDark: isDark, height: 42))

                Spacer()

                Button {
                    if let next = OnboardingStep(rawValue: step.rawValue + 1) {
                        withAnimation(reduceMotion ? .easeOut(duration: 0.16) : .spring(response: 0.34, dampingFraction: 0.86)) {
                            step = next
                        }
                    } else {
                        CicadaHaptics.confirm()
                        onClose()
                    }
                } label: {
                    HStack(spacing: 7) {
                        Text(step == .pair ? "进入 Cicada 控制中心" : "下一步")
                        Image(systemName: step == .pair ? "checkmark" : "arrow.right")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .padding(.horizontal, 26)
                }
                .buttonStyle(CicadaPrimaryJadeButtonStyle(isDark: isDark, height: 42))
            }
            .padding(.horizontal, 42)
            .frame(height: 91)
        }
        .frame(height: 92)
    }

    private func readyBadge(_ title: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 12))
            Text(title)
                .font(.system(size: 12, weight: .semibold))
        }
        .padding(.horizontal, 12)
        .frame(height: 30)
        .background(CicadaPalette.jadeMid.opacity(isDark ? 0.20 : 0.12))
        .foregroundStyle(CicadaPalette.jadeAccent(isDark: isDark))
        .clipShape(Capsule())
    }

    // MARK: - Actions & Status Polling

    private func enableAgentService() {
        isInstallingAgent = true
        actionFeedback = "正在启动本机后台守护…"
        let installer = launchDaemonInstaller ?? MaintenanceHostInjections.launchDaemonInstaller
        Task {
            let outcome = await Task.detached(priority: .userInitiated) {
                installer()
            }.value
            switch outcome {
            case .enabled:
                actionFeedback = "后台守护已启用，正在同步本地控制端口…"
            case .requiresApproval:
                actionFeedback = "请在系统设置「登录项与扩展」中允许 Cicada 后台运行"
                SystemSettings.open(.loginItems)
            case let .failed(reason):
                actionFeedback = "自动启用未完成（\(reason)），已支持使用终端备用命令"
            }
            try? await Task.sleep(nanoseconds: 800_000_000)
            await refreshAllStatuses()
            isInstallingAgent = false
        }
    }

    private func enableSleepHoldService() {
        isInstallingSleepHold = true
        actionFeedback = "正在启用\(hardware.onboardingSleepTitle)守护…"
        let installer = launchSleepHoldInstaller ?? MaintenanceHostInjections.launchSleepHoldInstaller
        Task {
            let outcome = await Task.detached(priority: .userInitiated) {
                installer()
            }.value
            switch outcome {
            case .enabled:
                actionFeedback = "\(hardware.onboardingSleepTitle)守护已启用"
                _ = await localInstrument.setLidSleepPreventionAsync(enabled: true)
            case .requiresApproval:
                actionFeedback = "请在系统设置「登录项与扩展」中允许 Cicada 防休眠守护"
                SystemSettings.open(.loginItems)
            case let .failed(reason):
                actionFeedback = "防休眠守护安装提示：\(reason)"
            }
            try? await Task.sleep(nanoseconds: 800_000_000)
            await refreshAllStatuses()
            isInstallingSleepHold = false
        }
    }

    private func requestCameraAccess() {
        Task {
            _ = await AVCaptureDevice.requestAccess(for: .video)
            cameraAuthStatus = AVCaptureDevice.authorizationStatus(for: .video)
        }
    }

    private func refreshAllStatuses() async {
        agentSMStatus = SMAppService.agent(plistName: "com.cicada.agent.plist").status
        sleepHoldSMStatus = SMAppService.daemon(plistName: "com.cicada.sleephold.plist").status
        cameraAuthStatus = AVCaptureDevice.authorizationStatus(for: .video)
        locationPermission.refreshStatus()

        appModel.config.load()
        localInstrument.refreshFromHost(deviceId: appModel.config.draft.deviceId)
        if localInstrument.isLocalDaemonReady {
            localInstrument.ensurePairingChallenge()
        }
        isDaemonPortReachable = await probeDaemonHealth(port: Int(localInstrument.localControlPort ?? 18787))
        let candidateSockets = [RuntimePaths.systemSleepHoldSocketPath, RuntimePaths.sleepHoldSocketPath]
        isSleepHoldSocketReady = await Task.detached(priority: .utility) {
            candidateSockets.contains { Self.probeSleepHoldPing(path: $0) }
        }.value
    }

    private nonisolated static func probeSleepHoldPing(path: String) -> Bool {
        guard FileManager.default.fileExists(atPath: path) else { return false }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }

        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 1, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = path.utf8CString
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard bytes.count <= maxLen else { return false }
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: maxLen) { dst in
                for i in 0 ..< bytes.count { dst[i] = bytes[i] }
            }
        }
        let connected = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0
            }
        }
        guard connected else { return false }

        let pingPayload = Data("{\"action\":\"ping\"}\n".utf8)
        let sent = pingPayload.withUnsafeBytes {
            Darwin.send(fd, $0.baseAddress, pingPayload.count, 0)
        }
        guard sent == pingPayload.count else { return false }

        var buffer = [UInt8](repeating: 0, count: 1024)
        let readSize = recv(fd, &buffer, buffer.count, 0)
        guard readSize > 0 else { return false }
        let raw = Data(buffer.prefix(Int(readSize)))
        struct PingReply: Decodable { let ok: Bool }
        if let line = String(decoding: raw, as: UTF8.self).split(separator: "\n", maxSplits: 1).first,
           let lineData = line.data(using: .utf8),
           let reply = try? JSONDecoder().decode(PingReply.self, from: lineData) {
            return reply.ok
        }
        return false
    }

    private func probeDaemonHealth(port: Int) async -> Bool {
        guard let url = URL(string: "http://127.0.0.1:\(port)/v1/local/health") else { return false }
        var request = URLRequest(url: url)
        request.timeoutInterval = 1.0
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            return (response as? HTTPURLResponse)?.statusCode == 200
        } catch {
            return false
        }
    }

    private func makeQRCodeImage(from text: String) -> NSImage? {
        let context = CIContext()
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 6, y: 6)),
              let cgImage = context.createCGImage(output, from: output.extent)
        else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: 148, height: 148))
    }
}
