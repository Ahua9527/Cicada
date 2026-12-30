import AppKit
import CicadaCore
import SwiftUI

/// 画廊极简版 macOS 本机控制仪（920×600 · 纯白/黑曜石无框画廊空间 · 蝉翼翡翠青品牌色系）。
///
/// 三分区顶栏胶囊与现有 `NavSection` 保持 1:1 映射，彻底收敛历史重复入口与多重弹窗：
/// - `.overview`    → 「本机」：无框硬件舞台 + 翡翠青液态胶囊租约滑块 + 三档离开模式 + 2×2 核心开关便当
/// - `.maintenance` → 「配对」：黑曜石一次性二维码票据卡 + 待确认配对审批 + 已连设备列表（支持单端移除）
/// - `.settings`    → 「设置」：统一三段式设置中心（连接 / 守护与通知 / 系统），零重叠弹窗、零重复配置项
struct GalleryControlCenterView: View {
    private enum UnifiedSettingsSection: String, CaseIterable, Hashable {
        case connection
        case protection
        case system

        var title: String {
            switch self {
            case .connection: return "连接"
            case .protection: return "守护与通知"
            case .system: return "系统"
            }
        }

        var subtitle: String {
            switch self {
            case .connection: return "管理远程转发地址与局域网直连"
            case .protection: return "离席报警条件、手机推送与异常抓拍"
            case .system: return "开机启动、权限引导、本地文件与后台服务"
            }
        }
    }

