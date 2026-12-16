import AppKit
import CicadaCore
import CoreImage.CIFilterBuiltins
import SwiftUI

/// 定稿画廊极简版 macOS 本机控制仪（920×600 · 纯白/黑曜石无框画廊空间 · 蝉翼翡翠青品牌色系）。
///
/// 三分区顶栏胶囊与现有 `NavSection` 保持 1:1 映射：
/// - `.overview`    → 「本机」：自动识别机型无框硬件舞台 + 一体成型翡翠青液态胶囊租约滑块 + 瓷白石英三档分段 + 2×2 流体开关便当 + Bark 快捷底条
/// - `.settings`    → 「转发」：自部署转发配置 + 实时延迟心跳曲线（去重精简） + Bonjour 局域网流体开关声呐
/// - `.maintenance` → 「配对」：阳极氧化黑曜石一次性二维码票据卡 + 已授权客户端撤销列表 + 维护诊断入口
struct GalleryControlCenterView: View {
    @EnvironmentObject var appModel: AppModel
    @EnvironmentObject var router: ControlCenterRouter
    @ObservedObject var localInstrument: LocalInstrumentModel
    @ObservedObject var privacyShield: PrivacyShieldModel
    @ObservedObject var config: ConfigModel
    @ObservedObject var sentinels: SentinelsModel
    @ObservedObject var sleepHold: SleepHoldModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.daemonInstallCommand) private var daemonInstallCommand
    @Environment(\.launchDaemonInstaller) private var launchDaemonInstaller
    @Environment(\.launchSleepHoldInstaller) private var launchSleepHoldInstaller
    @Environment(\.openSetupGuide) private var openSetupGuide

    private let hardware = MacHardwareProfile.current

    @State private var showLockConfirmSheet = false
    @State private var isPreparingSleepGuard = false
    @State private var showBarkSheet = false
    @State private var showAdvancedSettingsSheet = false
    @State private var showMaintenanceSheet = false
    @State private var copiedPairCode = false
    @State private var copiedDaemonCmd = false
    @State private var pendingGrantShieldScope = true
    @State private var pendingGrantTestScope = true
    @State private var pendingGrantHighRiskScope = true

    private var isDark: Bool { colorScheme == .dark }
    private var inkPrimary: Color { isDark ? Color(white: 0.97) : Color(white: 0.07) }
    private var inkSecondary: Color { isDark ? Color(red: 0.56, green: 0.57, blue: 0.61) : Color(red: 0.48, green: 0.49, blue: 0.53) }
    private var softSurface: Color { isDark ? Color(red: 0.09, green: 0.10, blue: 0.12) : Color(red: 0.96, green: 0.96, blue: 0.97) }
    private var canvasBg: Color { isDark ? Color(red: 0.06, green: 0.06, blue: 0.08) : Color.white }
    private var hairline: Color { isDark ? Color.white.opacity(0.09) : Color.black.opacity(0.065) }

    private var activeTab: NavSection { router.selection ?? .overview }

    private var isBarkConfigured: Bool {
        let ep = config.sentry.sentryNotificationConfigBark.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        return config.sentry.sentryAlarmsNotificationType == .bark && ep.count > 10 && ep != "https://"
    }

    private var currentAwayMode: AwayProtectionMode {
        if appModel.sentinels.state == .running || appModel.sentinels.state == .warning {
            return .systemLock
        }
        return appModel.privacyShield.isEngaged ? .privacyShield : .awake
    }

    var body: some View {
        ZStack {
            canvasBg.ignoresSafeArea()

            VStack(spacing: 0) {
                headerBar
                    .frame(height: 58)
                    .padding(.horizontal, 26)

                Group {
                    switch activeTab {
                    case .overview:
                        localInstrumentTab
                    case .settings:
                        relayTab
                    case .maintenance:
                        pairingTab
                    }
                }
                .padding(.horizontal, 34)
                .padding(.top, 4)
                .padding(.bottom, 28)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 880, maxWidth: .infinity, minHeight: 600, maxHeight: .infinity)
        .overlay(alignment: .bottom) {
            if let toast = appModel.localInstrument.toastMessage, !toast.isEmpty {
                HStack(spacing: 8) {
                    Circle()
                        .fill(CicadaPalette.jadeAccent(isDark: isDark))
                        .frame(width: 6, height: 6)
                    Text(toast)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(isDark ? Color.black : Color.white)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .background(isDark ? Color.white : Color(white: 0.09))
                .clipShape(Capsule())
                .shadow(color: .black.opacity(0.22), radius: 14, y: 6)
                .padding(.bottom, 18)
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
                        appModel.privacyShield.disengage()
                        appModel.privacyShield.onEscalateToSystemLock?()
                    },
                    onCancel: {
                        showLockConfirmSheet = false
                    }
                )
                .transition(.opacity)
            }
        }
        .sheet(isPresented: $showBarkSheet) {
            BarkNotificationConfigSheet(
                config: config,
                hardware: hardware,
                isDark: isDark,
                onToast: { msg in
                    appModel.localInstrument.toastMessage = msg
                },
                onClose: {
                    showBarkSheet = false
                }
            )
        }
        .sheet(isPresented: $showAdvancedSettingsSheet) {
            VStack(spacing: 0) {
                HStack {
                    Text("高级防护与通知设置")
                        .font(.headline)
                    Spacer()
                    Button {
                        showAdvancedSettingsSheet = false
                    } label: {
                        Text("完成").padding(.horizontal, 14)
                    }
                    .buttonStyle(CicadaPrimaryJadeButtonStyle(isDark: isDark, height: 30))
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                Divider()
                SettingsPane()
                    .environmentObject(appModel)
                    .environmentObject(router)
            }
            .frame(width: 680, height: 560)
        }
        .sheet(isPresented: $showMaintenanceSheet) {
            VStack(spacing: 0) {
                HStack {
                    Text("系统维护与诊断")
                        .font(.headline)
                    Spacer()
                    Button {
                        showMaintenanceSheet = false
                    } label: {
                        Text("完成").padding(.horizontal, 14)
                    }
                    .buttonStyle(CicadaPrimaryJadeButtonStyle(isDark: isDark, height: 30))
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                Divider()
                MaintenancePane()
                    .environmentObject(appModel)
            }
            .frame(width: 680, height: 540)
        }
        .onChange(of: router.pendingSettingsTab) { newValue in
            if let tab = newValue {
                if tab == .alerts {
                    showBarkSheet = true
                } else {
                    showAdvancedSettingsSheet = true
                }
            }
        }
        .task(id: appModel.localInstrument.isLocalDaemonReady) {
            while !Task.isCancelled && !appModel.localInstrument.isLocalDaemonReady {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                appModel.config.load()
                appModel.localInstrument.refreshFromHost(deviceId: appModel.config.draft.deviceId)
                if appModel.localInstrument.isLocalDaemonReady {
                    appModel.localInstrument.ensurePairingChallenge()
                }
            }
        }
    }

    // MARK: - Top Minimalist Gallery Header

    private var headerBar: some View {
        HStack {
            HStack(spacing: 10) {
                Text("cicada.")
                    .font(.system(size: 17, weight: .bold))
                    .tracking(-0.5)
                    .foregroundStyle(inkPrimary)
            }
            .frame(width: 210, alignment: .leading)

            Spacer()

            CicadaGlassSegmentedControl(
                options: [
                    CicadaSegmentOption(value: NavSection.overview, title: "本机"),
                    CicadaSegmentOption(value: NavSection.settings, title: "转发"),
                    CicadaSegmentOption(value: NavSection.maintenance, title: "配对"),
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
            .frame(width: 224)

            Spacer()

            HStack(spacing: 8) {
                Button {
                    if !appModel.localInstrument.isLocalDaemonReady {
                        if let openSetupGuide {
                            openSetupGuide()
                        } else {
                            router.selection = .maintenance
                        }
                    } else if relayConnected {
                        router.selection = .settings
                    } else {
                        router.selection = .maintenance
                    }
                } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(headerStatusDotColor)
                            .frame(width: 6, height: 6)
                        Text(headerStatusBadgeText)
                            .font(.system(size: 11.5, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(appModel.localInstrument.isLocalDaemonReady ? inkSecondary : Color(red: 0.90, green: 0.55, blue: 0.04))
                    }
                    .padding(.horizontal, 11)
                    .frame(height: 32)
                    .background(softSurface)
                    .clipShape(Capsule())
                    .overlay(Capsule().strokeBorder(hairline, lineWidth: 0.8))
                }
                .buttonStyle(CicadaTactileButtonStyle(pressedScale: 0.95, hoverScale: 1.02))

                // 显式 Bark 告警通知入口（蝉翼翡翠青铃铛）
                Button {
                    showBarkSheet = true
                } label: {
                    Image(systemName: isBarkConfigured ? "bell.badge.fill" : "bell")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(isBarkConfigured ? CicadaPalette.jadeAccent(isDark: isDark) : inkPrimary)
                }
                .buttonStyle(CicadaIconCircleButtonStyle(
                    size: 32,
                    isDark: isDark,
                    accentTint: isBarkConfigured ? CicadaPalette.jadeMid : nil
                ))
                .help("告警通知与 Bark 推送配置")

                if let openSetupGuide {
                    Button {
                        openSetupGuide()
                    } label: {
                        Image(systemName: "checkmark.shield")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(appModel.localInstrument.isLocalDaemonReady ? inkPrimary : Color(red: 0.90, green: 0.55, blue: 0.04))
                    }
                    .buttonStyle(CicadaIconCircleButtonStyle(size: 32, isDark: isDark))
                    .help("打开安装与权限引导")
                }

                Button {
                    showAdvancedSettingsSheet = true
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(inkPrimary)
                }
                .buttonStyle(CicadaIconCircleButtonStyle(size: 32, isDark: isDark))
                .help("打开高级防护设置")
            }
            .frame(width: 266, alignment: .trailing)
        }
    }

    // MARK: - Tab 1: 本机画廊主控台

    private var localInstrumentTab: some View {
        HStack(spacing: 36) {
            // 左区：自动识别机型的无框硬件舞台 + 编辑部标题 + 一体成型翡翠青液态胶囊租约滑块
            VStack(alignment: .leading, spacing: 0) {
                ZStack {
                    RadialGradient(
                        colors: [
                            currentAwayMode == .systemLock
                                ? CicadaPalette.emberMid.opacity(0.20)
                                : (isDark ? CicadaPalette.jadeMid.opacity(0.11) : CicadaPalette.jadeBright.opacity(0.14)),
                            .clear,
                        ],
                        center: .center,
                        startRadius: 10,
                        endRadius: 185
                    )

                    Image(hardware.assetName, bundle: .module)
                        .resizable()
                        .scaledToFit()
                        .frame(maxHeight: hardware.isDesktop ? 260 : 296)
                        .shadow(color: .black.opacity(isDark ? 0.65 : 0.11), radius: 26, y: 14)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .lastTextBaseline) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(heroTitle)
                                .font(.system(size: 26, weight: .bold))
                                .tracking(-0.6)
                                .foregroundStyle(inkPrimary)
                            Text(heroSubtitle)
                                .font(.system(size: 13))
                                .foregroundStyle(inkSecondary)
                        }
                        Spacer()
                        Text(currentAwayMode == .systemLock ? "LOCK" : appModel.localInstrument.formattedLeaseDuration)
                            .font(.system(size: 35, weight: .medium))
                            .monospacedDigit()
                            .tracking(-1.2)
                            .foregroundStyle(currentAwayMode == .systemLock ? CicadaPalette.crimsonMid : inkPrimary)
                    }

                    CicadaLiquidCapsuleSlider(
                        fraction: $localInstrument.leaseFraction,
                        isDark: isDark,
                        isDangerMode: currentAwayMode == .systemLock,
                        rightLabel: "4h",
                        height: 46,
                        onCommit: { _ in
                            appModel.localInstrument.commitWorkSessionLease()
                        }
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // 右区：瓷白石英三档离开保护切换 + 2×2 流体开关微便当磁贴 + 极简 Bark/已授权底条
            VStack(spacing: 16) {
                awayModeSegmentedBar

                VStack(spacing: 14) {
                    HStack(spacing: 14) {
                        MicroBentoTile(
                            title: hardware.sleepTileTitle,
                            value: sleepGuardSubtitle,
                            systemImage: hardware.isDesktop ? "bolt.shield" : "sunrise",
                            isOn: isSleepGuardActive,
                            isDark: isDark,
                            isBusy: isPreparingSleepGuard || appModel.localInstrument.isTogglingLidSleepPrevention
                        ) { newState in
                            Task {
                                await handleSleepGuardToggle(targetEnabled: newState)
                            }
                        }

                        MicroBentoTile(
                            title: "异常守护",
                            value: appModel.config.sentry.hasTriggerEnabled ? "监听中" : "已暂停",
                            systemImage: "eye",
                            isOn: appModel.config.sentry.hasTriggerEnabled,
                            isDark: isDark
                        ) { newState in
                            if !hardware.isDesktop {
                                appModel.config.sentry.sentryTriggersLidEnabled = newState
                            }
                            appModel.config.sentry.sentryTriggersPowerEnabled = newState
                            appModel.config.sentry.sentryTriggersInternetEnabled = newState
                        }
                    }

                    HStack(spacing: 14) {
                        MicroBentoTile(
                            title: "swiftpm",
                            value: appModel.localInstrument.swiftpmEnabled ? "已开放" : "未开放",
                            systemImage: "terminal",
                            isOn: appModel.localInstrument.swiftpmEnabled,
                            isDark: isDark
                        ) { newState in
                            appModel.localInstrument.swiftpmEnabled = newState
                            appModel.localInstrument.persistLocalPolicy()
                        }

                        MicroBentoTile(
                            title: "xcodebuild",
                            value: appModel.localInstrument.xcodebuildEnabled ? "白名单" : "已锁闭",
                            systemImage: "display",
                            isOn: appModel.localInstrument.xcodebuildEnabled,
                            isDark: isDark
                        ) { newState in
                            appModel.localInstrument.xcodebuildEnabled = newState
                            appModel.localInstrument.persistLocalPolicy()
                        }
                    }
                }
                .frame(maxHeight: .infinity)

                // 底部极简通栏（转发节点 / Bark 告警直达 / 已授权端 — 已移除令人困惑的「目标仓库」）
                HStack(spacing: 10) {
                    Button {
                        router.selection = .settings
                    } label: {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(relayConnected ? CicadaPalette.jadeAccent(isDark: isDark) : Color.gray)
                                .frame(width: 6, height: 6)
                            Text(shortRelayHost)
                                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                                .foregroundStyle(isDark ? Color(white: 0.85) : Color(white: 0.25))
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(CicadaTactileButtonStyle(pressedScale: 0.96, hoverScale: 1.02))

                    Divider()
                        .frame(height: 14)

                    Button {
                        showBarkSheet = true
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: isBarkConfigured ? "bell.badge.fill" : "bell")
                                .font(.system(size: 11, weight: .semibold))
                            Text(isBarkConfigured ? "Bark 已配置" : "配置 Bark")
                                .font(.system(size: 11.5, weight: .semibold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(isBarkConfigured ? CicadaPalette.jadeAccent(isDark: isDark) : inkSecondary)
                    }
                    .buttonStyle(CicadaTactileButtonStyle(pressedScale: 0.96, hoverScale: 1.02))
                    .help("配置 Bark 告警推送与测试通知")

                    Spacer()

                    Button {
                        router.selection = .maintenance
                    } label: {
                        Text("\(appModel.localInstrument.authorizedClients.count) 台已授权 ›")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(inkSecondary)
                    }
                    .buttonStyle(CicadaTactileButtonStyle(pressedScale: 0.96, hoverScale: 1.02))
                }
                .padding(.horizontal, 16)
                .frame(height: 44)
                .background(softSurface)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(hairline, lineWidth: 0.8))
            }
            .frame(width: 392)
        }
    }

    private var awayModeSegmentedBar: some View {
        CicadaGlassSegmentedControl(
            options: [
                CicadaSegmentOption(value: AwayProtectionMode.awake, title: "常亮", systemImage: "sun.max"),
                CicadaSegmentOption(value: AwayProtectionMode.privacyShield, title: appModel.privacyShield.activeTheme.displayName, systemImage: "sparkles", tintOverride: CicadaPalette.jadeAccent(isDark: isDark)),
                CicadaSegmentOption(value: AwayProtectionMode.systemLock, title: "系统锁屏", systemImage: "lock.shield", tintOverride: CicadaPalette.emberMid),
            ],
            selection: Binding(
                get: { currentAwayMode },
                set: { mode in
                    switch mode {
                    case .awake:
                        if privacyShield.isEngaged {
                            Task { await privacyShield.requestUnlock() }
                        }
                    case .privacyShield:
                        appModel.privacyShield.engage()
                    case .systemLock:
                        showLockConfirmSheet = true
                    }
                }
            ),
            height: 46,
            isDark: isDark
        )
    }

    // MARK: - Tab 2: 转发服务配置（去重精简，聚焦用户真正关心的地址、延迟曲线与局域网开关）

    private var relayTab: some View {
        HStack(spacing: 22) {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("远程转发服务")
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(inkPrimary)
                        Text("离开局域网后自动通过自部署中继与 iPhone 保持端到端加密连接")
                            .font(.system(size: 13))
                            .foregroundStyle(inkSecondary)
                    }
                    Spacer()
                    Button {
                        showAdvancedSettingsSheet = true
                    } label: {
                        Text("高级设置").padding(.horizontal, 14)
                    }
                    .buttonStyle(CicadaSoftPillButtonStyle(isDark: isDark, height: 32))
                }

                HStack(spacing: 10) {
                    TextField("https://relay.cicada.app", text: $config.draft.relayURL)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13, design: .monospaced))
                        .padding(.horizontal, 14)
                        .frame(height: 44)
                        .background(canvasBg)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(hairline, lineWidth: 1))

                    Button {
                        Task { await appModel.config.saveConnection() }
                    } label: {
                        Text("保存重连").padding(.horizontal, 20)
                    }
                    .buttonStyle(CicadaPrimaryJadeButtonStyle(isDark: isDark, height: 44, cornerRadius: 14))
                }

                // 实时出站心跳延迟曲线卡片（单一清晰的 RTT 指示，杜绝重复卡片与工程师参数）
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        HStack(spacing: 7) {
                            Circle()
                                .fill(relayConnected ? CicadaPalette.jadeAccent(isDark: isDark) : Color.gray)
                                .frame(width: 7, height: 7)
                                .shadow(color: relayConnected ? CicadaPalette.jadeBright.opacity(0.65) : .clear, radius: 4)
                            Text(relayConnected ? "加密隧道已建立 · 自动保活" : "等待后台服务建立连接")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(inkSecondary)
                        }
                        Spacer()
                        Text(relayLatencyLabel)
                            .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(relayConnected ? CicadaPalette.jadeAccent(isDark: isDark) : inkSecondary)
                    }

                    RelaySparklineView(
                        samples: localInstrument.rttHistory,
                        isConnected: relayConnected,
                        isDark: isDark
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .padding(18)
                .background(canvasBg)
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(hairline, lineWidth: 1))
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(softSurface)
            .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(hairline, lineWidth: 1))

            // 右列：局域网 Bonjour 同心声呐卡片 + 液态玻璃流体开关
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("局域网直连")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(inkPrimary)
                    Text("同网已配对设备优先毫秒直连，不经中继。")
                        .font(.system(size: 13))
                        .foregroundStyle(inkSecondary)
                }

                VStack(alignment: .leading) {
                    HStack {
                        Image(systemName: "wifi")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(appModel.localInstrument.bonjourEnabled ? CicadaPalette.jadeAccent(isDark: isDark) : inkSecondary)
                            .frame(width: 38, height: 38)
                            .background(
                                appModel.localInstrument.bonjourEnabled
                                    ? CicadaPalette.jadeMid.opacity(isDark ? 0.18 : 0.11)
                                    : softSurface
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                        Spacer()
                        CicadaFluidToggle(
                            isOn: Binding(
                                get: { appModel.localInstrument.bonjourEnabled },
                                set: { newValue in
                                    appModel.localInstrument.bonjourEnabled = newValue
                                    appModel.localInstrument.persistLocalPolicy()
                                }
                            ),
                            isDark: isDark,
                            width: 54,
                            height: 28
                        )
                    }

                    Spacer()

                    BonjourSonarRingView(enabled: localInstrument.bonjourEnabled, isDark: isDark)
                        .frame(height: 146)
                        .frame(maxWidth: .infinity)

                    Spacer()

                    VStack(alignment: .leading, spacing: 3) {
                        Text(appModel.localInstrument.bonjourEnabled ? "局域网发现已开启" : "局域网发现已关闭")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(inkPrimary)
                        Text("仅响应已配对设备 · 自动端到端校验")
                            .font(.system(size: 11.5))
                            .foregroundStyle(inkSecondary)
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(appModel.localInstrument.bonjourEnabled ? canvasBg : softSurface)
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(hairline, lineWidth: 1))
            }
            .padding(24)
            .frame(width: 300)
            .frame(maxHeight: .infinity)
            .background(softSurface)
            .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(hairline, lineWidth: 1))
        }
    }

    // MARK: - Tab 3: 配对与已授权端

    private var pairingTab: some View {
        HStack(spacing: 22) {
            // 左侧阳极氧化黑曜石一次性配对票据卡
            VStack(spacing: 14) {
                HStack {
                    Text("一次性配对码")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color(white: 0.65))
                    Spacer()
                    HStack(spacing: 6) {
                        Circle()
                            .fill(
                                appModel.localInstrument.hasActiveDaemonChallenge
                                    ? CicadaPalette.jadeDarkBright
                                    : Color(red: 0.96, green: 0.62, blue: 0.04)
                            )
                            .frame(width: 6, height: 6)
                        Text(
                            appModel.localInstrument.localControlPort.map { "LAN :\($0)" }
                                ?? "后台未运行"
                        )
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(Color(white: 0.62))
                    }
                }

                Spacer()

                if appModel.localInstrument.hasActiveDaemonChallenge {
                    if let qrImage = makeQRCodeImage(
                        from: appModel.localInstrument.pairingQRPayload(
                            deviceId: appModel.config.draft.deviceId,
                            relayURL: appModel.config.draft.relayURL
                        )
                    ) {
                        Image(nsImage: qrImage)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 128, height: 128)
                            .padding(12)
                            .background(Color.white)
                            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                            .shadow(color: .black.opacity(0.42), radius: 18, y: 10)
                    }

                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(appModel.localInstrument.pairingCode, forType: .string)
                        copiedPairCode = true
                    } label: {
                        VStack(spacing: 4) {
                            Text(appModel.localInstrument.pairingCode)
                                .font(.system(size: 27, weight: .medium))
                                .monospacedDigit()
                                .tracking(3.5)
                                .foregroundStyle(.white)
                            Text(copiedPairCode ? "已复制到剪贴板 ✓" : "点击复制 · 核码后仍需在本机确认")
                                .font(.system(size: 11.5))
                                .foregroundStyle(Color(white: 0.58))
                        }
                    }
                    .buttonStyle(CicadaTactileButtonStyle(pressedScale: 0.96, hoverScale: 1.02))
                } else {
                    VStack(spacing: 12) {
                        Image(systemName: "bolt.horizontal.circle")
                            .font(.system(size: 36, weight: .light))
                            .foregroundStyle(Color(red: 0.96, green: 0.62, blue: 0.04))
                        Text("首次使用 · 启用本机后台服务")
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(.white)
                        Text("cicada-agent 负责局域网发现、配对授权与开机自启。点击下方按钮通过 macOS 原生后台服务直接启用，完成后二维码会自动点亮。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color(white: 0.66))
                            .multilineTextAlignment(.center)
                            .lineSpacing(2)
                            .padding(.horizontal, 6)

                        Button {
                            let outcome = launchDaemonInstaller?() ?? .failed("未接入宿主后台服务")
                            switch outcome {
                            case .enabled:
                                appModel.localInstrument.toastMessage = "后台控制服务已启用，正在连接并点亮二维码..."
                                appModel.config.load()
                                appModel.localInstrument.refreshFromHost(deviceId: appModel.config.draft.deviceId)
                                appModel.localInstrument.ensurePairingChallenge()
                            case .requiresApproval:
                                appModel.localInstrument.toastMessage = "请在系统设置「登录项与扩展」中允许 Cicada 后台运行"
                            case .failed:
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(daemonInstallCommand, forType: .string)
                                copiedDaemonCmd = true
                                appModel.localInstrument.toastMessage = "已复制终端启动命令，请粘贴到终端执行"
                            }
                        } label: {
                            HStack(spacing: 7) {
                                Image(systemName: "bolt.fill")
                                    .font(.system(size: 12, weight: .semibold))
                                Text("一键启用后台服务")
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(CicadaPrimaryJadeButtonStyle(isDark: true, height: 40))
                        .padding(.top, 4)

                        if let openSetupGuide {
                            Button {
                                openSetupGuide()
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "checkmark.shield")
                                        .font(.system(size: 11.5, weight: .semibold))
                                    Text("打开完整安装与权限引导")
                                        .font(.system(size: 11.5, weight: .medium))
                                }
                                .foregroundStyle(Color(white: 0.84))
                                .frame(maxWidth: .infinity)
                                .frame(height: 32)
                                .background(Color.white.opacity(0.09))
                                .clipShape(Capsule())
                            }
                            .buttonStyle(CicadaTactileButtonStyle(pressedScale: 0.96, hoverScale: 1.02))
                        } else {
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(daemonInstallCommand, forType: .string)
                                copiedDaemonCmd = true
                                appModel.localInstrument.toastMessage = "已复制终端启动命令"
                            } label: {
                                Text(copiedDaemonCmd ? "已复制命令 ✓" : "复制终端启动命令")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(Color(white: 0.72))
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 32)
                                    .background(Color.white.opacity(0.07))
                                    .clipShape(Capsule())
                            }
                            .buttonStyle(CicadaTactileButtonStyle(pressedScale: 0.96, hoverScale: 1.02))
                        }
                    }
                    .padding(.vertical, 8)
                }

                Spacer()

                Button {
                    copiedPairCode = false
                    appModel.localInstrument.refreshFromHost(deviceId: appModel.config.draft.deviceId)
                    appModel.localInstrument.rotatePairingCode()
                } label: {
                    Text(appModel.localInstrument.hasActiveDaemonChallenge ? "刷新一次性配对码" : "自动检测中 · 立即重试")
                        .font(.system(size: 12.5, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 40)
                        .background(Color.white.opacity(0.09))
                        .foregroundStyle(.white)
                        .clipShape(Capsule())
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
                }
                .buttonStyle(CicadaTactileButtonStyle(pressedScale: 0.96, hoverScale: 1.015))
            }
            .onAppear {
                appModel.localInstrument.ensurePairingChallenge()
            }
            .padding(22)
            .frame(width: 328)
            .frame(maxHeight: .infinity)
            .background(
                LinearGradient(
                    colors: [Color(red: 0.11, green: 0.11, blue: 0.14), Color(red: 0.05, green: 0.05, blue: 0.07)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(Color.white.opacity(0.10), lineWidth: 1))

            // 右侧已授权访问本机设备列表
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("已授权访问本机")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(inkPrimary)
                    Spacer()
                    Button {
                        showMaintenanceSheet = true
                    } label: {
                        Text("系统维护").padding(.horizontal, 12)
                    }
                    .buttonStyle(CicadaSoftPillButtonStyle(isDark: isDark, height: 30))
                }

                if !appModel.localInstrument.pendingPairingRequests.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("待本机确认的配对请求")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(CicadaPalette.emberMid)
                        ForEach(appModel.localInstrument.pendingPairingRequests) { pending in
                            VStack(alignment: .leading, spacing: 10) {
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(pending.clientName)
                                            .font(.system(size: 13.5, weight: .semibold))
                                            .foregroundStyle(inkPrimary)
                                        Text("ID: \(pending.clientId)")
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundStyle(inkSecondary)
                                    }
                                    Spacer()
                                    Button {
                                        appModel.localInstrument.rejectPendingPairing(requestId: pending.requestId)
                                    } label: {
                                        Text("拒绝").padding(.horizontal, 12)
                                    }
                                    .buttonStyle(CicadaSoftPillButtonStyle(isDark: isDark, height: 30))

                                    Button {
                                        var scopes: [ControlScope] = [.readStatus, .controlWorkSession]
                                        if pendingGrantShieldScope { scopes.append(.controlPrivacyShield) }
                                        if pendingGrantTestScope {
                                            scopes.append(.runTests)
                                            scopes.append(.readTestLogs)
                                        }
                                        if pendingGrantHighRiskScope { scopes.append(.systemHighRisk) }
                                        appModel.localInstrument.approvePendingPairing(requestId: pending.requestId, scopes: scopes)
                                    } label: {
                                        Text("确认授权").padding(.horizontal, 14)
                                    }
                                    .buttonStyle(CicadaPrimaryJadeButtonStyle(isDark: isDark, height: 30))
                                }

                                HStack(spacing: 6) {
                                    Text("开放权限：")
                                        .font(.system(size: 11))
                                        .foregroundStyle(inkSecondary)
                                    scopeToggleChip("隐私幕帘", isOn: $pendingGrantShieldScope)
                                    scopeToggleChip("无头测试", isOn: $pendingGrantTestScope)
                                    scopeToggleChip("锁屏/哨兵", isOn: $pendingGrantHighRiskScope)
                                }
                            }
                            .padding(12)
                            .background(canvasBg)
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(CicadaPalette.emberMid.opacity(0.45), lineWidth: 1))
                        }
                    }
                }

                if appModel.localInstrument.authorizedClients.isEmpty {
                    VStack(spacing: 10) {
                        Text("暂未授权任何远程端")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(inkPrimary)
                        Text("使用左侧配对码添加你的 iPhone 或本地 MCP。")
                            .font(.system(size: 12.5))
                            .foregroundStyle(inkSecondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(RoundedRectangle(cornerRadius: 20).strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [5, 5])).foregroundStyle(inkSecondary.opacity(0.35)))
                } else {
                    VStack(spacing: 10) {
                        ForEach(appModel.localInstrument.authorizedClients) { client in
                            HStack(spacing: 12) {
                                Image(systemName: client.kind == .ios ? "iphone" : "terminal")
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundStyle(inkPrimary)
                                    .frame(width: 36, height: 36)
                                    .background(softSurface)
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(client.name)
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(inkPrimary)
                                    Text(client.scopeSummary)
                                        .font(.system(size: 12))
                                        .foregroundStyle(inkSecondary)
                                }
                                Spacer()
                                Button {
                                    appModel.localInstrument.revokeClient(id: client.id)
                                } label: {
                                    Text("撤销").padding(.horizontal, 14)
                                }
                                .buttonStyle(CicadaSoftPillButtonStyle(isDark: isDark, height: 32))
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 13)
                            .background(canvasBg)
                            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(hairline, lineWidth: 1))
                        }
                    }
                }

                Spacer()

                HStack(spacing: 8) {
                    Image(systemName: "checkmark.shield")
                        .font(.system(size: 13))
                        .foregroundStyle(CicadaPalette.jadeAccent(isDark: isDark))
                    Text("零信任本机签发 · 密钥存于系统 Keychain，撤销后会话立即失效")
                        .font(.system(size: 11.5))
                        .foregroundStyle(inkSecondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(isDark ? Color.white.opacity(0.035) : Color.black.opacity(0.025))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(hairline, lineWidth: 0.8))
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(softSurface)
            .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(hairline, lineWidth: 1))
        }
    }

    // MARK: - Helpers

    private var relayConnected: Bool {
        appModel.localInstrument.isRelayConnected
    }

    private var headerStatusDotColor: Color {
        if !appModel.localInstrument.isLocalDaemonReady {
            return Color(red: 0.96, green: 0.62, blue: 0.04)
        }
        return CicadaPalette.jadeAccent(isDark: isDark)
    }

    private var headerStatusBadgeText: String {
        if !appModel.localInstrument.isLocalDaemonReady {
            return "后台未就绪 · 去启用"
        }
        if relayConnected {
            if let rtt = appModel.localInstrument.relayRttMs {
                return "LAN + Relay · \(rtt)ms"
            }
            return "LAN + Relay"
        }
        return "LAN 直连就绪"
    }

    private var relayLatencyLabel: String {
        if let rtt = appModel.localInstrument.relayRttMs, relayConnected {
            return "RTT · \(rtt)ms"
        }
        return relayConnected ? "已连接" : "未连接"
    }

    private var isSleepGuardActive: Bool {
        if hardware.isDesktop {
            return appModel.sleepHold.isActive || appModel.localInstrument.nativePowerAssertionActive
        }
        return appModel.sleepHold.isActive
    }

    private var sleepGuardSubtitle: String {
        if isPreparingSleepGuard || appModel.localInstrument.isTogglingLidSleepPrevention {
            return "切换中…"
        }
        if isSleepGuardActive {
            return hardware.sleepTileActiveSubtitle
        }
        if !hardware.isDesktop && !appModel.isSleepHoldReady {
            return "点击启用守护"
        }
        return "跟随系统"
    }

    /// 完整闭环处理「防合盖 / 防休眠」开关：
    /// 1. 后台 `cicada-agent` 未启动时自动拉起；
    /// 2. 笔记本开启防合盖时若 `cicada-sleephold` 守护未就绪，自动注册 `SMAppService.daemon` 并等待 socket 响应（需批准则自动跳转系统设置）；
    /// 3. 真正开启/关闭断言并刷新 `sleepHold` 真实状态，绝不谎报成功。
    @MainActor
    private func handleSleepGuardToggle(targetEnabled: Bool) async {
        guard !isPreparingSleepGuard else { return }
        isPreparingSleepGuard = true
        defer { isPreparingSleepGuard = false }

        let requireSleepHold = !hardware.isDesktop

        if targetEnabled {
            if !appModel.localInstrument.isLocalDaemonReady, let launchDaemonInstaller {
                let daemonOutcome = await Task.detached(priority: .userInitiated) {
                    launchDaemonInstaller()
                }.value
                switch daemonOutcome {
                case .enabled:
                    for _ in 0 ..< 8 {
                        try? await Task.sleep(nanoseconds: 200_000_000)
                        appModel.localInstrument.refreshFromHost(deviceId: appModel.config.draft.deviceId)
                        if appModel.localInstrument.isLocalDaemonReady { break }
                    }
                case .requiresApproval:
                    appModel.localInstrument.toastMessage = "请在系统设置「登录项与扩展」中允许 Cicada 后台运行"
                    return
                case let .failed(reason):
                    appModel.localInstrument.toastMessage = "无法启动 cicada-agent：\(reason)"
                    return
                }
            }

            if requireSleepHold {
                await appModel.sleepHold.refresh()
                if !appModel.isSleepHoldReady {
                    guard let launchSleepHoldInstaller else {
                        appModel.localInstrument.toastMessage = "防合盖守护未安装，请先在引导或维护页启用 SleepHold"
                        return
                    }
                    let installOutcome = await Task.detached(priority: .userInitiated) {
                        launchSleepHoldInstaller()
                    }.value
                    switch installOutcome {
                    case .enabled:
                        for _ in 0 ..< 10 {
                            try? await Task.sleep(nanoseconds: 250_000_000)
                            if await appModel.sleepHold.refresh(), appModel.isSleepHoldReady {
                                break
                            }
                        }
                        if !appModel.isSleepHoldReady {
                            appModel.localInstrument.toastMessage = "防合盖守护启动中，请稍候再试或在系统设置「登录项与扩展」确认已允许"
                            return
                        }
                    case .requiresApproval:
                        appModel.localInstrument.toastMessage = "请在系统设置「登录项与扩展」中允许 Cicada 后台守护，允许后再点一次开关"
                        return
                    case let .failed(reason):
                        appModel.localInstrument.toastMessage = "启用防合盖守护失败：\(reason)"
                        return
                    }
                }
            }
        }

        let outcome = await appModel.localInstrument.toggleLidSleepPreventionAsync(
            enabled: targetEnabled,
            requireSleepHold: requireSleepHold
        )
        await appModel.sleepHold.refresh()

        if targetEnabled, case .sleepHoldUnavailable = outcome, requireSleepHold {
            if let launchSleepHoldInstaller {
                let retryInstall = await Task.detached(priority: .userInitiated) {
                    launchSleepHoldInstaller()
                }.value
                if case .requiresApproval = retryInstall {
                    appModel.localInstrument.toastMessage = "请在系统设置「登录项与扩展」中允许 Cicada 后台守护，允许后再点一次开关"
                }
            }
        }
    }

    private var shortRelayHost: String {
        let raw = appModel.config.draft.relayURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: raw), let host = url.host, !host.isEmpty else {
            return "relay.cicada.app"
        }
        return host
    }

    private var heroTitle: String {
        switch currentAwayMode {
        case .awake: return "常亮待命"
        case .privacyShield: return appModel.privacyShield.activeTheme.displayName
        case .systemLock: return "系统锁屏"
        }
    }

    private var heroSubtitle: String {
        let hostName = Host.current().localizedName ?? hardware.displayName
        switch currentAwayMode {
        case .awake: return "\(hostName) · \(hardware.displayName)"
        case .privacyShield: return "\(hostName) · 隐私幕帘保护中"
        case .systemLock: return "\(hostName) · 哨兵警戒已布防"
        }
    }

    private func scopeToggleChip(_ title: String, isOn: Binding<Bool>) -> some View {
        Button {
            isOn.wrappedValue.toggle()
        } label: {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(isOn.wrappedValue ? CicadaPalette.jadeMid.opacity(0.14) : softSurface)
                .foregroundStyle(isOn.wrappedValue ? CicadaPalette.jadeAccent(isDark: isDark) : inkSecondary)
                .clipShape(Capsule())
        }
        .buttonStyle(CicadaTactileButtonStyle(pressedScale: 0.94, hoverScale: 1.03))
    }

    private func makeQRCodeImage(from text: String) -> NSImage? {
        let context = CIContext()
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 6, y: 6)),
              let cgImage = context.createCGImage(output, from: output.extent)
        else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: 128, height: 128))
    }
}

