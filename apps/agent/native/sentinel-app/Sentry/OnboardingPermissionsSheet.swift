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
    let onClose: (Bool) -> Void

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
    @State private var controlAuthorized = PrivacyShieldInputFilter.isAuthorized
    @State private var isDaemonPortReachable = false
    @State private var isSleepHoldSocketReady = false
    @State private var isInstallingAgent = false
    @State private var isInstallingSleepHold = false
    @State private var actionFeedback: String?
    @State private var copiedPairCode = false
    @State private var copiedFallbackCmd = false
    @State private var sleepToggleEnabled = false
    @State private var sentryToggleEnabled = false
    @StateObject private var locationPermission = OnboardingLocationPermissionController()

    init(appModel: AppModel, onClose: @escaping (Bool) -> Void) {
        self.appModel = appModel
        self._localInstrument = ObservedObject(wrappedValue: appModel.localInstrument)
        self.onClose = onClose
    }

    private var isDark: Bool { colorScheme == .dark }
    private var canvasBg: Color { CicadaPalette.canvas(isDark: isDark) }
    private var elevatedCard: Color { CicadaPalette.elevatedCard(isDark: isDark) }
    private var recessedWell: Color { CicadaPalette.recessedWell(isDark: isDark) }
    private var inkPrimary: Color { CicadaPalette.inkPrimary(isDark: isDark) }
    private var inkSecondary: Color { CicadaPalette.inkSecondary(isDark: isDark) }
    private var hairline: Color { CicadaPalette.hairline(isDark: isDark) }

    private var isAgentReady: Bool {
        localInstrument.isLocalDaemonReady || isDaemonPortReachable
    }

    private var isSleepHoldReady: Bool {
        isSleepHoldSocketReady
    }

    private var hasCompletedCoreSetup: Bool {
        OnboardingCompletionPolicy.hasAllRequiredAuthorizations(
            isDaemonReady: isAgentReady,
            isDesktop: hardware.isDesktop,
            isSleepHoldReady: isSleepHoldReady,
            isLocationAuthorized: locationPermission.isAuthorized,
            isCameraAuthorized: cameraAuthStatus == .authorized
        ) || (isAgentReady && (hardware.isDesktop || isSleepHoldReady))
    }

    var body: some View {
        ZStack {
            canvasBg.ignoresSafeArea()

            VStack(spacing: 0) {
                topHeader
                    .frame(height: 60)
                    .padding(.horizontal, DesignMetrics.Spacing.s8)

                Group {
                    switch step {
                    case .welcome:
                        welcomeStage
                    case .engine:
                        splitStage(
                            title: "后台服务",
                            subtitle: "开机自动就绪，随时响应手机连接与保护。"
                        ) {
                            engineRightStage
                        }
                    case .protection:
                        splitStage(
                            title: "离席保护",
                            subtitle: "按需开启常用保护，随时可在主界面调整。"
                        ) {
                            protectionRightStage
                        }
                    case .pair:
                        splitStage(
                            title: "配对手机",
                            subtitle: "用手机端扫码或输入数字，即可远程控制。"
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
            sleepToggleEnabled = appModel.isSleepHoldActive || localInstrument.nativePowerAssertionActive
            sentryToggleEnabled = appModel.config.sentry.hasTriggerEnabled
        }
        .onChange(of: step) { _ in
            actionFeedback = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            controlAuthorized = PrivacyShieldInputFilter.isAuthorized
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
        HStack(spacing: 0) {
            HStack(spacing: DesignMetrics.Spacing.s3) {
                Text("cicada.")
                    .font(CicadaTypography.brand)
                    .tracking(-0.5)
                    .foregroundStyle(inkPrimary)

                Text(hardware.displayName)
                    .font(CicadaTypography.caption)
                    .foregroundStyle(inkSecondary)
            }
            .frame(width: 248, alignment: .leading)

            Spacer()

            // 四段式翡翠青进度胶囊
            HStack(spacing: 6) {
                ForEach(OnboardingStep.allCases) { item in
                    let active = item.rawValue <= step.rawValue
                    Capsule()
                        .fill(
                            active
                                ? AnyShapeStyle(CicadaPalette.jadeGradient(isDark: isDark))
                                : AnyShapeStyle(CicadaPalette.hairlineStrong(isDark: isDark))
                        )
                        .frame(width: item == step ? 34 : 16, height: 4.5)
                        .animation(reduceMotion ? .easeOut(duration: 0.14) : .spring(response: 0.34, dampingFraction: 0.82), value: step)
                }
            }

            Spacer()

            HStack {
                Spacer()
                Button {
                    onClose(step == .pair || hasCompletedCoreSetup)
                } label: {
                    Text(step == .pair ? "完成" : "稍后设置")
                        .padding(.horizontal, DesignMetrics.Spacing.s3)
                }
                .buttonStyle(CicadaSoftPillButtonStyle(isDark: isDark, height: 30))
            }
            .frame(width: 248, alignment: .trailing)
        }
    }

    // MARK: - Step 0: 居中无框硬件欢迎页（「开始设置」按钮适度上移）

    private var welcomeStage: some View {
        VStack(spacing: 0) {
            Spacer(minLength: DesignMetrics.Spacing.s4)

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
                    .shadow(color: .black.opacity(isDark ? 0.42 : 0.08), radius: 6, y: 4)
                    .shadow(color: .black.opacity(isDark ? 0.62 : 0.14), radius: 26, y: 16)
            }

            VStack(spacing: DesignMetrics.Spacing.s2) {
                Text("安心离席")
                    .font(.system(size: 28, weight: .bold))
                    .tracking(-0.7)
                    .foregroundStyle(inkPrimary)

                Text("遮挡屏幕、保持运行，离开座位也安心。")
                    .font(.system(size: 14))
                    .foregroundStyle(inkSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 480)
            }
            .padding(.top, DesignMetrics.Spacing.s4)

            // 「开始设置」按钮适度上移，留出优雅呼吸底距
            Button {
                withAnimation(reduceMotion ? .easeOut(duration: 0.16) : .spring(response: 0.36, dampingFraction: 0.86)) {
                    step = .engine
                }
            } label: {
                HStack(spacing: DesignMetrics.Spacing.s2) {
                    Text("开始设置")
                    Image(systemName: "arrow.right")
                        .font(.system(size: 13, weight: .semibold))
                }
                .padding(.horizontal, DesignMetrics.Spacing.s8)
            }
            .buttonStyle(CicadaPrimaryJadeButtonStyle(isDark: isDark, height: 46))
            .padding(.top, DesignMetrics.Spacing.s7)

            Spacer(minLength: 60)
        }
        .padding(.horizontal, DesignMetrics.Spacing.s12)
    }

    // MARK: - Unified Split Grid (Steps 1–3, Identical Left Column + Top Baseline)

    private func splitStage<RightContent: View>(
        title: String,
        subtitle: String,
        @ViewBuilder right: () -> RightContent
    ) -> some View {
        HStack(alignment: .top, spacing: DesignMetrics.Spacing.s10) {
            VStack(alignment: .leading, spacing: DesignMetrics.Spacing.s3) {
                Text(title)
                    .font(CicadaTypography.heroTitle)
                    .tracking(-0.5)
                    .foregroundStyle(inkPrimary)

                Text(subtitle)
                    .font(CicadaTypography.body)
                    .foregroundStyle(inkSecondary)
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer()

                // 左下方本机机型卡片提示
                HStack(spacing: DesignMetrics.Spacing.s3) {
                    Image(hardware.assetName, bundle: CicadaUIAssetBundle.bundle)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 52, height: 38)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(hardware.displayName)
                            .font(CicadaTypography.bodyStrong)
                            .foregroundStyle(inkPrimary)
                        Text(hardware.isDesktop ? "已适配台式机熄屏运行" : "已适配笔记本合盖运行")
                            .font(CicadaTypography.caption)
                            .foregroundStyle(inkSecondary)
                    }
                }
                .padding(.horizontal, DesignMetrics.Spacing.s3)
                .padding(.vertical, DesignMetrics.Spacing.s3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .cicadaGalleryCard(isDark: isDark, cornerRadius: DesignMetrics.Radius.md)
            }
            .frame(width: 300, alignment: .leading)
            .padding(.top, DesignMetrics.Spacing.s5)

            right()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(.top, DesignMetrics.Spacing.s5)
        }
        .padding(.horizontal, DesignMetrics.Spacing.s10)
        .padding(.bottom, DesignMetrics.Spacing.s5)
    }

    // MARK: - Step 1 Right: 后台引擎

    private var engineRightStage: some View {
        VStack(alignment: .leading, spacing: DesignMetrics.Spacing.s5) {
            HStack(spacing: DesignMetrics.Spacing.s4) {
                ZStack {
                    Circle()
                        .fill(isAgentReady ? CicadaPalette.jadeMid.opacity(isDark ? 0.20 : 0.12) : CicadaPalette.emberMid.opacity(isDark ? 0.20 : 0.12))
                        .frame(width: 52, height: 52)
                    Image(systemName: isAgentReady ? "checkmark.circle.fill" : "bolt.horizontal.circle.fill")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(isAgentReady ? CicadaPalette.jadeAccent(isDark: isDark) : CicadaPalette.emberMid)
                }

                VStack(alignment: .leading, spacing: DesignMetrics.Spacing.s1) {
                    Text(isAgentReady ? "服务已开" : "服务未开")
                        .font(CicadaTypography.sectionTitle)
                        .foregroundStyle(inkPrimary)
                    Text(
                        isAgentReady
                            ? "后台运行正常，点击下一步继续。"
                            : "一键开启后台服务，无需复杂配置。"
                    )
                    .font(CicadaTypography.body)
                    .foregroundStyle(inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }

            Rectangle()
                .fill(hairline)
                .frame(height: 1)

            if isAgentReady {
                HStack(spacing: DesignMetrics.Spacing.s2) {
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(CicadaPalette.jadeAccent(isDark: isDark))
                    Text("已准备就绪，请点右下角「下一步」")
                        .font(CicadaTypography.bodyStrong)
                        .foregroundStyle(CicadaPalette.jadeAccent(isDark: isDark))
                }
            } else {
                HStack(spacing: DesignMetrics.Spacing.s3) {
                    Button {
                        enableAgentService()
                    } label: {
                        HStack(spacing: 7) {
                            if isInstallingAgent {
                                ProgressView().controlSize(.small).tint(.white)
                            } else {
                                Image(systemName: "bolt.fill").font(.system(size: 12, weight: .semibold))
                            }
                            Text(agentSMStatus == .requiresApproval ? "前往允许" : "开启服务")
                        }
                        .padding(.horizontal, DesignMetrics.Spacing.s5)
                    }
                    .buttonStyle(CicadaPrimaryJadeButtonStyle(isDark: isDark, height: 42))
                    .disabled(isInstallingAgent)

                    Button {
                        let copy = copyTextToPasteboard ?? MaintenanceHostInjections.copyTextToPasteboard
                        copy(daemonInstallCommand)
                        copiedFallbackCmd = true
                        actionFeedback = "已复制备用命令"
                    } label: {
                        Text(copiedFallbackCmd ? "已复制 ✓" : "复制命令")
                            .padding(.horizontal, DesignMetrics.Spacing.s4)
                    }
                    .buttonStyle(CicadaSoftPillButtonStyle(isDark: isDark, height: 42))
                }
            }

            if let feedback = actionFeedback {
                Text(feedback)
                    .font(CicadaTypography.caption)
                    .foregroundStyle(CicadaPalette.jadeAccent(isDark: isDark))
            }

            Spacer()
        }
        .padding(DesignMetrics.Spacing.s6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .cicadaGalleryCard(isDark: isDark, cornerRadius: DesignMetrics.Radius.xl)
    }

    // MARK: - Step 2 Right: 权限与离席防护

    private var protectionRightStage: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                // 合盖/熄屏防休眠守护（台式机直接走系统防休眠断言，无需安装 root 级合盖守护）
                HStack(spacing: DesignMetrics.Spacing.s4) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(hardware.onboardingSleepTitle)
                            .font(CicadaTypography.cardTitle)
                            .foregroundStyle(inkPrimary)
                        Text(hardware.onboardingSleepSubtitle)
                            .font(CicadaTypography.caption)
                            .foregroundStyle(inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: DesignMetrics.Spacing.s4)
                    if hardware.isDesktop || isSleepHoldReady {
                        CicadaFluidToggle(
                            isOn: $sleepToggleEnabled,
                            isDark: isDark,
                            width: 52,
                            height: 28
                        ) { enabled in
                            Task {
                                let outcome = await localInstrument.toggleLidSleepPreventionAsync(
                                    enabled: enabled,
                                    requireSleepHold: !hardware.isDesktop
                                )
                                switch outcome {
                                case .activated, .deactivated:
                                    actionFeedback = localInstrument.toastMessage
                                case .sleepHoldUnavailable, .daemonUnavailable, .failed:
                                    sleepToggleEnabled = !enabled
                                    actionFeedback = localInstrument.toastMessage ?? "请先返回上一步开启后台服务后再试"
                                }
                            }
                        }
                    } else {
                        Button {
                            enableSleepHoldService()
                        } label: {
                            Text(isInstallingSleepHold ? "开启中…" : "一键开启")
                                .padding(.horizontal, DesignMetrics.Spacing.s4)
                        }
                        .buttonStyle(CicadaPrimaryJadeButtonStyle(isDark: isDark, height: 34))
                        .disabled(isInstallingSleepHold)
                    }
                }
                .padding(.vertical, DesignMetrics.Spacing.s4)

            Rectangle().fill(hairline).frame(height: 1)

            HStack(spacing: DesignMetrics.Spacing.s4) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(PrivacyShieldInputFilter.permissionName)
                        .font(CicadaTypography.cardTitle)
                        .foregroundStyle(inkPrimary)
                    Text("让本机键鼠只操作幕帘，远程桌面仍可正常使用")
                        .font(CicadaTypography.caption)
                        .foregroundStyle(inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: DesignMetrics.Spacing.s4)
                if controlAuthorized {
                    readyBadge("已授权")
                } else {
                    Button(action: PrivacyShieldInputFilter.openPermissionSettings) {
                        Text("去授权").padding(.horizontal, DesignMetrics.Spacing.s4)
                    }
                    .buttonStyle(CicadaPrimaryJadeButtonStyle(isDark: isDark, height: 34))
                }
            }
            .padding(.vertical, DesignMetrics.Spacing.s4)

            Rectangle().fill(hairline).frame(height: 1)

            // 天气光影定位权限
            HStack(spacing: DesignMetrics.Spacing.s4) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("天气光影")
                        .font(CicadaTypography.cardTitle)
                        .foregroundStyle(inkPrimary)
                    Text("按所在地日照与天气自动变化幕帘光影")
                        .font(CicadaTypography.caption)
                        .foregroundStyle(inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: DesignMetrics.Spacing.s4)
                if locationPermission.isAuthorized {
                    readyBadge("已开启")
                } else if locationPermission.authorizationStatus == .notDetermined {
                    Button {
                        locationPermission.requestAuthorization()
                    } label: {
                        Text("开启定位").padding(.horizontal, DesignMetrics.Spacing.s4)
                    }
                    .buttonStyle(CicadaPrimaryJadeButtonStyle(isDark: isDark, height: 34))
                } else {
                    Button {
                        locationPermission.openSystemSettings()
                    } label: {
                        Text("前往设置")
                            .padding(.horizontal, DesignMetrics.Spacing.s4)
                    }
                    .buttonStyle(CicadaSoftPillButtonStyle(isDark: isDark, height: 34))
                }
            }
            .padding(.vertical, DesignMetrics.Spacing.s4)

            Rectangle().fill(hairline).frame(height: 1)

            // 异常抓拍权限
            HStack(spacing: DesignMetrics.Spacing.s4) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("异常抓拍")
                        .font(CicadaTypography.cardTitle)
                        .foregroundStyle(inkPrimary)
                    Text("锁屏后有人乱动电脑时自动录制现场视频")
                        .font(CicadaTypography.caption)
                        .foregroundStyle(inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: DesignMetrics.Spacing.s4)
                if cameraAuthStatus == .authorized {
                    readyBadge("已开启")
                } else if cameraAuthStatus == .notDetermined {
                    Button {
                        requestCameraAccess()
                    } label: {
                        Text("开启相机").padding(.horizontal, DesignMetrics.Spacing.s4)
                    }
                    .buttonStyle(CicadaPrimaryJadeButtonStyle(isDark: isDark, height: 34))
                } else {
                    PermissionFlowButton(pane: .camera) { _ in
                        Text("前往设置")
                            .font(CicadaTypography.caption)
                            .foregroundStyle(inkPrimary)
                            .padding(.horizontal, DesignMetrics.Spacing.s4)
                            .frame(height: 34)
                            .background(recessedWell)
                            .clipShape(Capsule())
                            .overlay(Capsule().strokeBorder(hairline, lineWidth: 1))
                    }
                    .buttonStyle(CicadaTactileButtonStyle(pressedScale: 0.95, hoverScale: 1.02))
                }
            }
            .padding(.vertical, DesignMetrics.Spacing.s4)

            Rectangle().fill(hairline).frame(height: 1)

            // 离席守护开关
            HStack(spacing: DesignMetrics.Spacing.s4) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(hardware.barkTriggerTitle)
                        .font(CicadaTypography.cardTitle)
                        .foregroundStyle(inkPrimary)
                    Text(hardware.barkTriggerSubtitle)
                        .font(CicadaTypography.caption)
                        .foregroundStyle(inkSecondary)
                }
                Spacer(minLength: DesignMetrics.Spacing.s4)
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
                    appModel.config.sentry.sentryTriggersInternetEnabled = enabled
                    if enabled && !appModel.config.sentry.hasNotificationEnabled {
                        appModel.config.sentry.sentryAlarmsSoundsEnabled = true
                    }
                }
            }
            .padding(.vertical, DesignMetrics.Spacing.s4)

            if let actionFeedback, !actionFeedback.isEmpty {
                Text(actionFeedback)
                    .font(CicadaTypography.caption)
                    .foregroundStyle(CicadaPalette.jadeAccent(isDark: isDark))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, DesignMetrics.Spacing.s2)
            }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .padding(.horizontal, DesignMetrics.Spacing.s6)
        .padding(.vertical, DesignMetrics.Spacing.s2)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .cicadaGalleryCard(isDark: isDark, cornerRadius: DesignMetrics.Radius.xl)
    }

    // MARK: - Step 3 Right: 阳极氧化黑曜石二维码票据

    private var pairRightStage: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: DesignMetrics.Spacing.s4) {
                HStack {
                    Text("配对码")
                        .font(CicadaTypography.caption)
                        .foregroundStyle(Color.white.opacity(0.68))
                    Spacer()
                    HStack(spacing: 6) {
                        Circle()
                            .fill(localInstrument.hasActiveDaemonChallenge ? CicadaPalette.jadeDarkBright : CicadaPalette.amberDark)
                            .frame(width: 6, height: 6)
                            .shadow(
                                color: (localInstrument.hasActiveDaemonChallenge ? CicadaPalette.jadeDarkBright : CicadaPalette.amberDark).opacity(0.6),
                                radius: 4
                            )
                        Text(localInstrument.hasActiveDaemonChallenge ? "扫码连接" : "等待服务")
                            .font(CicadaTypography.caption)
                            .foregroundStyle(Color.white.opacity(0.72))
                    }
                }

            Spacer(minLength: DesignMetrics.Spacing.s1)

            if !localInstrument.pendingPairingRequests.isEmpty {
                VStack(alignment: .leading, spacing: DesignMetrics.Spacing.s2) {
                    Text("待确认连接")
                        .font(CicadaTypography.caption)
                        .foregroundStyle(CicadaPalette.amberDark)
                    ForEach(localInstrument.pendingPairingRequests) { pending in
                        HStack(spacing: DesignMetrics.Spacing.s2) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(pending.clientName)
                                    .font(CicadaTypography.caption)
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                Text("请求访问本机")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(Color.white.opacity(0.60))
                            }
                            Spacer()
                            Button {
                                localInstrument.rejectPendingPairing(requestId: pending.requestId)
                            } label: {
                                Text("拒绝").padding(.horizontal, DesignMetrics.Spacing.s2)
                            }
                            .buttonStyle(CicadaSoftPillButtonStyle(isDark: true, height: 28))

                            Button {
                                localInstrument.approvePendingPairing(
                                    requestId: pending.requestId,
                                    scopes: ControlScope.iosDefaultScopes
                                )
                            } label: {
                                Text("允许连接").padding(.horizontal, DesignMetrics.Spacing.s3)
                            }
                            .buttonStyle(CicadaPrimaryJadeButtonStyle(isDark: true, height: 28))
                        }
                        .padding(DesignMetrics.Spacing.s2)
                        .background(Color.white.opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: DesignMetrics.Radius.sm, style: .continuous))
                    }
                }
            }

            if localInstrument.hasActiveDaemonChallenge,
               let qrImage = makeQRCodeImage(
                   from: localInstrument.pairingQRPayload(
                       deviceId: appModel.config.draft.deviceId,
                       relayURL: appModel.config.draft.activeRelayURL ?? ""
                   )
               )
            {
                Image(nsImage: qrImage)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 148, height: 148)
                    .padding(DesignMetrics.Spacing.s3)
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: DesignMetrics.Radius.md, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: DesignMetrics.Radius.md, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.35), lineWidth: 1)
                    )
                    .shadow(color: .black.opacity(0.45), radius: 20, y: 10)

                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(localInstrument.pairingCode, forType: .string)
                    copiedPairCode = true
                } label: {
                    VStack(spacing: DesignMetrics.Spacing.s1) {
                        Text(localInstrument.pairingCode)
                            .font(.system(size: 26, weight: .semibold))
                            .monospacedDigit()
                            .tracking(3.6)
                            .foregroundStyle(.white)
                        Text(copiedPairCode ? "已复制配对码 ✓" : "点击复制数字，或直接用手机扫码")
                            .font(CicadaTypography.caption)
                            .foregroundStyle(copiedPairCode ? CicadaPalette.jadeDarkBright : Color.white.opacity(0.64))
                    }
                }
                .buttonStyle(CicadaTactileButtonStyle(pressedScale: 0.96, hoverScale: 1.02))
            } else if isAgentReady {
                VStack(spacing: DesignMetrics.Spacing.s3) {
                    Image(systemName: "qrcode")
                        .font(.system(size: 38, weight: .ultraLight))
                        .foregroundStyle(CicadaPalette.jadeDarkBright)
                    Text("等待配对")
                        .font(CicadaTypography.body)
                        .foregroundStyle(Color.white.opacity(0.82))
                    Button {
                        copiedPairCode = false
                        localInstrument.rotatePairingCode()
                    } label: {
                        Text("重试").padding(.horizontal, DesignMetrics.Spacing.s5)
                    }
                    .buttonStyle(CicadaPrimaryJadeButtonStyle(isDark: true, height: 36))
                }
            } else {
                VStack(spacing: DesignMetrics.Spacing.s3) {
                    Image(systemName: "qrcode")
                        .font(.system(size: 40, weight: .ultraLight))
                        .foregroundStyle(Color.white.opacity(0.56))
                    Text("请先开启后台服务以生成二维码")
                        .font(CicadaTypography.body)
                        .foregroundStyle(Color.white.opacity(0.72))
                    Button {
                        enableAgentService()
                    } label: {
                        Text("开启服务").padding(.horizontal, DesignMetrics.Spacing.s5)
                    }
                    .buttonStyle(CicadaPrimaryJadeButtonStyle(isDark: true, height: 36))
                }
            }

            if let feedback = actionFeedback, !feedback.isEmpty {
                Text(feedback)
                    .font(CicadaTypography.caption)
                    .foregroundStyle(Color.white.opacity(0.76))
                    .multilineTextAlignment(.center)
            }

            Spacer(minLength: DesignMetrics.Spacing.s1)

            if !localInstrument.authorizedClients.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(CicadaPalette.jadeDarkBright)
                    Text("已连接 \(localInstrument.authorizedClients.count) 台设备")
                        .font(CicadaTypography.caption)
                        .monospacedDigit()
                        .foregroundStyle(.white)
                }
            }
            }
            .frame(maxWidth: .infinity)
        }
        .padding(DesignMetrics.Spacing.s6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            LinearGradient(
                colors: [Color(red: 0.11, green: 0.12, blue: 0.15), Color(red: 0.05, green: 0.055, blue: 0.075)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
        .clipShape(RoundedRectangle(cornerRadius: DesignMetrics.Radius.xl, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DesignMetrics.Radius.xl, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.18), Color.white.opacity(0.06)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 1
                )
        )
        .shadow(color: .black.opacity(isDark ? 0.45 : 0.18), radius: 22, y: 10)
        .task(id: localInstrument.pairingSessionID) {
            await localInstrument.showPairingCode()
        }
        .onChange(of: localInstrument.pairingCode) { _ in copiedPairCode = false }
    }

    // MARK: - Fixed 92pt Bottom Navigation Dock（按钮位置完全锁死，零跳动）

    private var bottomNavigationDock: some View {
        VStack(spacing: 0) {
            Rectangle().fill(hairline).frame(height: 1)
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
                    .padding(.horizontal, DesignMetrics.Spacing.s5)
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
                        onClose(true)
                    }
                } label: {
                    HStack(spacing: 7) {
                        Text(step == .pair ? "开始使用" : "下一步")
                        Image(systemName: step == .pair ? "checkmark" : "arrow.right")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .padding(.horizontal, DesignMetrics.Spacing.s6)
                }
                .buttonStyle(CicadaPrimaryJadeButtonStyle(isDark: isDark, height: 42))
            }
            .padding(.horizontal, DesignMetrics.Spacing.s10)
            .frame(height: 91)
        }
        .frame(height: 92)
    }

    private func readyBadge(_ title: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 12))
            Text(title)
                .font(CicadaTypography.caption)
        }
        .padding(.horizontal, DesignMetrics.Spacing.s3)
        .frame(height: 30)
        .background(CicadaPalette.jadeMid.opacity(isDark ? 0.20 : 0.12))
        .foregroundStyle(CicadaPalette.jadeAccent(isDark: isDark))
        .clipShape(Capsule())
        .overlay(Capsule().strokeBorder(CicadaPalette.jadeMid.opacity(0.24), lineWidth: 0.8))
    }

    // MARK: - Actions & Status Polling

    private func enableAgentService() {
        isInstallingAgent = true
        actionFeedback = "正在开启后台服务…"
        let installer = launchDaemonInstaller ?? MaintenanceHostInjections.launchDaemonInstaller
        Task {
            let outcome = await Task.detached(priority: .userInitiated) {
                installer()
            }.value
            switch outcome {
            case .enabled:
                actionFeedback = "后台服务已开启"
            case .requiresApproval:
                actionFeedback = "请在系统设置「登录项与扩展」中允许后台运行"
            case .failed:
                actionFeedback = "开启未成功，可复制备用命令在终端执行"
            }
            try? await Task.sleep(nanoseconds: 800_000_000)
            await refreshAllStatuses()
            isInstallingAgent = false
        }
    }

    private func enableSleepHoldService() {
        isInstallingSleepHold = true
        actionFeedback = "正在开启\(hardware.onboardingSleepTitle)…"
        let installer = launchSleepHoldInstaller ?? MaintenanceHostInjections.launchSleepHoldInstaller
        Task {
            let outcome = await Task.detached(priority: .userInitiated) {
                installer()
            }.value
            switch outcome {
            case .enabled:
                actionFeedback = "已开启\(hardware.onboardingSleepTitle)"
                _ = await localInstrument.setLidSleepPreventionAsync(enabled: true)
            case .requiresApproval:
                actionFeedback = "请在系统设置「登录项与扩展」中允许后台运行"
            case .failed:
                actionFeedback = "开启未成功，请稍后重试"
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
        controlAuthorized = PrivacyShieldInputFilter.isAuthorized
        agentSMStatus = SMAppService.agent(plistName: "com.cicada.agent.plist").status
        sleepHoldSMStatus = SMAppService.daemon(plistName: "com.cicada.sleephold.plist").status
        cameraAuthStatus = AVCaptureDevice.authorizationStatus(for: .video)
        locationPermission.refreshStatus()

        if step == .welcome {
            appModel.config.load()
        }
        if !localInstrument.isTogglingLidSleepPrevention {
            sleepToggleEnabled = appModel.isSleepHoldActive || localInstrument.nativePowerAssertionActive
        }
        sentryToggleEnabled = appModel.config.sentry.hasTriggerEnabled
        await localInstrument.refreshFromHostAsync(deviceId: appModel.config.draft.deviceId)
        isDaemonPortReachable = await probeDaemonHealth(port: Int(localInstrument.localControlPort ?? 18787))
        let candidateSockets = [RuntimePaths.systemSleepHoldSocketPath, RuntimePaths.sleepHoldSocketPath]
        isSleepHoldSocketReady = await Task.detached(priority: .utility) {
            candidateSockets.contains { Self.probeSleepHoldPing(path: $0) }
        }.value
        if OnboardingCompletionPolicy.hasAllRequiredAuthorizations(
            isDaemonReady: isAgentReady,
            isDesktop: hardware.isDesktop,
            isSleepHoldReady: isSleepHoldReady,
            isLocationAuthorized: locationPermission.isAuthorized,
            isCameraAuthorized: cameraAuthStatus == .authorized
        ) {
            OnboardingCompletionPolicy.markCompleted()
        }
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