    @EnvironmentObject var appModel: AppModel
    @EnvironmentObject var router: ControlCenterRouter
    @ObservedObject var localInstrument: LocalInstrumentModel
    @ObservedObject var privacyShield: PrivacyShieldModel
    @ObservedObject var config: ConfigModel
    @ObservedObject var sentinels: SentinelsModel
    @ObservedObject var sleepHold: SleepHoldModel

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.daemonInstallCommand) private var daemonInstallCommand
    @Environment(\.sleepHoldInstallCommand) private var sleepHoldInstallCommand
    @Environment(\.launchDaemonInstaller) private var launchDaemonInstaller
    @Environment(\.launchSleepHoldInstaller) private var launchSleepHoldInstaller
    @Environment(\.setSleepGuard) private var setSleepGuard
    @Environment(\.openSetupGuide) private var openSetupGuide
    @Environment(\.launchAtLoginToggle) private var launchAtLoginToggle
    @Environment(\.interfaceLanguageStore) private var languageStore
    @Environment(\.menuBarIconStore) private var menuBarIconStore
    @Environment(\.appUpdateStore) private var appUpdateStore
    @Environment(\.folderActions) private var folderActions
    @Environment(\.runStartupChecks) private var runStartupChecks
    @Environment(\.copyTextToPasteboard) private var copyTextToPasteboard
    @Environment(\.cameraAuthorizationStatus) private var cameraAuthorizationStatus
    @Environment(\.requestCameraPermission) private var requestCameraPermission
    @Environment(\.cameraOptions) private var cameraOptions

    @AppStorage("app.interfaceLanguage") private var fallbackInterfaceLanguage: String = "auto"
    @State private var fallbackShowMenuBarIcon: Bool = true

    private let hardware = MacHardwareProfile.current
    private var localHostName: String? { LocalHostInfo.localizedName }

    @State private var settingsSection: UnifiedSettingsSection = .connection
    @State private var showLockConfirmSheet = false
    @State private var sleepGuardRequest: Bool?
    @State private var isDraggingLeaseSlider = false
    @State private var dragLeaseFraction: Double?
    @State private var dragLeaseInfinite: Bool?
    @State private var isPushingInfiniteGate = false
    @State private var copiedPairCode = false
    @State private var copiedDaemonCmd = false

    // 远程连接保存反馈
    @State private var connectionSaveBanner: (ok: Bool, text: String)?
    @State private var relayURLDraft: String = ""
    @FocusState private var relayURLFocused: Bool

    // Bark 推送测试状态
    @State private var isTestingBarkPush = false
    @State private var barkTestFeedback: (ok: Bool, text: String)?
    @State private var barkTestTask: Task<Void, Never>?
    @FocusState private var barkURLFocused: Bool

    // 异常抓拍相机状态
    @State private var cameraAuthStatus: CameraAuthorizationStatus?
    @State private var isRequestingCameraPermission = false
    @State private var availableCameras: [CameraOption] = []
    @State private var cameraRefreshTask: Task<Void, Never>?

    private var isDark: Bool { colorScheme == .dark }
    private var inkPrimary: Color { CicadaPalette.inkPrimary(isDark: isDark) }
    private var inkSecondary: Color { CicadaPalette.inkSecondary(isDark: isDark) }
    private var inkTertiary: Color { CicadaPalette.inkTertiary(isDark: isDark) }
    private var elevatedCard: Color { CicadaPalette.elevatedCard(isDark: isDark) }
    private var recessedWell: Color { CicadaPalette.recessedWell(isDark: isDark) }
    private var canvasBg: Color { CicadaPalette.canvas(isDark: isDark) }
    private var hairline: Color { CicadaPalette.hairline(isDark: isDark) }

    private var activeTab: NavSection { router.selection ?? .overview }

    private var currentAwayMode: AwayProtectionMode {
        if appModel.isScreenLocked { return .systemLock }
        return privacyShield.isEngaged ? .privacyShield : .awake
    }

    private var displayedIsInfinite: Bool {
        if let dragLeaseInfinite {
            return dragLeaseInfinite
        }
        if let sleepGuardRequest {
            return sleepGuardRequest
        }
        return localInstrument.isContinuousProtectionActive
    }

    private var leaseSliderFractionBinding: Binding<Double> {
        Binding(
            get: { dragLeaseFraction ?? localInstrument.displayLeaseFraction },
            set: { next in
                if isDraggingLeaseSlider {
                    if dragLeaseFraction != next {
                        dragLeaseFraction = next
                    }
                } else if localInstrument.leaseFraction != next {
                    localInstrument.leaseFraction = next
                }
            }
        )
    }

    private var leaseSliderInfiniteBinding: Binding<Bool> {
        Binding(
            get: { displayedIsInfinite },
            set: { next in
                if isDraggingLeaseSlider {
                    if dragLeaseInfinite != next {
                        dragLeaseInfinite = next
                    }
                }
            }
        )
    }

    private static func formatLeaseDuration(fraction: Double) -> String {
        let clamped = max(0, min(1, fraction))
        let totalMinutes = Int((30.0 + clamped * 210.0).rounded())
        return String(format: "%02d:%02d", totalMinutes / 60, totalMinutes % 60)
    }

    private var barkEnabledBinding: Binding<Bool> {
        Binding(
            get: { config.sentry.sentryAlarmsNotificationType == .bark },
            set: { enabled in
                withAnimation(reduceMotion ? .easeOut(duration: 0.14) : .spring(response: 0.30, dampingFraction: 0.84)) {
                    config.sentry.sentryAlarmsNotificationType = enabled ? .bark : .none
                }
                if !enabled {
                    barkTestTask?.cancel()
                    barkTestTask = nil
                    isTestingBarkPush = false
                    barkTestFeedback = nil
                }
            }
        )
    }

    private var recordingEnabledBinding: Binding<Bool> {
        Binding(
            get: { config.sentry.sentryRecordingEnabled },
            set: { enabled in
                config.sentry.sentryRecordingEnabled = enabled
                if enabled, cameraAuthStatus == .notDetermined {
                    requestCameraAccess()
                }
            }
        )
    }

    private var sentrySaveError: String? {
        guard case let .err(error) = appModel.config.sentrySaveState else { return nil }
        return error
    }

    private func syncRelayURLDraftFromConfig() {
        let raw = config.draft.relayURL.trimmingCharacters(in: .whitespacesAndNewlines)
        relayURLDraft = (raw.lowercased() == RelayURLNormalizer.placeholderRelayURL) ? "" : raw
    }

    private var defaultRelayOptionURL: String {
        RelayURLNormalizer.configuredDefaultRelayURL() ?? RelayURLNormalizer.defaultReleaseRelayURL
    }

    private func saveConnectionFromUI() {
        guard !isSavingConnection else { return }
        let normalized = RelayURLNormalizer.normalize(relayURLDraft)
        if !normalized.isEmpty {
            relayURLDraft = normalized
        }
        Task {
            await appModel.config.saveConnection(relayURL: relayURLDraft)
            switch appModel.config.connectionSaveState {
            case .ok:
                syncRelayURLDraftFromConfig()
                let message = appModel.config.draft.isPlaceholderRelayURL
                    ? "已关闭远程转发，仅使用同网直连"
                    : "远程地址已保存"
                connectionSaveBanner = (true, message)
                appModel.localInstrument.toastMessage = message
                appModel.localInstrument.refreshFromHost(deviceId: appModel.config.draft.deviceId)
            case let .err(msg):
                connectionSaveBanner = (false, msg)
            default:
                break
            }
        }
    }

    private var isSavingConnection: Bool {
        config.connectionSaveState == .saving
    }

    var body: some View {
        ZStack {
            canvasBg.ignoresSafeArea()

            VStack(spacing: 0) {
                headerBar
                    .frame(height: 60)
                    .padding(.horizontal, DesignMetrics.Spacing.s8)

                Group {
                    switch activeTab {
                    case .overview:
                        localInstrumentTab
                    case .maintenance:
                        pairingTab
                    case .settings:
                        unifiedSettingsTab
                    }
                }
                .padding(.horizontal, DesignMetrics.Spacing.s8)
                .padding(.top, DesignMetrics.Spacing.s2)
                .padding(.bottom, DesignMetrics.Spacing.s7)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 880, maxWidth: .infinity, minHeight: 600, maxHeight: .infinity)
        .overlay(alignment: .bottom) {
            if let toast = appModel.localInstrument.toastMessage, !toast.isEmpty {
                HStack(spacing: DesignMetrics.Spacing.s2) {
                    Circle()
                        .fill(CicadaPalette.jadeDarkBright)
                        .frame(width: 6, height: 6)
                    Text(toast)
                        .font(CicadaTypography.caption)
                        .foregroundStyle(isDark ? CicadaPalette.inkPrimary(isDark: false) : Color.white)
                }
                .padding(.horizontal, DesignMetrics.Spacing.s4)
                .padding(.vertical, 9)
                .background(isDark ? Color(red: 0.96, green: 0.97, blue: 0.98) : Color(red: 0.08, green: 0.09, blue: 0.12))
                .clipShape(Capsule())
                .overlay(Capsule().strokeBorder(isDark ? Color.black.opacity(0.08) : Color.white.opacity(0.12), lineWidth: 1))
                .shadow(color: .black.opacity(0.22), radius: 16, y: 6)
                .padding(.bottom, DesignMetrics.Spacing.s5)
                .transition(.opacity)
                .allowsHitTesting(false)
                .task(id: toast) {
                    try? await Task.sleep(nanoseconds: 2_800_000_000)
                    if appModel.localInstrument.toastMessage == toast {
                        withAnimation(.easeOut(duration: 0.2)) {
                            appModel.localInstrument.toastMessage = nil
                        }
                    }
                }
            }
        }
        .overlay {
            if showLockConfirmSheet {
                SystemLockSlideConfirmModal(
                    isDark: isDark,
                    onConfirm: {
                        showLockConfirmSheet = false
                        appModel.privacyShield.onEscalateToSystemLock?()
                    },
                    onCancel: {
                        showLockConfirmSheet = false
                    }
                )
                .transition(.opacity)
            }
        }
        .onAppear {
            consumePendingSettingsTab()
            syncRelayURLDraftFromConfig()
        }
        .onDisappear {
            barkTestTask?.cancel()
            barkTestTask = nil
            isTestingBarkPush = false
            cameraRefreshTask?.cancel()
            cameraRefreshTask = nil
        }
        .onChange(of: router.pendingSettingsTab) { _ in
            consumePendingSettingsTab()
        }
        .onChange(of: config.draft.relayURL) { _ in
            if !relayURLFocused {
                syncRelayURLDraftFromConfig()
            }
            if connectionSaveBanner != nil {
                connectionSaveBanner = nil
            }
        }
        .onChange(of: relayURLDraft) { _ in
            if connectionSaveBanner != nil {
                connectionSaveBanner = nil
            }
        }
    }

    // MARK: - Top Minimalist Gallery Header（仅保留：品牌字标 + 三段主导航 + 单一状态胶囊）

    private var headerBar: some View {
        HStack(spacing: 0) {
            Text("cicada.")
                .font(CicadaTypography.brand)
                .tracking(-0.5)
                .foregroundStyle(inkPrimary)
                .frame(width: 210, alignment: .leading)

            Spacer()

            CicadaGlassSegmentedControl(
                options: [
                    CicadaSegmentOption(value: NavSection.overview, title: "本机"),
                    CicadaSegmentOption(value: NavSection.maintenance, title: "配对"),
                    CicadaSegmentOption(value: NavSection.settings, title: "设置"),
                ],
                selection: Binding(
                    get: { activeTab },
                    set: { newTab in
                        withAnimation(reduceMotion ? .easeOut(duration: 0.14) : .spring(response: 0.32, dampingFraction: 0.80)) {
                            router.selection = newTab
                        }
                    }
                ),
                height: 36,
                isDark: isDark
            )
            .frame(width: 244)

            Spacer()

            HStack {
                Spacer()
                Button {
                    if !appModel.localInstrument.isLocalDaemonReady {
                        if let openSetupGuide {
                            openSetupGuide()
                        } else {
                            settingsSection = .system
                            router.selection = .settings
                        }
                    } else if relayConnected {
                        settingsSection = .connection
                        router.selection = .settings
                    } else {
                        router.selection = .maintenance
                    }
                } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(headerStatusDotColor)
                            .frame(width: 6, height: 6)
                            .shadow(color: headerStatusDotColor.opacity(0.45), radius: 3)
                        Text(headerStatusBadgeText)
                            .font(CicadaTypography.caption)
                            .monospacedDigit()
                            .foregroundStyle(
                                appModel.localInstrument.isLocalDaemonReady
                                    ? inkSecondary
                                    : CicadaPalette.amberAccent(isDark: isDark)
                            )
                            .lineLimit(1)
                    }
                    .padding(.horizontal, DesignMetrics.Spacing.s3)
                    .frame(height: 32)
                    .background(elevatedCard)
                    .clipShape(Capsule())
                    .overlay(Capsule().strokeBorder(hairline, lineWidth: 1))
                    .shadow(color: Color.black.opacity(isDark ? 0.24 : 0.04), radius: 3, y: 1)
                }
                .buttonStyle(CicadaTactileButtonStyle(pressedScale: 0.95, hoverScale: 1.02))
            }
            .frame(width: 210, alignment: .trailing)
        }
    }

    // MARK: - Tab 1: 本机画廊主控台（去除冗余底栏快捷跳转，专注本机日常操控）

    private var localInstrumentTab: some View {
        let awayMode = currentAwayMode

        return HStack(spacing: DesignMetrics.Spacing.s8) {
            // 左区：自动识别机型的无框硬件舞台 + 标题与租约时间 + 翡翠青液态胶囊滑块
            VStack(alignment: .leading, spacing: 0) {
                ZStack {
                    RadialGradient(
                        colors: [
                            awayMode == .systemLock
                                ? CicadaPalette.emberMid.opacity(isDark ? 0.22 : 0.16)
                                : (isDark ? CicadaPalette.jadeMid.opacity(0.14) : CicadaPalette.jadeBright.opacity(0.16)),
                            .clear,
                        ],
                        center: .center,
                        startRadius: 12,
                        endRadius: 185
                    )

                    Image(hardware.assetName, bundle: .module)
                        .resizable()
                        .scaledToFit()
                        .frame(maxHeight: hardware.isDesktop ? 264 : 300)
                        .shadow(color: .black.opacity(isDark ? 0.45 : 0.08), radius: 6, y: 4)
                        .shadow(color: .black.opacity(isDark ? 0.62 : 0.14), radius: 28, y: 18)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.bottom, DesignMetrics.Spacing.s3)

                VStack(alignment: .leading, spacing: DesignMetrics.Spacing.s4) {
                    HStack(alignment: .lastTextBaseline) {
                        VStack(alignment: .leading, spacing: DesignMetrics.Spacing.s1) {
                            if awayMode == .privacyShield && privacyShield.inputMode == .remote {
                                Menu {
                                    Picker("幕帘材质", selection: $privacyShield.activeTheme) {
                                        ForEach(PrivacyShieldTheme.allCases) { theme in
                                            Text(theme.displayName).tag(theme)
                                        }
                                    }
                                } label: {
                                    heroHeading(awayMode: awayMode)
                                }
                                .menuStyle(.borderlessButton)
                                .fixedSize()
                                .help("切换幕帘材质")
                            } else {
                                heroHeading(awayMode: awayMode)
                            }
                            Text(heroSubtitle(awayMode: awayMode))
                                .font(CicadaTypography.body)
                                .foregroundStyle(
                                    isPushingInfiniteGate || (awayMode == .awake && displayedIsInfinite)
                                        ? CicadaPalette.jadeAccent(isDark: isDark)
                                        : inkSecondary
                                )
                        }
                        Spacer()
                        Group {
                            if awayMode == .systemLock {
                                Text("LOCK")
                                    .font(CicadaTypography.displayMetric)
                                    .monospacedDigit()
                                    .tracking(-1.2)
                                    .foregroundStyle(CicadaPalette.crimsonAccent(isDark: isDark))
                            } else if displayedIsInfinite {
                                CicadaInfinityGlyph(
                                    color: CicadaPalette.jadeAccent(isDark: isDark),
                                    lineWidth: 2.8,
                                    isAnimated: false
                                )
                                .frame(width: 38, height: 20)
                                .accessibilityLabel("无限时长")
                            } else {
                                Text(
                                    isDraggingLeaseSlider
                                        ? Self.formatLeaseDuration(fraction: dragLeaseFraction ?? localInstrument.displayLeaseFraction)
                                        : localInstrument.formattedDisplayLeaseDuration
                                )
                                    .font(CicadaTypography.displayMetric)
                                    .monospacedDigit()
                                    .tracking(-1.2)
                                    .foregroundStyle(inkPrimary)
                            }
                        }
                        .frame(minHeight: 41, alignment: .trailing)
                    }

                    CicadaLiquidCapsuleSlider(
                        fraction: leaseSliderFractionBinding,
                        isInfinite: leaseSliderInfiniteBinding,
                        isDark: isDark,
                        isDangerMode: awayMode == .systemLock,
                        rightLabel: "4h",
                        height: 46,
                        onEditingChanged: { dragging in
                            isDraggingLeaseSlider = dragging
                            if dragging {
                                dragLeaseFraction = localInstrument.displayLeaseFraction
                                dragLeaseInfinite = displayedIsInfinite
                            } else {
                                dragLeaseFraction = nil
                                dragLeaseInfinite = nil
                                isPushingInfiniteGate = false
                            }
                        },
                        onInfiniteGatePushChanged: { pushing in
                            if isPushingInfiniteGate != pushing {
                                isPushingInfiniteGate = pushing
                            }
                        },
                        onCommit: { committed in
                            sleepGuardRequest = nil
                            dragLeaseFraction = nil
                            dragLeaseInfinite = nil
                            isPushingInfiniteGate = false
                            if localInstrument.leaseFraction != committed {
                                localInstrument.leaseFraction = committed
                            }
                            localInstrument.commitWorkSessionLease()
                        },
                        onToggleInfinite: { enabled in
                            dragLeaseFraction = nil
                            dragLeaseInfinite = nil
                            isPushingInfiniteGate = false
                            guard sleepGuardRequest == nil && !localInstrument.isTogglingLidSleepPrevention else { return }
                            sleepGuardRequest = enabled
                        }
                    )
                    .disabled(awayMode == .systemLock)
                    .opacity(awayMode == .systemLock ? 0.58 : 1.0)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // 右区：三档离开保护切换 + 2×2 核心开关微便当（充裕留白与基线对齐）
            VStack(spacing: DesignMetrics.Spacing.s4) {
                awayModeSegmentedBar(awayMode: awayMode)
                    .help(privacyShield.isEngaged ? privacyShield.inputMode.statusText : "开启幕帘后，可拨开查看桌面，不能操作下方窗口")

                VStack(spacing: DesignMetrics.Spacing.s4) {
                    HStack(spacing: DesignMetrics.Spacing.s4) {
                        MicroBentoTile(
                            title: isTimedWakeOnly ? "定时唤醒" : hardware.sleepTileTitle,
                            value: sleepGuardSubtitle,
                            systemImage: hardware.isDesktop ? "bolt.shield" : "sunrise",
                            activeSystemImage: hardware.isDesktop ? "bolt.shield.fill" : "sunrise.fill",
                            isOn: isSleepGuardActive || isTimedWakeOnly,
                            isDark: isDark,
                            isBusy: sleepGuardRequest != nil || localInstrument.isTogglingLidSleepPrevention
                        ) { newState in
                            sleepGuardRequest = newState
                        }
                        .task(id: sleepGuardRequest) {
                            guard let enabled = sleepGuardRequest else { return }
                            if let setSleepGuard {
                                await setSleepGuard(appModel, enabled)
                            } else {
                                _ = await localInstrument.toggleLidSleepPreventionAsync(
                                    enabled: enabled,
                                    requireSleepHold: !hardware.isDesktop
                                )
                            }
                            if !Task.isCancelled { sleepGuardRequest = nil }
                        }
                        .onDisappear { sleepGuardRequest = nil }

                        MicroBentoTile(
                            title: "锁屏时自动守护",
                            value: config.sentry.hasTriggerEnabled
                                ? (config.sentry.hasNotificationEnabled ? "已开启" : "未配告警方式")
                                : "已关闭",
                            systemImage: "eye",
                            activeSystemImage: "eye.fill",
                            isOn: config.sentry.hasTriggerEnabled,
                            isDark: isDark
                        ) { newState in
                            config.sentry.setDefaultTriggers(enabled: newState)
                            if newState && !config.sentry.hasNotificationEnabled {
                                config.sentry.sentryAlarmsSoundsEnabled = true
                                localInstrument.toastMessage = "已开启离席守护与本机告警音（可在设置中配置 Bark 手机推送）"
                            }
                        }
                    }

                    HStack(spacing: DesignMetrics.Spacing.s4) {
                        MicroBentoTile(
                            title: "同网直连",
                            value: localInstrument.isLocalNetworkReady ? "局域网可发现"
                                : (localInstrument.bonjourEnabled ? "等待后台服务" : "已关闭"),
                            systemImage: "wifi",
                            activeSystemImage: "wifi",
                            isOn: localInstrument.bonjourEnabled,
                            isDark: isDark
                        ) { newState in
                            localInstrument.bonjourEnabled = newState
                            localInstrument.persistLocalPolicyInBackground()
                        }

                        MicroBentoTile(
                            title: "到期自动锁屏",
                            value: displayedIsInfinite
                                ? "无限模式不触发"
                                : (localInstrument.autoLockOnLeaseExpiry ? "计时结束后锁屏" : "仅结束计时"),
                            systemImage: "lock.rotation",
                            activeSystemImage: "lock.fill",
                            isOn: localInstrument.autoLockOnLeaseExpiry,
                            isDark: isDark
                        ) { newState in
                            localInstrument.autoLockOnLeaseExpiry = newState
                            localInstrument.persistLocalPolicyInBackground()
                        }
                    }
                }
                .frame(maxHeight: .infinity)
            }
            .frame(width: 396)
        }
    }

    private func awayModeSegmentedBar(awayMode: AwayProtectionMode) -> some View {
        CicadaGlassSegmentedControl(
            options: [
                CicadaSegmentOption(
                    value: AwayProtectionMode.awake,
                    title: "常亮",
                    systemImage: "sun.max",
                    activeSystemImage: "sun.max.fill"
                ),
                CicadaSegmentOption(
                    value: AwayProtectionMode.privacyShield,
                    title: "幕帘",
                    systemImage: "sparkles",
                    tintOverride: CicadaPalette.jadeAccent(isDark: isDark)
                ),
                CicadaSegmentOption(
                    value: AwayProtectionMode.systemLock,
                    title: "锁屏",
                    systemImage: "lock.shield",
                    activeSystemImage: "lock.shield.fill",
                    tintOverride: CicadaPalette.emberMid
                ),
            ],
            selection: Binding(
                get: { awayMode },
                set: { mode in
                    switch mode {
                    case .awake:
                        if privacyShield.isEngaged {
                            Task { await privacyShield.requestUnlock() }
                        }
                    case .privacyShield:
                        if !privacyShield.isEngaged { privacyShield.toggle() }
                    case .systemLock:
                        showLockConfirmSheet = true
                    }
                }
            ),
            height: 46,
            isDark: isDark
        )
    }

    // MARK: - Tab 2: 配对与已连设备（纯粹聚焦配对码与设备授权，移除嵌套「系统维护」入口）

    private var pairingTab: some View {
        HStack(spacing: DesignMetrics.Spacing.s5) {
            // 左侧阳极氧化黑曜石配对卡
            VStack(spacing: DesignMetrics.Spacing.s4) {
                HStack {
                    Text("配对码")
                        .font(CicadaTypography.caption)
                        .foregroundStyle(Color.white.opacity(0.68))
                    Spacer()
                    HStack(spacing: 6) {
                        Circle()
                            .fill(
                                appModel.localInstrument.hasActiveDaemonChallenge
                                    ? CicadaPalette.jadeDarkBright
                                    : CicadaPalette.amberDark
                            )
                            .frame(width: 6, height: 6)
                            .shadow(
                                color: (appModel.localInstrument.hasActiveDaemonChallenge ? CicadaPalette.jadeDarkBright : CicadaPalette.amberDark).opacity(0.6),
                                radius: 4
                            )
                        Text(
                            appModel.localInstrument.isLocalNetworkReady
                                ? "同网就绪"
                                : (appModel.localInstrument.isLocalDaemonReady ? "同网已关" : "服务未开")
                        )
                        .font(CicadaTypography.caption)
                        .foregroundStyle(Color.white.opacity(0.72))
                    }
                }

                Spacer()

                if localInstrument.hasActiveDaemonChallenge {
                    if let qrImage = QRCodeImageCache.shared.image(
                        for: localInstrument.pairingQRPayload(
                            deviceId: config.draft.deviceId,
                            relayURL: config.draft.activeRelayURL ?? ""
                        )
                    ) {
                        Image(nsImage: qrImage)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 136, height: 136)
                            .padding(DesignMetrics.Spacing.s3)
                            .background(Color.white)
                            .clipShape(RoundedRectangle(cornerRadius: DesignMetrics.Radius.md, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: DesignMetrics.Radius.md, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.35), lineWidth: 1)
                            )
                            .shadow(color: .black.opacity(0.45), radius: 20, y: 10)
                    }

                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(localInstrument.pairingCode, forType: .string)
                        copiedPairCode = true
                    } label: {
                        VStack(spacing: DesignMetrics.Spacing.s1) {
                            Text(localInstrument.pairingCode)
                                .font(.system(size: 26, weight: .semibold))
                                .monospacedDigit()
                                .tracking(3.2)
                                .foregroundStyle(.white)
                            Text(copiedPairCode ? "已复制配对码 ✓" : "手机扫码，或输入上方 6 位数字")
                                .font(CicadaTypography.caption)
                                .foregroundStyle(copiedPairCode ? CicadaPalette.jadeDarkBright : Color.white.opacity(0.64))
                        }
                    }
                    .buttonStyle(CicadaTactileButtonStyle(pressedScale: 0.96, hoverScale: 1.02))
                } else if localInstrument.isLocalDaemonReady && !localInstrument.bonjourEnabled {
                    VStack(spacing: DesignMetrics.Spacing.s3) {
                        Image(systemName: "wifi.slash")
                            .font(.system(size: 34, weight: .light))
                            .foregroundStyle(CicadaPalette.amberDark)
                        Text("同网直连已关闭")
                            .font(CicadaTypography.cardTitle)
                            .foregroundStyle(.white)
                        Text("开启同网直连后可生成二维码配对新手机")
                            .font(CicadaTypography.caption)
                            .foregroundStyle(Color.white.opacity(0.68))
                            .multilineTextAlignment(.center)
                            .lineSpacing(3)
                        Button {
                            localInstrument.bonjourEnabled = true
                            localInstrument.persistLocalPolicyInBackground()
                        } label: {
                            Text("开启同网直连")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(CicadaPrimaryJadeButtonStyle(isDark: true, height: 38))
                        .padding(.top, DesignMetrics.Spacing.s1)
                    }
                    .padding(.vertical, DesignMetrics.Spacing.s2)
                } else if localInstrument.isLocalDaemonReady {
                    Text("等待配对")
                        .font(CicadaTypography.body)
                        .foregroundStyle(Color.white.opacity(0.82))
                } else {
                    VStack(spacing: DesignMetrics.Spacing.s3) {
                        Image(systemName: "bolt.horizontal.circle")
                            .font(.system(size: 36, weight: .light))
                            .foregroundStyle(CicadaPalette.amberDark)
                        Text("后台服务未开启")
                            .font(CicadaTypography.cardTitle)
                            .foregroundStyle(.white)
                        Text("开启后可用手机扫码配对并远程控制")
                            .font(CicadaTypography.caption)
                            .foregroundStyle(Color.white.opacity(0.68))
                            .multilineTextAlignment(.center)
                            .lineSpacing(3)
                            .padding(.horizontal, DesignMetrics.Spacing.s2)

                        Button {
                            startDaemonService()
                        } label: {
                            HStack(spacing: 7) {
                                Image(systemName: "bolt.fill")
                                    .font(.system(size: 12, weight: .semibold))
                                Text("开启服务")
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(CicadaPrimaryJadeButtonStyle(isDark: true, height: 40))
                        .padding(.top, DesignMetrics.Spacing.s1)
                    }
                    .padding(.vertical, DesignMetrics.Spacing.s2)
                }

                Spacer()

                if localInstrument.isLocalNetworkReady {
                    Button {
                        copiedPairCode = false
                        localInstrument.rotatePairingCode()
                    } label: {
                        Text(localInstrument.hasActiveDaemonChallenge ? "换个新码" : "重试")
                            .font(CicadaTypography.bodyStrong)
                            .frame(maxWidth: .infinity)
                            .frame(height: 40)
                            .background(Color.white.opacity(0.10))
                            .foregroundStyle(.white)
                            .clipShape(Capsule())
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 1))
                    }
                    .buttonStyle(CicadaTactileButtonStyle(pressedScale: 0.96, hoverScale: 1.015))
                }
            }
            .task(id: localInstrument.pairingSessionID) {
                await localInstrument.showPairingCode()
            }
            .onChange(of: localInstrument.pairingCode) { _ in copiedPairCode = false }
            .padding(DesignMetrics.Spacing.s6)
            .frame(width: 328)
            .frame(maxHeight: .infinity)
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

            // 右侧已连设备列表
            VStack(alignment: .leading, spacing: DesignMetrics.Spacing.s4) {
                HStack(alignment: .center) {
                    Text("已连设备")
                        .font(CicadaTypography.sectionTitle)
                        .tracking(-0.3)
                        .foregroundStyle(inkPrimary)
                    Spacer()
                    Text("\(appModel.localInstrument.authorizedClients.count) 台")
                        .font(CicadaTypography.caption)
                        .monospacedDigit()
                        .foregroundStyle(inkSecondary)
                        .padding(.horizontal, DesignMetrics.Spacing.s3)
                        .frame(height: 26)
                        .background(recessedWell)
                        .clipShape(Capsule())
                        .overlay(Capsule().strokeBorder(hairline, lineWidth: 1))
                }

                if !appModel.localInstrument.pendingPairingRequests.isEmpty {
                    VStack(alignment: .leading, spacing: DesignMetrics.Spacing.s2) {
                        Text("待确认配对请求")
                            .font(CicadaTypography.caption)
                            .foregroundStyle(CicadaPalette.emberMid)
                        ForEach(appModel.localInstrument.pendingPairingRequests) { pending in
                            VStack(alignment: .leading, spacing: DesignMetrics.Spacing.s3) {
                                HStack(spacing: DesignMetrics.Spacing.s3) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(pending.clientName)
                                            .font(CicadaTypography.cardTitle)
                                            .foregroundStyle(inkPrimary)
                                        Text("请求控制这台 Mac")
                                            .font(CicadaTypography.caption)
                                            .foregroundStyle(inkSecondary)
                                    }
                                    Spacer()
                                    Button {
                                        appModel.localInstrument.rejectPendingPairing(requestId: pending.requestId)
                                    } label: {
                                        Text("拒绝").padding(.horizontal, DesignMetrics.Spacing.s3)
                                    }
                                    .buttonStyle(CicadaSoftPillButtonStyle(isDark: isDark, height: 30))

                                    Button {
                                        appModel.localInstrument.approvePendingPairing(requestId: pending.requestId)
                                    } label: {
                                        Text("允许控制").padding(.horizontal, DesignMetrics.Spacing.s4)
                                    }
                                    .buttonStyle(CicadaPrimaryJadeButtonStyle(isDark: isDark, height: 30))
                                }
                            }
                            .padding(DesignMetrics.Spacing.s4)
                            .background(recessedWell)
                            .clipShape(RoundedRectangle(cornerRadius: DesignMetrics.Radius.md, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: DesignMetrics.Radius.md, style: .continuous)
                                    .strokeBorder(CicadaPalette.emberMid.opacity(0.42), lineWidth: 1)
                            )
                        }
                    }
                }

                if appModel.localInstrument.authorizedClients.isEmpty {
                    VStack(spacing: DesignMetrics.Spacing.s2) {
                        Image(systemName: "iphone.radiowaves.left.and.right")
                            .font(.system(size: 24, weight: .light))
                            .foregroundStyle(inkTertiary)
                            .padding(.bottom, DesignMetrics.Spacing.s1)
                        Text("暂无设备")
                            .font(CicadaTypography.cardTitle)
                            .foregroundStyle(inkPrimary)
                        Text("打开手机端扫码或输入左侧配对码")
                            .font(CicadaTypography.body)
                            .foregroundStyle(inkSecondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(
                        RoundedRectangle(cornerRadius: DesignMetrics.Radius.md, style: .continuous)
                            .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [5, 5]))
                            .foregroundStyle(CicadaPalette.hairlineStrong(isDark: isDark))
                    )
                } else {
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(spacing: DesignMetrics.Spacing.s3) {
                            ForEach(appModel.localInstrument.authorizedClients) { client in
                                HStack(spacing: DesignMetrics.Spacing.s3) {
                                    Image(systemName: client.kind == .ios ? "iphone" : "terminal.fill")
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(CicadaPalette.jadeAccent(isDark: isDark))
                                        .frame(width: 38, height: 38)
                                        .background(CicadaPalette.jadeMid.opacity(isDark ? 0.16 : 0.10))
                                        .clipShape(RoundedRectangle(cornerRadius: DesignMetrics.Radius.sm, style: .continuous))
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(client.name)
                                            .font(CicadaTypography.cardTitle)
                                            .foregroundStyle(inkPrimary)
                                        Text(client.scopeSummary)
                                            .font(CicadaTypography.caption)
                                            .monospacedDigit()
                                            .foregroundStyle(inkSecondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Button {
                                        appModel.localInstrument.revokeClient(id: client.id)
                                    } label: {
                                        Text("移除").padding(.horizontal, DesignMetrics.Spacing.s4)
                                    }
                                    .buttonStyle(CicadaSoftPillButtonStyle(isDark: isDark, height: 32))
                                }
                                .padding(.horizontal, DesignMetrics.Spacing.s4)
                                .padding(.vertical, DesignMetrics.Spacing.s3)
                                .background(recessedWell)
                                .clipShape(RoundedRectangle(cornerRadius: DesignMetrics.Radius.md, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: DesignMetrics.Radius.md, style: .continuous)
                                        .strokeBorder(hairline, lineWidth: 1)
                                )
                            }
                        }
                    }
                    .frame(maxHeight: .infinity)
                }

                HStack(spacing: DesignMetrics.Spacing.s2) {
                    Image(systemName: "checkmark.shield.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(CicadaPalette.jadeAccent(isDark: isDark))
                    Text("同一台手机重新配对会自动替换旧授权，移除后立即失效")
                        .font(CicadaTypography.caption)
                        .foregroundStyle(inkSecondary)
                }
                .padding(.horizontal, DesignMetrics.Spacing.s4)
                .padding(.vertical, DesignMetrics.Spacing.s3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(recessedWell)
                .clipShape(RoundedRectangle(cornerRadius: DesignMetrics.Radius.sm, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: DesignMetrics.Radius.sm, style: .continuous)
                        .strokeBorder(hairline, lineWidth: 1)
                )
            }
            .padding(DesignMetrics.Spacing.s6)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .cicadaGalleryCard(isDark: isDark, cornerRadius: DesignMetrics.Radius.xl)
        }
    }

    // MARK: - Tab 3: 统一设置中心（连接 / 守护与通知 / 系统，零重复入口、零嵌套弹窗）

    private var unifiedSettingsTab: some View {
        VStack(alignment: .leading, spacing: DesignMetrics.Spacing.s4) {
            HStack(spacing: DesignMetrics.Spacing.s4) {
                CicadaGlassSegmentedControl(
                    options: UnifiedSettingsSection.allCases.map {
                        CicadaSegmentOption(value: $0, title: $0.title)
                    },
                    selection: Binding(
                        get: { settingsSection },
                        set: { next in
                            withAnimation(reduceMotion ? .easeOut(duration: 0.14) : .spring(response: 0.30, dampingFraction: 0.82)) {
                                settingsSection = next
                            }
                        }
                    ),
                    height: 34,
                    isDark: isDark
                )
                .frame(width: 288)

                Spacer()

                if let error = sentrySaveError {
                    HStack(spacing: DesignMetrics.Spacing.s2) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(CicadaPalette.crimsonAccent(isDark: isDark))
                        Text("保存失败：\(error)")
                            .font(CicadaTypography.caption)
                            .foregroundStyle(CicadaPalette.crimsonAccent(isDark: isDark))
                            .lineLimit(1)
                        Button {
                            Task { await appModel.config.retrySentrySave() }
                        } label: {
                            Text("重试").padding(.horizontal, DesignMetrics.Spacing.s3)
                        }
                        .buttonStyle(CicadaSoftPillButtonStyle(isDark: isDark, height: 26))
                    }
                } else {
                    Text(settingsSection.subtitle)
                        .font(CicadaTypography.caption)
                        .foregroundStyle(inkSecondary)
                        .lineLimit(1)
                }
            }

            Group {
                switch settingsSection {
                case .connection:
                    settingsConnectionSection
                case .protection:
                    settingsProtectionSection
                case .system:
                    settingsSystemSection
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: Settings · 连接（唯一远程地址 + 实时延迟曲线 + 同网直连）

    private var settingsConnectionSection: some View {
        HStack(spacing: DesignMetrics.Spacing.s5) {
            VStack(alignment: .leading, spacing: DesignMetrics.Spacing.s4) {
                VStack(alignment: .leading, spacing: DesignMetrics.Spacing.s1) {
                    Text("远程转发")
                        .font(CicadaTypography.sectionTitle)
                        .tracking(-0.3)
                        .foregroundStyle(inkPrimary)
                    Text("填好地址后，已配对的手机就能远程连接。留空则仅同网直连。")
                        .font(CicadaTypography.body)
                        .foregroundStyle(inkSecondary)
                }

                VStack(alignment: .leading, spacing: DesignMetrics.Spacing.s2) {
                    HStack(spacing: DesignMetrics.Spacing.s3) {
                        TextField(defaultRelayOptionURL, text: $relayURLDraft)
                            .textFieldStyle(.plain)
                            .font(CicadaTypography.code)
                            .foregroundStyle(inkPrimary)
                            .focused($relayURLFocused)
                            .onSubmit {
                                saveConnectionFromUI()
                            }
                            .padding(.horizontal, DesignMetrics.Spacing.s4)
                            .frame(height: 42)
                            .background(recessedWell)
                            .clipShape(RoundedRectangle(cornerRadius: DesignMetrics.Radius.md, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: DesignMetrics.Radius.md, style: .continuous)
                                    .strokeBorder(
                                        relayURLFocused ? CicadaPalette.jadeMid : hairline,
                                        lineWidth: relayURLFocused ? 1.5 : 1
                                    )
                            )
                            .shadow(
                                color: relayURLFocused ? CicadaPalette.jadeMid.opacity(isDark ? 0.24 : 0.14) : .clear,
                                radius: 8
                            )
                            .animation(CicadaMotion.focusGlow, value: relayURLFocused)

                        Button {
                            saveConnectionFromUI()
                        } label: {
                            HStack(spacing: 6) {
                                if isSavingConnection {
                                    ProgressView()
                                        .controlSize(.small)
                                        .tint(.white)
                                }
                                Text(isSavingConnection ? "保存中…" : "保存")
                            }
                            .padding(.horizontal, DesignMetrics.Spacing.s5)
                        }
                        .buttonStyle(CicadaPrimaryJadeButtonStyle(isDark: isDark, height: 42, cornerRadius: DesignMetrics.Radius.md))
                        .disabled(isSavingConnection)
                    }

                    if RelayURLNormalizer.normalize(relayURLDraft).lowercased() != defaultRelayOptionURL.lowercased() {
                        HStack(spacing: DesignMetrics.Spacing.s2) {
                            Text("可直接填写域名（自动补齐 https://），或")
                                .font(CicadaTypography.caption)
                                .foregroundStyle(inkTertiary)
                            Button {
                                relayURLDraft = defaultRelayOptionURL
                                saveConnectionFromUI()
                            } label: {
                                Text("使用默认地址（\(defaultRelayOptionURL.replacingOccurrences(of: "https://", with: ""))）")
                                    .font(CicadaTypography.caption)
                                    .foregroundStyle(CicadaPalette.jadeAccent(isDark: isDark))
                            }
                            .buttonStyle(.plain)
                            .disabled(isSavingConnection)
                        }
                    }

                    if let banner = connectionSaveBanner {
                        HStack(spacing: 5) {
                            Image(systemName: banner.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .font(.system(size: 11.5))
                            Text(banner.text)
                                .font(CicadaTypography.caption)
                        }
                        .foregroundStyle(banner.ok ? CicadaPalette.jadeAccent(isDark: isDark) : CicadaPalette.crimsonAccent(isDark: isDark))
                    }
                }

                // 实时连接延迟曲线内凹槽
                VStack(alignment: .leading, spacing: DesignMetrics.Spacing.s3) {
                    HStack {
                        HStack(spacing: DesignMetrics.Spacing.s2) {
                            Circle()
                                .fill(
                                    relayConnected
                                        ? CicadaPalette.jadeAccent(isDark: isDark)
                                        : (localInstrument.relayLastError != nil ? CicadaPalette.crimsonAccent(isDark: isDark) : inkTertiary)
                                )
                                .frame(width: 7, height: 7)
                                .shadow(color: relayConnected ? CicadaPalette.jadeBright.opacity(0.60) : .clear, radius: 4)
                            Text(relayStatusText)
                                .font(CicadaTypography.caption)
                                .foregroundStyle(
                                    !relayConnected && localInstrument.relayLastError != nil
                                        ? CicadaPalette.crimsonAccent(isDark: isDark)
                                        : inkSecondary
                                )
                                .lineLimit(2)
                        }
                        Spacer()
                        Text(relayLatencyLabel)
                            .font(CicadaTypography.caption)
                            .monospacedDigit()
                            .foregroundStyle(relayConnected ? CicadaPalette.jadeAccent(isDark: isDark) : inkSecondary)
                    }

                    RelaySparklineView(
                        samples: localInstrument.rttHistory,
                        isConnected: relayConnected,
                        isDark: isDark
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .padding(DesignMetrics.Spacing.s5)
                .background(recessedWell)
                .clipShape(RoundedRectangle(cornerRadius: DesignMetrics.Radius.md, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: DesignMetrics.Radius.md, style: .continuous)
                        .strokeBorder(hairline, lineWidth: 1)
                )
            }
            .padding(DesignMetrics.Spacing.s6)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .cicadaGalleryCard(isDark: isDark, cornerRadius: DesignMetrics.Radius.xl)

            // 右列：同网直连卡片
            VStack(alignment: .leading, spacing: DesignMetrics.Spacing.s4) {
                VStack(alignment: .leading, spacing: DesignMetrics.Spacing.s1) {
                    Text("同网直连")
                        .font(CicadaTypography.sectionTitle)
                        .tracking(-0.3)
                        .foregroundStyle(inkPrimary)
                    Text("同一 Wi-Fi 下优先低延迟直连")
                        .font(CicadaTypography.body)
                        .foregroundStyle(inkSecondary)
                }

                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Image(systemName: "wifi")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(appModel.localInstrument.bonjourEnabled ? CicadaPalette.jadeAccent(isDark: isDark) : inkSecondary)
                            .frame(width: 38, height: 38)
                            .background(
                                appModel.localInstrument.bonjourEnabled
                                    ? CicadaPalette.jadeMid.opacity(isDark ? 0.20 : 0.12)
                                    : elevatedCard
                            )
                            .clipShape(RoundedRectangle(cornerRadius: DesignMetrics.Radius.sm, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: DesignMetrics.Radius.sm, style: .continuous)
                                    .strokeBorder(
                                        appModel.localInstrument.bonjourEnabled ? CicadaPalette.jadeMid.opacity(0.24) : hairline,
                                        lineWidth: 0.8
                                    )
                            )
                        Spacer()
                        CicadaFluidToggle(
                            isOn: Binding(
                                get: { localInstrument.bonjourEnabled },
                                set: { newValue in
                                    localInstrument.bonjourEnabled = newValue
                                    localInstrument.persistLocalPolicyInBackground()
                                }
                            ),
                            isDark: isDark,
                            width: 52,
                            height: 28
                        )
                    }

                    Spacer()

                    BonjourSonarRingView(enabled: localInstrument.bonjourEnabled, isDark: isDark)
                        .frame(height: 132)
                        .frame(maxWidth: .infinity)

                    Spacer()

                    VStack(alignment: .leading, spacing: DesignMetrics.Spacing.s1) {
                        Text("局域网自动发现")
                            .font(CicadaTypography.cardTitle)
                            .foregroundStyle(inkPrimary)
                        Text(appModel.localInstrument.bonjourEnabled ? "同一网络下已配对手机可直接连接" : "开启后同一网络下手机可快速直连")
                            .font(CicadaTypography.caption)
                            .foregroundStyle(inkSecondary)
                            .lineSpacing(2)
                    }
                }
                .padding(DesignMetrics.Spacing.s5)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(recessedWell)
                .clipShape(RoundedRectangle(cornerRadius: DesignMetrics.Radius.md, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: DesignMetrics.Radius.md, style: .continuous)
                        .strokeBorder(
                            appModel.localInstrument.bonjourEnabled ? CicadaPalette.jadeMid.opacity(isDark ? 0.28 : 0.22) : hairline,
                            lineWidth: 1
                        )
                )
            }
            .padding(DesignMetrics.Spacing.s6)
            .frame(width: 292)
            .frame(maxHeight: .infinity)
            .cicadaGalleryCard(isDark: isDark, cornerRadius: DesignMetrics.Radius.xl)
        }
    }

    // MARK: Settings · 守护与通知（唯一手机通知配置 + 触发条件 + 异常抓拍）

    private var settingsProtectionSection: some View {
        HStack(alignment: .top, spacing: DesignMetrics.Spacing.s5) {
            // 左列：手机通知（渐进展开 Bark 地址） + 离席触发与警报（支持小窗口下垂直滚动防裁切）
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: DesignMetrics.Spacing.s4) {
                // Card 1: 手机通知（Bark，开启后才展开地址栏与测试按钮）
                VStack(alignment: .leading, spacing: DesignMetrics.Spacing.s3) {
                    HStack(spacing: DesignMetrics.Spacing.s3) {
                        Image(systemName: config.sentry.sentryAlarmsNotificationType == .bark ? "bell.badge.fill" : "bell")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(
                                config.sentry.sentryAlarmsNotificationType == .bark
                                    ? CicadaPalette.jadeAccent(isDark: isDark)
                                    : inkSecondary
                            )
                            .frame(width: 34, height: 34)
                            .background(
                                config.sentry.sentryAlarmsNotificationType == .bark
                                    ? CicadaPalette.jadeMid.opacity(isDark ? 0.20 : 0.12)
                                    : recessedWell
                            )
                            .clipShape(RoundedRectangle(cornerRadius: DesignMetrics.Radius.sm, style: .continuous))

                        VStack(alignment: .leading, spacing: 2) {
                            Text("手机通知")
                                .font(CicadaTypography.cardTitle)
                                .foregroundStyle(inkPrimary)
                            Text("锁屏后出现异常，通过 Bark 推送到手机")
                                .font(CicadaTypography.caption)
                                .foregroundStyle(inkSecondary)
                        }

                        Spacer()

                        CicadaFluidToggle(isOn: barkEnabledBinding, isDark: isDark, width: 50, height: 27)
                    }

                    if config.sentry.sentryAlarmsNotificationType == .bark {
                        HStack(spacing: DesignMetrics.Spacing.s2) {
                            TextField("https://api.day.app/your_device_key/", text: $config.sentry.sentryNotificationConfigBark.endpoint)
                                .textFieldStyle(.plain)
                                .font(CicadaTypography.code)
                                .foregroundStyle(inkPrimary)
                                .focused($barkURLFocused)
                                .padding(.horizontal, DesignMetrics.Spacing.s3)
                                .frame(height: 38)
                                .background(recessedWell)
                                .clipShape(RoundedRectangle(cornerRadius: DesignMetrics.Radius.sm, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: DesignMetrics.Radius.sm, style: .continuous)
                                        .strokeBorder(barkURLFocused ? CicadaPalette.jadeMid : hairline, lineWidth: barkURLFocused ? 1.5 : 1)
                                )
                                .animation(CicadaMotion.focusGlow, value: barkURLFocused)

                            Button {
                                sendTestBarkPush()
                            } label: {
                                HStack(spacing: 5) {
                                    if isTestingBarkPush {
                                        ProgressView()
                                            .controlSize(.small)
                                            .tint(.white)
                                    } else {
                                        Image(systemName: "paperplane.fill")
                                            .font(.system(size: 11, weight: .semibold))
                                    }
                                    Text(isTestingBarkPush ? "发送中" : "测试推送")
                                }
                                .padding(.horizontal, DesignMetrics.Spacing.s3)
                            }
                            .buttonStyle(CicadaPrimaryJadeButtonStyle(isDark: isDark, height: 38, cornerRadius: DesignMetrics.Radius.sm))
                            .disabled(isTestingBarkPush)
                        }
                        .transition(.opacity.combined(with: .move(edge: .top)))

                        if let feedback = barkTestFeedback {
                            HStack(spacing: 5) {
                                Image(systemName: feedback.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                    .font(.system(size: 11.5))
                                Text(feedback.text)
                                    .font(CicadaTypography.caption)
                            }
                            .foregroundStyle(feedback.ok ? CicadaPalette.jadeAccent(isDark: isDark) : CicadaPalette.crimsonAccent(isDark: isDark))
                        }
                    }
                }
                .padding(DesignMetrics.Spacing.s5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .cicadaGalleryCard(isDark: isDark, cornerRadius: DesignMetrics.Radius.xl)

                // Card 2: 离席触发条件与本机警报音
                VStack(alignment: .leading, spacing: 0) {
                    Text("离席触发与警报")
                        .font(CicadaTypography.cardTitle)
                        .foregroundStyle(inkPrimary)
                        .padding(.bottom, DesignMetrics.Spacing.s3)

                    if !hardware.isDesktop {
                        compactToggleRow(
                            title: "合盖报警",
                            subtitle: "锁屏后电脑被合上时立即提醒",
                            isOn: $config.sentry.sentryTriggersLidEnabled
                        )
                        Rectangle().fill(hairline).frame(height: 1)
                    }
                    compactToggleRow(
                        title: "断电报警",
                        subtitle: "锁屏后电源被拔掉时立即提醒",
                        isOn: $config.sentry.sentryTriggersPowerEnabled
                    )
                    Rectangle().fill(hairline).frame(height: 1)
                    compactToggleRow(
                        title: "断网报警",
                        subtitle: "锁屏后网络断开时记录并提醒",
                        isOn: $config.sentry.sentryTriggersInternetEnabled
                    )
                    Rectangle().fill(hairline).frame(height: 1)
                    compactToggleRow(
                        title: "警报音效",
                        subtitle: "检测到异常时自动外放警示音",
                        isOn: $config.sentry.sentryAlarmsSoundsEnabled
                    )
                }
                .padding(DesignMetrics.Spacing.s5)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .cicadaGalleryCard(isDark: isDark, cornerRadius: DesignMetrics.Radius.xl)
                }
                .padding(.bottom, DesignMetrics.Spacing.s2)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // 右列：异常抓拍（相机授权与选择）
            VStack(alignment: .leading, spacing: DesignMetrics.Spacing.s4) {
                HStack(spacing: DesignMetrics.Spacing.s3) {
                    Image(systemName: config.sentry.sentryRecordingEnabled ? "camera.fill" : "camera")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(
                            config.sentry.sentryRecordingEnabled
                                ? CicadaPalette.jadeAccent(isDark: isDark)
                                : inkSecondary
                        )
                        .frame(width: 34, height: 34)
                        .background(
                            config.sentry.sentryRecordingEnabled
                                ? CicadaPalette.jadeMid.opacity(isDark ? 0.20 : 0.12)
                                : recessedWell
                        )
                        .clipShape(RoundedRectangle(cornerRadius: DesignMetrics.Radius.sm, style: .continuous))

                    VStack(alignment: .leading, spacing: 2) {
                        Text("异常抓拍")
                            .font(CicadaTypography.cardTitle)
                            .foregroundStyle(inkPrimary)
                        Text("异常时录制现场画面")
                            .font(CicadaTypography.caption)
                            .foregroundStyle(inkSecondary)
                    }

                    Spacer()

                    CicadaFluidToggle(isOn: recordingEnabledBinding, isDark: isDark, width: 50, height: 27)
                }

                cameraStatusWell
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(CicadaPalette.jadeAccent(isDark: isDark))
                    Text("所有修改自动保存，录像仅存于本机")
                        .font(CicadaTypography.caption)
                        .foregroundStyle(inkSecondary)
                }
            }
            .padding(DesignMetrics.Spacing.s5)
            .frame(width: 318)
            .frame(maxHeight: .infinity)
            .cicadaGalleryCard(isDark: isDark, cornerRadius: DesignMetrics.Radius.xl)
        }
        .onAppear {
            refreshCameraStateAsync()
        }
        .onDisappear {
            cameraRefreshTask?.cancel()
            cameraRefreshTask = nil
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                refreshCameraStateAsync()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: CameraDeviceNotifications.wasConnected)) { _ in
            refreshCameraStateAsync()
        }
        .onReceive(NotificationCenter.default.publisher(for: CameraDeviceNotifications.wasDisconnected)) { _ in
            refreshCameraStateAsync()
        }
    }

    @ViewBuilder
    private var cameraStatusWell: some View {
        VStack(spacing: DesignMetrics.Spacing.s3) {
            if isRequestingCameraPermission {
                ProgressView()
                    .controlSize(.regular)
                Text("等待系统相机授权")
                    .font(CicadaTypography.bodyStrong)
                    .foregroundStyle(inkPrimary)
                Text("请在系统弹窗中点击「允许」")
                    .font(CicadaTypography.caption)
                    .foregroundStyle(inkSecondary)
            } else {
                switch cameraAuthStatus ?? .notDetermined {
                case .authorized:
                    Image(systemName: "video.badge.checkmark")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(CicadaPalette.jadeAccent(isDark: isDark))
                    Text("相机已就绪")
                        .font(CicadaTypography.bodyStrong)
                        .foregroundStyle(inkPrimary)
                    Text("锁屏检测到异常时自动录制，可在「设置 → 系统」打开录像目录")
                        .font(CicadaTypography.caption)
                        .foregroundStyle(inkSecondary)
                        .multilineTextAlignment(.center)
                        .lineSpacing(3)
                        .padding(.horizontal, DesignMetrics.Spacing.s3)

                    if availableCameras.count > 1 {
                        Picker("", selection: $config.sentry.sentryRecordingDevice) {
                            Text("默认相机").tag(String?.none)
                            ForEach(availableCameras) { cam in
                                Text(cam.name).tag(Optional(cam.id))
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 200)
                        .padding(.top, DesignMetrics.Spacing.s1)
                    }
                case .notDetermined:
                    Image(systemName: "camera.viewfinder")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(inkSecondary)
                    Text("需要相机权限")
                        .font(CicadaTypography.bodyStrong)
                        .foregroundStyle(inkPrimary)
                    Text("授权后才会在触发报警时自动抓拍")
                        .font(CicadaTypography.caption)
                        .foregroundStyle(inkSecondary)
                        .multilineTextAlignment(.center)
                    if requestCameraPermission != nil {
                        Button {
                            requestCameraAccess()
                        } label: {
                            Text("开启相机权限").padding(.horizontal, DesignMetrics.Spacing.s4)
                        }
                        .buttonStyle(CicadaPrimaryJadeButtonStyle(isDark: isDark, height: 34))
                        .padding(.top, DesignMetrics.Spacing.s1)
                    }
                case .denied, .restricted:
                    Image(systemName: "video.slash")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(CicadaPalette.amberAccent(isDark: isDark))
                    Text("未授予相机权限")
                        .font(CicadaTypography.bodyStrong)
                        .foregroundStyle(inkPrimary)
                    Text("请在系统设置 → 隐私与安全性 → 相机中允许 Cicada")
                        .font(CicadaTypography.caption)
                        .foregroundStyle(inkSecondary)
                        .multilineTextAlignment(.center)
                        .lineSpacing(3)
                        .padding(.horizontal, DesignMetrics.Spacing.s3)
                    Button {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") {
                            NSWorkspace.shared.open(url)
                        }
                    } label: {
                        Text("前往系统设置").padding(.horizontal, DesignMetrics.Spacing.s4)
                    }
                    .buttonStyle(CicadaSoftPillButtonStyle(isDark: isDark, height: 34))
                    .padding(.top, DesignMetrics.Spacing.s1)
                }
            }
        }
        .padding(DesignMetrics.Spacing.s4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(recessedWell)
        .clipShape(RoundedRectangle(cornerRadius: DesignMetrics.Radius.md, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DesignMetrics.Radius.md, style: .continuous)
                .strokeBorder(hairline, lineWidth: 1)
        )
    }

    // MARK: Settings · 系统（通用、唯一权限引导入口、本地文件、后台服务与自检）

    private var settingsSystemSection: some View {
        HStack(alignment: .top, spacing: DesignMetrics.Spacing.s5) {
            // 左列：通用与引导 + 本地文件
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: DesignMetrics.Spacing.s4) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("通用")
                        .font(CicadaTypography.cardTitle)
                        .foregroundStyle(inkPrimary)
                        .padding(.bottom, DesignMetrics.Spacing.s2)

                    HStack(spacing: DesignMetrics.Spacing.s3) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("开机启动")
                                .font(CicadaTypography.bodyStrong)
                                .foregroundStyle(inkPrimary)
                            Text("登录电脑时自动运行应用与服务")
                                .font(CicadaTypography.caption)
                                .foregroundStyle(inkSecondary)
                        }
                        Spacer()
                        launchAtLoginToggle.makeView()
                    }
                    .padding(.vertical, 9)

                    Rectangle().fill(hairline).frame(height: 1)

                    HStack(spacing: DesignMetrics.Spacing.s3) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("菜单栏图标")
                                .font(CicadaTypography.bodyStrong)
                                .foregroundStyle(inkPrimary)
                            Text("关闭后隐藏顶部眼睛图标，可从程序坞打开")
                                .font(CicadaTypography.caption)
                                .foregroundStyle(inkSecondary)
                        }
                        Spacer()
                        if let menuBarIconStore {
                            UnifiedMenuBarIconToggle(store: menuBarIconStore, isDark: isDark)
                        } else {
                            CicadaFluidToggle(isOn: $fallbackShowMenuBarIcon, isDark: isDark, width: 46, height: 25)
                        }
                    }
                    .padding(.vertical, 9)

                    Rectangle().fill(hairline).frame(height: 1)

                    HStack(spacing: DesignMetrics.Spacing.s3) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("界面语言")
                                .font(CicadaTypography.bodyStrong)
                                .foregroundStyle(inkPrimary)
                            Text("切换应用显示语言")
                                .font(CicadaTypography.caption)
                                .foregroundStyle(inkSecondary)
                        }
                        Spacer()
                        if let languageStore {
                            UnifiedLanguagePicker(store: languageStore)
                        } else {
                            Picker("", selection: $fallbackInterfaceLanguage) {
                                Text(String(localized: "跟随系统", bundle: .module)).tag("auto")
                                Text(String(localized: "简体中文", bundle: .module)).tag("zh-Hans")
                                Text("English").tag("en")
                            }
                            .labelsHidden()
                            .frame(width: 128)
                        }
                    }
                    .padding(.vertical, 9)

                    if let appUpdateStore {
                        Rectangle().fill(hairline).frame(height: 1)

                        UnifiedAppUpdateRow(
                            store: appUpdateStore,
                            isDark: isDark,
                            inkPrimary: inkPrimary,
                            inkSecondary: inkSecondary
                        )
                        .padding(.vertical, 9)
                    }

                    if let openSetupGuide {
                        Rectangle().fill(hairline).frame(height: 1)

                        HStack(spacing: DesignMetrics.Spacing.s3) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("权限与初始引导")
                                    .font(CicadaTypography.bodyStrong)
                                    .foregroundStyle(inkPrimary)
                                Text("检查后台服务、定位光影与相机授权")
                                    .font(CicadaTypography.caption)
                                    .foregroundStyle(inkSecondary)
                            }
                            Spacer()
                            Button {
                                openSetupGuide()
                            } label: {
                                Text("打开引导").padding(.horizontal, DesignMetrics.Spacing.s3)
                            }
                            .buttonStyle(CicadaSoftPillButtonStyle(isDark: isDark, height: 30))
                        }
                        .padding(.top, 9)
                    }
                }
                .padding(DesignMetrics.Spacing.s5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .cicadaGalleryCard(isDark: isDark, cornerRadius: DesignMetrics.Radius.xl)

                // 本地文件快捷入口（紧凑 2×2 横排瓷槽，零溢出）
                VStack(alignment: .leading, spacing: DesignMetrics.Spacing.s3) {
                    Text("本地文件")
                        .font(CicadaTypography.cardTitle)
                        .foregroundStyle(inkPrimary)

                    let columns = [
                        GridItem(.flexible(), spacing: DesignMetrics.Spacing.s3),
                        GridItem(.flexible(), spacing: DesignMetrics.Spacing.s3),
                    ]
                    LazyVGrid(columns: columns, spacing: DesignMetrics.Spacing.s3) {
                        ForEach(folderActions) { action in
                            Button {
                                CicadaHaptics.tap()
                                action.action()
                            } label: {
                                HStack(spacing: DesignMetrics.Spacing.s2) {
                                    Image(systemName: action.systemImage)
                                        .font(.system(size: 13.5, weight: .semibold))
                                        .foregroundStyle(CicadaPalette.jadeAccent(isDark: isDark))
                                        .frame(width: 28, height: 28)
                                        .background(elevatedCard)
                                        .clipShape(RoundedRectangle(cornerRadius: DesignMetrics.Radius.xs, style: .continuous))
                                    Text(action.label)
                                        .font(CicadaTypography.caption)
                                        .foregroundStyle(inkPrimary)
                                        .lineLimit(1)
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, DesignMetrics.Spacing.s3)
                                .frame(height: 44)
                                .background(recessedWell)
                                .clipShape(RoundedRectangle(cornerRadius: DesignMetrics.Radius.md, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: DesignMetrics.Radius.md, style: .continuous)
                                        .strokeBorder(hairline, lineWidth: 1)
                                )
                            }
                            .buttonStyle(CicadaTactileButtonStyle(pressedScale: 0.97, hoverScale: 1.015, hapticEnabled: false))
                        }
                    }
                }
                .padding(DesignMetrics.Spacing.s5)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .cicadaGalleryCard(isDark: isDark, cornerRadius: DesignMetrics.Radius.xl)
                }
                .padding(.bottom, DesignMetrics.Spacing.s2)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // 右列：后台与唤醒服务 + 状态检查
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: DesignMetrics.Spacing.s4) {
                VStack(alignment: .leading, spacing: DesignMetrics.Spacing.s3) {
                    Text("后台服务")
                        .font(CicadaTypography.cardTitle)
                        .foregroundStyle(inkPrimary)

                    // cicada-agent 行
                    HStack(spacing: DesignMetrics.Spacing.s3) {
                        Circle()
                            .fill(
                                appModel.localInstrument.isLocalDaemonReady
                                    ? CicadaPalette.jadeAccent(isDark: isDark)
                                    : CicadaPalette.amberAccent(isDark: isDark)
                            )
                            .frame(width: 7, height: 7)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("控制守护服务")
                                .font(CicadaTypography.bodyStrong)
                                .foregroundStyle(inkPrimary)
                            Text(appModel.localInstrument.isLocalDaemonReady ? "随主程序自动运行，可响应本机与手机控制" : "暂未运行")
                                .font(CicadaTypography.caption)
                                .foregroundStyle(inkSecondary)
                        }
                        Spacer()
                        if !appModel.localInstrument.isLocalDaemonReady {
                            Button {
                                startDaemonService()
                            } label: {
                                Text("开启").padding(.horizontal, DesignMetrics.Spacing.s3)
                            }
                            .buttonStyle(CicadaPrimaryJadeButtonStyle(isDark: isDark, height: 28))
                        }
                    }
                    .padding(.horizontal, DesignMetrics.Spacing.s3)
                    .padding(.vertical, DesignMetrics.Spacing.s3)
                    .background(recessedWell)
                    .clipShape(RoundedRectangle(cornerRadius: DesignMetrics.Radius.md, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: DesignMetrics.Radius.md, style: .continuous)
                            .strokeBorder(hairline, lineWidth: 1)
                    )

                    // SleepHold 状态指标与一键修复（仅笔记本需要合盖防休眠守护，台式机隐藏）
                    if !hardware.isDesktop {
                        if !appModel.sleepHold.cells.isEmpty {
                            SleepHoldCells(model: appModel.sleepHold)
                        }

                        if let diag = appModel.sleepHold.diagnostic {
                            DiagnosticStrip(diag: diag)
                        }

                        if let recoveryAction = appModel.sleepHold.recoveryAction {
                            HStack(spacing: DesignMetrics.Spacing.s3) {
                                Text(recoveryAction == .install ? "合盖唤醒服务未开启" : "合盖唤醒服务暂未响应")
                                    .font(CicadaTypography.caption)
                                    .foregroundStyle(inkSecondary)
                                Spacer()
                                if let launchSleepHoldInstaller {
                                    Button {
                                        Task {
                                            let outcome = await Task.detached(priority: .userInitiated) {
                                                launchSleepHoldInstaller()
                                            }.value
                                            switch outcome {
                                            case .enabled:
                                                await appModel.sleepHold.refresh()
                                                appModel.localInstrument.toastMessage = "已开启唤醒服务"
                                            case .requiresApproval:
                                                appModel.localInstrument.toastMessage = "请在系统设置「登录项与扩展」中允许后台运行"
                                            case .failed:
                                                openSetupGuide?()
                                            }
                                        }
                                    } label: {
                                        Text("一键开启").padding(.horizontal, DesignMetrics.Spacing.s3)
                                    }
                                    .buttonStyle(CicadaPrimaryJadeButtonStyle(isDark: isDark, height: 30))
                                } else if let copyTextToPasteboard {
                                    Button {
                                        copyTextToPasteboard(sleepHoldInstallCommand)
                                        appModel.localInstrument.toastMessage = "已复制安装命令"
                                    } label: {
                                        Text("复制命令").padding(.horizontal, DesignMetrics.Spacing.s3)
                                    }
                                    .buttonStyle(CicadaSoftPillButtonStyle(isDark: isDark, height: 30))
                                }
                            }
                        }
                    }
                }
                .padding(DesignMetrics.Spacing.s5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .cicadaGalleryCard(isDark: isDark, cornerRadius: DesignMetrics.Radius.xl)

                // 状态检查卡片
                VStack(alignment: .leading, spacing: DesignMetrics.Spacing.s3) {
                    HStack {
                        Text("状态自检")
                            .font(CicadaTypography.cardTitle)
                            .foregroundStyle(inkPrimary)
                        Spacer()
                        Button {
                            if let runStartupChecks {
                                runStartupChecks()
                            } else {
                                Task { await appModel.refreshAll() }
                            }
                        } label: {
                            Text("立即检查").padding(.horizontal, DesignMetrics.Spacing.s3)
                        }
                        .buttonStyle(CicadaSoftPillButtonStyle(isDark: isDark, height: 30))
                    }

                    if let diag = appModel.startupDiagnostic {
                        DiagnosticStrip(diag: diag)
                    } else {
                        HStack(spacing: DesignMetrics.Spacing.s2) {
                            Circle()
                                .fill(CicadaPalette.jadeAccent(isDark: isDark))
                                .frame(width: 6, height: 6)
                            Text("本机传感器、电源与网络检查正常")
                                .font(CicadaTypography.caption)
                                .foregroundStyle(inkSecondary)
                        }
                        .padding(.horizontal, DesignMetrics.Spacing.s3)
                        .padding(.vertical, DesignMetrics.Spacing.s3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(recessedWell)
                        .clipShape(RoundedRectangle(cornerRadius: DesignMetrics.Radius.md, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: DesignMetrics.Radius.md, style: .continuous)
                                .strokeBorder(hairline, lineWidth: 1)
                        )
                    }
                }
                .padding(DesignMetrics.Spacing.s5)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .cicadaGalleryCard(isDark: isDark, cornerRadius: DesignMetrics.Radius.xl)
                }
                .padding(.bottom, DesignMetrics.Spacing.s2)
            }
            .frame(width: 356)
            .frame(maxHeight: .infinity)
        }
    }

    // MARK: - Helpers

    private func consumePendingSettingsTab() {
        guard let pending = router.pendingSettingsTab else { return }
        switch pending {
        case .connection:
            settingsSection = .connection
        case .protection, .alerts, .recording:
            settingsSection = .protection
        }
        router.selection = .settings
        router.pendingSettingsTab = nil
    }

    private func compactToggleRow(title: String, subtitle: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: DesignMetrics.Spacing.s3) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(CicadaTypography.bodyStrong)
                    .foregroundStyle(inkPrimary)
                Text(subtitle)
                    .font(CicadaTypography.caption)
                    .foregroundStyle(inkSecondary)
            }
            Spacer()
            CicadaFluidToggle(isOn: isOn, isDark: isDark, width: 48, height: 26)
        }
        .padding(.vertical, 10)
    }

    private func startDaemonService() {
        guard let installer = launchDaemonInstaller else {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(daemonInstallCommand, forType: .string)
            copiedDaemonCmd = true
            appModel.localInstrument.toastMessage = "已复制备用启动命令，可在终端执行"
            return
        }
        appModel.localInstrument.toastMessage = "正在启动控制服务…"
        Task {
            let outcome = await Task.detached(priority: .userInitiated) {
                installer()
            }.value
            switch outcome {
            case .enabled:
                appModel.localInstrument.toastMessage = "控制服务已启动，正在同步状态…"
                await appModel.localInstrument.refreshFromHostAsync(deviceId: appModel.config.draft.deviceId)
            case .requiresApproval:
                appModel.localInstrument.toastMessage = "请在系统设置「登录项与扩展」中允许后台运行"
            case let .failed(reason):
                appModel.localInstrument.toastMessage = "控制服务启动失败：\(reason)"
            }
        }
    }

    private func sendTestBarkPush() {
        let raw = config.sentry.sentryNotificationConfigBark.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: raw), let host = url.host, !host.isEmpty else {
            barkTestFeedback = (false, "请输入有效的推送地址")
            return
        }
        if config.sentry.sentryAlarmsNotificationType != .bark {
            config.sentry.sentryAlarmsNotificationType = .bark
        }
        barkTestTask?.cancel()
        isTestingBarkPush = true
        barkTestFeedback = nil
        let displayName = hardware.displayName
        barkTestTask = Task {
            do {
                let client = BarkClient(endpoint: url)
                try await client.push(
                    title: "通知测试",
                    body: "\(displayName) 异常通知已连接",
                    level: "active"
                )
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    isTestingBarkPush = false
                    barkTestTask = nil
                    barkTestFeedback = (true, "已发送测试通知，请查看手机")
                    CicadaHaptics.confirm()
                    localInstrument.toastMessage = "测试通知已发送"
                }
            } catch {
                guard !Task.isCancelled else {
                    await MainActor.run {
                        isTestingBarkPush = false
                        barkTestTask = nil
                    }
                    return
                }
                await MainActor.run {
                    isTestingBarkPush = false
                    barkTestTask = nil
                    barkTestFeedback = (false, "发送未成功，请检查地址")
                }
            }
        }
    }

    private func refreshCameraStateAsync() {
        cameraRefreshTask?.cancel()
        let authBox = UncheckedSendableBox(value: cameraAuthorizationStatus)
        let optionsBox = UncheckedSendableBox(value: cameraOptions)
        cameraRefreshTask = Task { @MainActor in
            let (nextAuth, nextCameras) = await Task.detached(priority: .utility) {
                (authBox.value(), optionsBox.value())
            }.value
            guard !Task.isCancelled else { return }
            if cameraAuthStatus != nextAuth { cameraAuthStatus = nextAuth }
            if availableCameras != nextCameras { availableCameras = nextCameras }
            cameraRefreshTask = nil
        }
    }

    private func requestCameraAccess() {
        guard let requestCameraPermission else { return }
        isRequestingCameraPermission = true
        let optionsBox = UncheckedSendableBox(value: cameraOptions)
        Task { @MainActor in
            let nextAuth = await requestCameraPermission()
            let nextCameras = await Task.detached(priority: .utility) {
                optionsBox.value()
            }.value
            if cameraAuthStatus != nextAuth { cameraAuthStatus = nextAuth }
            if availableCameras != nextCameras { availableCameras = nextCameras }
            isRequestingCameraPermission = false
        }
    }

    private var relayConnected: Bool {
        appModel.localInstrument.isRelayConnected
    }

    private var relayStatusText: String {
        if relayConnected { return "远程通道正常，随时可连" }
        if let error = localInstrument.relayLastError { return error }
        switch localInstrument.daemonConnectionState {
        case "waiting_for_pairing": return "手机配对后将自动连接远程服务"
        case "connecting": return "正在连接远程服务…"
        case "reconnect_wait": return "正在等待重新连接"
        default: return "未连接远程服务（仅使用同网直连）"
        }
    }

    private var headerStatusDotColor: Color {
        if !appModel.localInstrument.isLocalDaemonReady {
            return CicadaPalette.amberAccent(isDark: isDark)
        }
        return CicadaPalette.jadeAccent(isDark: isDark)
    }

    private var headerStatusBadgeText: String {
        if !appModel.localInstrument.isLocalDaemonReady {
            return "点击开启服务"
        }
        if relayConnected {
            if let rtt = appModel.localInstrument.relayRttMs {
                return "远程已连 · \(rtt)ms"
            }
            return "远程已连"
        }
        return appModel.localInstrument.isLocalNetworkReady ? "同网就绪" : "本机就绪"
    }

    private var relayLatencyLabel: String {
        if let rtt = appModel.localInstrument.relayRttMs, relayConnected {
            return "延迟 \(rtt)ms"
        }
        return relayConnected ? "已连接" : "未连接"
    }

    private var isSleepGuardActive: Bool {
        appModel.isSleepGuardEnabled
    }

    private var isTimedWakeOnly: Bool {
        localInstrument.activeLeaseRemainingSeconds > 0 && !isSleepGuardActive
    }

    private var sleepGuardSubtitle: String {
        if sleepGuardRequest != nil || appModel.localInstrument.isTogglingLidSleepPrevention {
            return "切换中…"
        }
        if isTimedWakeOnly {
            return hardware.isDesktop ? "定时运行中" : "合盖仍会休眠"
        }
        if isSleepGuardActive {
            return localInstrument.activeLeaseRemainingSeconds > 0 ? "定时运行中" : "持续开启"
        }
        if sentinels.state != .idle && (appModel.isSleepHoldActive || (hardware.isDesktop && localInstrument.nativePowerAssertionActive)) {
            return "离席守护中"
        }
        if !hardware.isDesktop && !appModel.isSleepHoldReady {
            return "点击开启"
        }
        return "跟随系统"
    }

    private func heroHeading(awayMode: AwayProtectionMode) -> some View {
        Text(heroTitle(awayMode: awayMode))
            .font(CicadaTypography.heroTitle)
            .tracking(-0.5)
            .foregroundStyle(inkPrimary)
    }

    private func heroTitle(awayMode: AwayProtectionMode) -> String {
        switch awayMode {
        case .awake:
            if displayedIsInfinite {
                return hardware.isDesktop ? "无限防休眠" : "无限防合盖"
            }
            return (isSleepGuardActive || localInstrument.activeLeaseRemainingSeconds > 0) ? "保持常亮" : "待命就绪"
        case .privacyShield: return privacyShield.activeTheme.displayName
        case .systemLock: return sentinels.state == .warning ? "异常告警中" : "已经锁屏"
        }
    }

    private func heroSubtitle(awayMode: AwayProtectionMode) -> String {
        let hostName = localHostName ?? hardware.displayName
        if isPushingInfiniteGate {
            return "继续向右拉过刻度门，进入 ∞ 无限\(hardware.isDesktop ? "防休眠" : "防合盖") →"
        }
        switch awayMode {
        case .awake:
            if displayedIsInfinite {
                return "\(hostName) · 持续保持唤醒 · 无时长限制"
            }
            if localInstrument.activeLeaseRemainingSeconds > 0 {
                return "\(hostName) · 定时保持唤醒"
            }
            if isSleepGuardActive {
                return "\(hostName) · \(hardware.sleepTileActiveSubtitle)"
            }
            return "\(hostName) · 拖动滑块定时，或点 ∞ 开启无限唤醒"
        case .privacyShield: return "\(hostName) · \(privacyShield.inputMode.statusText)"
        case .systemLock:
            switch sentinels.state {
            case .warning: return "\(hostName) · 检测到异常"
            case .running: return "\(hostName) · 离席守护已开启"
            case .idle: return "\(hostName) · 系统已锁屏"
            }
        }
    }
}