// MARK: - Subcomponents

private struct MicroBentoTile: View {
    let title: String
    let value: String
    let systemImage: String
    let isOn: Bool
    let isDark: Bool
    var isBusy: Bool = false
    let onChange: (Bool) -> Void

    @State private var isHovered = false

    var body: some View {
        Button {
            guard !isBusy else { return }
            CicadaHaptics.tick()
            onChange(!isOn)
        } label: {
            VStack(alignment: .leading) {
                HStack(alignment: .center) {
                    Image(systemName: systemImage)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(isOn ? CicadaPalette.jadeAccent(isDark: isDark) : Color.gray)
                        .frame(width: 38, height: 38)
                        .background(
                            isOn
                                ? CicadaPalette.jadeMid.opacity(isDark ? 0.18 : 0.11)
                                : (isDark ? Color.white.opacity(0.04) : Color.black.opacity(0.035))
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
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

                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(isOn ? (isDark ? Color.white : Color(white: 0.07)) : Color.gray)
                    Text(value)
                        .font(.system(size: 12))
                        .foregroundStyle(isOn ? CicadaPalette.jadeAccent(isDark: isDark).opacity(0.90) : Color.gray)
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(
                isOn
                    ? (isDark ? Color(red: 0.11, green: 0.12, blue: 0.15) : Color.white)
                    : (isDark ? Color(red: 0.07, green: 0.08, blue: 0.10) : Color(red: 0.955, green: 0.96, blue: 0.97))
            )
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .strokeBorder(
                        isOn
                            ? CicadaPalette.jadeMid.opacity(isDark ? 0.34 : 0.24)
                            : (isDark ? Color.white.opacity(0.05) : Color.black.opacity(0.045)),
                        lineWidth: 1
                    )
            )
            .shadow(
                color: isOn ? CicadaPalette.jadeDeep.opacity(isDark ? 0.22 : 0.08) : .clear,
                radius: isHovered ? 16 : 12,
                y: isHovered ? 7 : 5
            )
            .contentShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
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
            let normalized: [CGFloat]
            if samples.count >= 2 {
                let minVal = Double(samples.min() ?? 1)
                let maxVal = max(minVal + 8.0, Double(samples.max() ?? 20))
                normalized = samples.map { rtt in
                    let ratio = (Double(rtt) - minVal) / (maxVal - minVal)
                    return CGFloat(0.78 - ratio * 0.54)
                }
            } else if isConnected {
                normalized = [0.52, 0.50, 0.51, 0.49, 0.50, 0.50]
            } else {
                normalized = [0.72, 0.72, 0.72, 0.72, 0.72, 0.72]
            }
            let strokeColor = isConnected ? CicadaPalette.jadeAccent(isDark: isDark) : Color.gray
            var path = Path()
            for (idx, v) in normalized.enumerated() {
                let x = size.width * CGFloat(idx) / CGFloat(max(1, normalized.count - 1))
                let y = size.height * v
                if idx == 0 { path.move(to: CGPoint(x: x, y: y)) }
                else { path.addLine(to: CGPoint(x: x, y: y)) }
            }
            var fillPath = path
            fillPath.addLine(to: CGPoint(x: size.width, y: size.height))
            fillPath.addLine(to: CGPoint(x: 0, y: size.height))
            fillPath.closeSubpath()

            context.fill(
                fillPath,
                with: .linearGradient(
                    Gradient(colors: [strokeColor.opacity(0.22), strokeColor.opacity(0)]),
                    startPoint: .zero,
                    endPoint: CGPoint(x: 0, y: size.height)
                )
            )
            context.stroke(path, with: .color(strokeColor), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        }
    }
}

private struct BonjourSonarRingView: View {
    let enabled: Bool
    let isDark: Bool

    var body: some View {
        ZStack {
            ForEach([36.0, 74.0, 112.0], id: \.self) { diameter in
                Circle()
                    .strokeBorder(
                        isDark ? Color.white.opacity(enabled ? 0.12 : 0.05) : Color.black.opacity(enabled ? 0.09 : 0.04),
                        style: StrokeStyle(lineWidth: 1, dash: diameter == 74 ? [3, 3] : [])
                    )
                    .frame(width: diameter, height: diameter)
            }
            Circle()
                .fill(enabled ? CicadaPalette.jadeAccent(isDark: isDark) : Color.gray.opacity(0.4))
                .frame(width: 9, height: 9)
                .shadow(color: enabled ? CicadaPalette.jadeBright.opacity(0.55) : .clear, radius: 6)
            if enabled {
                Circle()
                    .fill(CicadaPalette.jadeMid.opacity(0.20))
                    .frame(width: 18, height: 18)
                    .offset(x: 32, y: -20)
                Circle()
                    .fill(CicadaPalette.jadeAccent(isDark: isDark))
                    .frame(width: 7, height: 7)
                    .offset(x: 32, y: -20)
            }
        }
    }
}

private struct SystemLockSlideConfirmModal: View {
    let isDark: Bool
    let onConfirm: () -> Void
    let onCancel: () -> Void

    var body: some View {
        ZStack {
            (isDark ? Color.black.opacity(0.72) : Color(white: 0.94).opacity(0.76))
                .ignoresSafeArea()
                .onTapGesture(perform: onCancel)

            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("切换为真实系统锁屏")
                        .font(.system(size: 18, weight: .bold))
                    Text("将交由 macOS 系统锁屏与哨兵警戒覆层接管，提供最高静态安全，但会阻断依赖桌面的 GUI 测试。")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }

                CicadaSlideToLock(
                    prompt: "滑动确认进入系统锁屏",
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
            }
            .padding(24)
            .frame(width: 420)
            .background(isDark ? Color(red: 0.10, green: 0.11, blue: 0.14) : Color.white)
            .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .strokeBorder(isDark ? Color.white.opacity(0.12) : Color.black.opacity(0.08), lineWidth: 1)
            )
            .shadow(color: .black.opacity(isDark ? 0.56 : 0.18), radius: 34, y: 16)
        }
    }
}

// MARK: - 独立可直达的「告警通知与 Bark 推送」配置弹窗

private struct BarkNotificationConfigSheet: View {
    @ObservedObject var config: ConfigModel
    let hardware: MacHardwareProfile
    let isDark: Bool
    let onToast: (String) -> Void
    let onClose: () -> Void