// MARK: - Subcomponents

private struct UnifiedLanguagePicker: View {
    @ObservedObject var store: InterfaceLanguageStore

    var body: some View {
        Picker("", selection: $store.interfaceLanguage) {
            Text(String(localized: "跟随系统", bundle: .module)).tag("auto")
            Text(String(localized: "简体中文", bundle: .module)).tag("zh-Hans")
            Text("English").tag("en")
        }
        .labelsHidden()
        .frame(width: 128)
    }
}

private struct UnifiedMenuBarIconToggle: View {
    @ObservedObject var store: MenuBarIconStore
    let isDark: Bool

    var body: some View {
        CicadaFluidToggle(isOn: $store.isVisible, isDark: isDark, width: 46, height: 25)
    }
}

private struct UnifiedAppUpdateRow: View {
    @ObservedObject var store: AppUpdateStore
    let isDark: Bool
    let inkPrimary: Color
    let inkSecondary: Color

    var body: some View {
        HStack(spacing: DesignMetrics.Spacing.s3) {
            VStack(alignment: .leading, spacing: 2) {
                Text("软件更新")
                    .font(CicadaTypography.bodyStrong)
                    .foregroundStyle(inkPrimary)
                Text(store.currentVersion.isEmpty ? "通过 AOTA 自动检查新版本" : "当前版本 \(store.currentVersion)")
                    .font(CicadaTypography.caption)
                    .foregroundStyle(inkSecondary)
            }
            Spacer()
            Button {
                store.checkForUpdates()
            } label: {
                Text("检查更新").padding(.horizontal, DesignMetrics.Spacing.s3)
            }
            .buttonStyle(CicadaSoftPillButtonStyle(isDark: isDark, height: 30))
            .disabled(!store.canCheckForUpdates)
        }
    }
}

private struct MicroBentoTile: View {
    let title: String
    let value: String
    let systemImage: String
    var activeSystemImage: String? = nil
    let isOn: Bool
    let isDark: Bool
    var isBusy: Bool = false
    let onChange: (Bool) -> Void

    @State private var isHovered = false

    var body: some View {
        let iconName = isOn ? (activeSystemImage ?? systemImage) : systemImage

        Button {
            guard !isBusy else { return }
            CicadaHaptics.tick()
            onChange(!isOn)
        } label: {
            VStack(alignment: .leading) {
                HStack(alignment: .center) {
                    Image(systemName: iconName)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(isOn ? CicadaPalette.jadeAccent(isDark: isDark) : CicadaPalette.inkSecondary(isDark: isDark))
                        .frame(width: 38, height: 38)
                        .background(
                            isOn
                                ? CicadaPalette.jadeMid.opacity(isDark ? 0.20 : 0.12)
                                : CicadaPalette.recessedWell(isDark: isDark)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: DesignMetrics.Radius.sm, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: DesignMetrics.Radius.sm, style: .continuous)
                                .strokeBorder(
                                    isOn ? CicadaPalette.jadeMid.opacity(0.24) : CicadaPalette.hairline(isDark: isDark),
                                    lineWidth: 0.8
                                )
                        )
                    Spacer()
                    CicadaFluidToggle(
                        isOn: .constant(isOn),
                        isDark: isDark,
                        width: 48,
                        height: 26
                    )
                    .allowsHitTesting(false)
                }

                Spacer()

                VStack(alignment: .leading, spacing: DesignMetrics.Spacing.s1) {
                    Text(title)
                        .font(CicadaTypography.cardTitle)
                        .foregroundStyle(isOn ? CicadaPalette.inkPrimary(isDark: isDark) : CicadaPalette.inkSecondary(isDark: isDark))
                    Text(value)
                        .font(CicadaTypography.caption)
                        .foregroundStyle(isOn ? CicadaPalette.jadeAccent(isDark: isDark) : CicadaPalette.inkTertiary(isDark: isDark))
                        .lineLimit(1)
                }
            }
            .padding(DesignMetrics.Spacing.s5)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .cicadaGalleryCard(
                isDark: isDark,
                cornerRadius: DesignMetrics.Radius.xl,
                emphasized: isOn,
                recessed: !isOn,
                isHovered: isHovered
            )
            .contentShape(RoundedRectangle(cornerRadius: DesignMetrics.Radius.xl, style: .continuous))
        }
        .buttonStyle(CicadaTactileButtonStyle(pressedScale: 0.975, hoverScale: 1.01, hapticEnabled: false))
        .disabled(isBusy)
        .opacity(isBusy ? 0.85 : 1.0)
        .onHover { isHovered = $0 }
    }
}