    @State private var isTestingPush = false
    @State private var testStatusMessage: String?
    @State private var testStatusSuccess = false

    private var canvasBg: Color { isDark ? Color(red: 0.08, green: 0.08, blue: 0.10) : Color.white }
    private var softSurface: Color { isDark ? Color(red: 0.12, green: 0.13, blue: 0.16) : Color(red: 0.96, green: 0.965, blue: 0.975) }
    private var inkPrimary: Color { isDark ? Color(white: 0.97) : Color(white: 0.07) }
    private var inkSecondary: Color { isDark ? Color(red: 0.58, green: 0.60, blue: 0.65) : Color(red: 0.46, green: 0.48, blue: 0.53) }
    private var hairline: Color { isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.07) }

    private var barkEnabledBinding: Binding<Bool> {
        Binding(
            get: { config.sentry.sentryAlarmsNotificationType == .bark },
            set: { enabled in
                config.sentry.sentryAlarmsNotificationType = enabled ? .bark : .none
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                HStack(spacing: 12) {
                    Image(systemName: "bell.badge.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(CicadaPalette.jadeAccent(isDark: isDark))
                        .frame(width: 40, height: 40)
                        .background(CicadaPalette.jadeMid.opacity(isDark ? 0.20 : 0.12))
                        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("告警通知与 Bark 推送")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(inkPrimary)
                        Text("当 \(hardware.displayName) 出现异常触发时实时推送到 iPhone")
                            .font(.system(size: 12))
                            .foregroundStyle(inkSecondary)
                    }
                }
                Spacer()
                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(inkSecondary)
                }
                .buttonStyle(CicadaIconCircleButtonStyle(size: 30, isDark: isDark))
            }

            // Bark 开关 + 地址 + 测试推送
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("启用 Bark 推送")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(inkPrimary)
                        Text("支持官方 api.day.app 或自部署 Bark 服务")
                            .font(.system(size: 11.5))
                            .foregroundStyle(inkSecondary)
                    }
                    Spacer()
                    CicadaFluidToggle(isOn: barkEnabledBinding, isDark: isDark, width: 52, height: 28)
                }

                HStack(spacing: 10) {
                    TextField("https://api.day.app/your_device_key/", text: $config.sentry.sentryNotificationConfigBark.endpoint)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5, design: .monospaced))
                        .padding(.horizontal, 12)
                        .frame(height: 40)
                        .background(canvasBg)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(hairline, lineWidth: 1))

                    Button {
                        sendTestBarkPush()
                    } label: {
                        HStack(spacing: 6) {
                            if isTestingPush {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(.white)
                            } else {
                                Image(systemName: "paperplane.fill")
                                    .font(.system(size: 11.5, weight: .semibold))
                            }
                            Text(isTestingPush ? "发送中" : "测试推送")
                        }
                        .padding(.horizontal, 16)
                    }
                    .buttonStyle(CicadaPrimaryJadeButtonStyle(isDark: isDark, height: 40, cornerRadius: 12))
                    .disabled(isTestingPush)
                }

                if let status = testStatusMessage {
                    HStack(spacing: 6) {
                        Image(systemName: testStatusSuccess ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .font(.system(size: 12))
                        Text(status)
                            .font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(testStatusSuccess ? CicadaPalette.jadeAccent(isDark: isDark) : CicadaPalette.crimsonMid)
                }
            }
            .padding(16)
            .background(softSurface)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(hairline, lineWidth: 0.8))

            // 触发条件与本机告警音
            VStack(spacing: 12) {
                if !hardware.isDesktop {
                    barkToggleRow(
                        title: "合盖异常触发",
                        subtitle: "锁屏守护开启时合上笔记本盖立即推送告警",
                        isOn: $config.sentry.sentryTriggersLidEnabled
                    )
                    Divider().opacity(0.5)
                }
                barkToggleRow(
                    title: "电源拔除触发",
                    subtitle: "检测到外接电源断开时立即推送告警",
                    isOn: $config.sentry.sentryTriggersPowerEnabled
                )
                Divider().opacity(0.5)
                barkToggleRow(
                    title: "网络断开触发",
                    subtitle: "监测到局域网/外网中断时记录并触发告警",
                    isOn: $config.sentry.sentryTriggersInternetEnabled
                )
                Divider().opacity(0.5)
                barkToggleRow(
                    title: "本机警报声威慑",
                    subtitle: "触发异常告警时自动拉高音量播放警报音",
                    isOn: $config.sentry.sentryAlarmsSoundsEnabled
                )
            }
            .padding(16)
            .background(softSurface)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(hairline, lineWidth: 0.8))

            HStack {
                Text("所有改动实时自动保存")
                    .font(.system(size: 11.5))
                    .foregroundStyle(inkSecondary)
                Spacer()
                Button {
                    onClose()
                } label: {
                    Text("完成").padding(.horizontal, 22)
                }
                .buttonStyle(CicadaPrimaryJadeButtonStyle(isDark: isDark, height: 36))
            }
        }
        .padding(24)
        .frame(width: 520)
        .background(canvasBg)
    }

    private func barkToggleRow(title: String, subtitle: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(inkPrimary)
                Text(subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(inkSecondary)
            }
            Spacer()
            CicadaFluidToggle(isOn: isOn, isDark: isDark, width: 48, height: 26)
        }
    }

    private func sendTestBarkPush() {
        let raw = config.sentry.sentryNotificationConfigBark.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: raw), let host = url.host, !host.isEmpty else {
            testStatusSuccess = false
            testStatusMessage = "请输入有效的 Bark 地址（例如 https://api.day.app/your_key/）"
            return
        }
        if config.sentry.sentryAlarmsNotificationType != .bark {
            config.sentry.sentryAlarmsNotificationType = .bark
        }
        isTestingPush = true
        testStatusMessage = nil
        Task {
            do {
                let client = BarkClient(endpoint: url)
                try await client.push(
                    title: "Cicada 告警测试",
                    body: "来自 \(hardware.displayName) 的 Bark 推送链路已就绪",
                    level: "active"
                )
                await MainActor.run {
                    isTestingPush = false
                    testStatusSuccess = true
                    testStatusMessage = "测试推送已发送至 Bark，请查看手机通知"
                    CicadaHaptics.confirm()
                    onToast("Bark 测试推送已发出")
                }
            } catch {
                await MainActor.run {
                    isTestingPush = false
                    testStatusSuccess = false
                    testStatusMessage = "发送失败：\(error.localizedDescription)"
                }
            }
        }
    }
}