private struct RelaySparklineView: View {
    let samples: [Int]
    let isConnected: Bool
    let isDark: Bool

    var body: some View {
        Canvas { context, size in
            let padTop: CGFloat = 10
            let padBottom: CGFloat = 10
            let usableH = max(1, size.height - padTop - padBottom)

            let gridColor = CicadaPalette.hairline(isDark: isDark)
            for frac in [CGFloat(0.25), CGFloat(0.5), CGFloat(0.75)] {
                let y = padTop + usableH * frac
                var gridPath = Path()
                gridPath.move(to: CGPoint(x: 0, y: y))
                gridPath.addLine(to: CGPoint(x: size.width, y: y))
                context.stroke(
                    gridPath,
                    with: .color(gridColor),
                    style: StrokeStyle(lineWidth: 1, dash: [3, 4])
                )
            }

            let normalized: [CGFloat]
            if samples.count >= 2 {
                let minVal = Double(samples.min() ?? 1)
                let maxVal = max(minVal + 8.0, Double(samples.max() ?? 20))
                normalized = samples.map { rtt in
                    let ratio = (Double(rtt) - minVal) / (maxVal - minVal)
                    return CGFloat(0.82 - ratio * 0.62)
                }
            } else if isConnected {
                normalized = [0.52, 0.50, 0.51, 0.49, 0.50, 0.50]
            } else {
                normalized = [0.74, 0.74, 0.74, 0.74, 0.74, 0.74]
            }

            let points: [CGPoint] = normalized.enumerated().map { idx, v in
                let x = size.width * CGFloat(idx) / CGFloat(max(1, normalized.count - 1))
                let y = padTop + usableH * v
                return CGPoint(x: x, y: y)
            }
            guard let first = points.first, let last = points.last else { return }

            var path = Path()
            path.move(to: first)
            if points.count == 2 {
                path.addLine(to: last)
            } else {
                for i in 1 ..< points.count {
                    let prev = points[i - 1]
                    let curr = points[i]
                    let mid = CGPoint(x: (prev.x + curr.x) * 0.5, y: (prev.y + curr.y) * 0.5)
                    if i == 1 {
                        path.addLine(to: mid)
                    } else {
                        path.addQuadCurve(to: mid, control: prev)
                    }
                    if i == points.count - 1 {
                        path.addQuadCurve(to: curr, control: curr)
                    }
                }
            }

            let strokeColor = isConnected
                ? CicadaPalette.jadeAccent(isDark: isDark)
                : CicadaPalette.inkTertiary(isDark: isDark)

            var fillPath = path
            fillPath.addLine(to: CGPoint(x: last.x, y: size.height))
            fillPath.addLine(to: CGPoint(x: first.x, y: size.height))
            fillPath.closeSubpath()

            context.fill(
                fillPath,
                with: .linearGradient(
                    Gradient(colors: [strokeColor.opacity(isDark ? 0.24 : 0.18), strokeColor.opacity(0)]),
                    startPoint: CGPoint(x: 0, y: padTop),
                    endPoint: CGPoint(x: 0, y: size.height)
                )
            )
            context.stroke(
                path,
                with: .color(strokeColor),
                style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)
            )

            if isConnected {
                let haloRect = CGRect(x: last.x - 7, y: last.y - 7, width: 14, height: 14)
                context.fill(Path(ellipseIn: haloRect), with: .color(strokeColor.opacity(0.22)))
                let dotRect = CGRect(x: last.x - 3.5, y: last.y - 3.5, width: 7, height: 7)
                context.fill(Path(ellipseIn: dotRect), with: .color(strokeColor))
            }
        }
    }
}

private struct BonjourSonarRingView: View {
    let enabled: Bool
    let isDark: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var pulseExpanded = false

    private var shouldAnimate: Bool {
        enabled && !reduceMotion && scenePhase == .active
    }

    var body: some View {
        let accent = CicadaPalette.jadeAccent(isDark: isDark)
        let ringColor = enabled
            ? accent.opacity(isDark ? 0.22 : 0.18)
            : CicadaPalette.hairline(isDark: isDark)

        ZStack {
            Group {
                Rectangle().frame(width: 112, height: 1)
                Rectangle().frame(width: 1, height: 112)
            }
            .foregroundStyle(CicadaPalette.hairline(isDark: isDark).opacity(enabled ? 0.7 : 0.4))

            ForEach([36.0, 72.0, 108.0], id: \.self) { diameter in
                Circle()
                    .strokeBorder(
                        ringColor,
                        style: StrokeStyle(lineWidth: 1, dash: diameter == 72 ? [3, 4] : [])
                    )
                    .frame(width: diameter, height: diameter)
            }

            if shouldAnimate {
                Circle()
                    .strokeBorder(accent, lineWidth: 1.2)
                    .frame(width: 108, height: 108)
                    .scaleEffect(pulseExpanded ? 1.0 : (24.0 / 108.0))
                    .opacity(pulseExpanded ? 0.0 : 0.42)
            }

            Circle()
                .fill(enabled ? accent.opacity(0.18) : Color.clear)
                .frame(width: 24, height: 24)
            Circle()
                .fill(enabled ? accent : CicadaPalette.inkTertiary(isDark: isDark).opacity(0.5))
                .frame(width: 9, height: 9)
                .shadow(color: enabled ? CicadaPalette.jadeBright.opacity(0.55) : .clear, radius: 6)
        }
        .onAppear {
            syncPulseAnimation()
        }
        .onDisappear {
            pulseExpanded = false
        }
        .onChange(of: shouldAnimate) { _ in
            syncPulseAnimation()
        }
    }

    private func syncPulseAnimation() {
        pulseExpanded = false
        guard shouldAnimate else { return }
        withAnimation(.easeOut(duration: 2.4).repeatForever(autoreverses: false)) {
            pulseExpanded = true
        }
    }
}

private struct SystemLockSlideConfirmModal: View {
    let isDark: Bool
    let onConfirm: () -> Void
    let onCancel: () -> Void

    var body: some View {
        ZStack {
            (isDark ? Color.black.opacity(0.68) : Color(red: 0.08, green: 0.10, blue: 0.14).opacity(0.26))
                .ignoresSafeArea()
                .onTapGesture(perform: onCancel)

            VStack(alignment: .leading, spacing: DesignMetrics.Spacing.s5) {
                VStack(alignment: .leading, spacing: DesignMetrics.Spacing.s1) {
                    Text("立即锁屏")
                        .font(CicadaTypography.sectionTitle)
                        .tracking(-0.3)
                        .foregroundStyle(CicadaPalette.inkPrimary(isDark: isDark))
                    Text("锁定 Mac，验证身份后才能继续操作。")
                        .font(CicadaTypography.body)
                        .foregroundStyle(CicadaPalette.inkSecondary(isDark: isDark))
                }

                CicadaSlideToLock(
                    prompt: "滑动锁屏",
                    isDark: isDark,
                    height: 50,
                    onConfirmed: onConfirm
                )

                Button {
                    onCancel()
                } label: {
                    Text("取消")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(CicadaSoftPillButtonStyle(isDark: isDark, height: 42))
                .keyboardShortcut(.cancelAction)
            }
            .padding(DesignMetrics.Spacing.s6)
            .frame(width: 420)
            .cicadaGalleryCard(isDark: isDark, cornerRadius: DesignMetrics.Radius.x2l)
        }
    }
}
