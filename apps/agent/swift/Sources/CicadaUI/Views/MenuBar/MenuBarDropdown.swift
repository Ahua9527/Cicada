import SwiftUI

/// 280pt 画廊极简菜单栏下拉：本机硬件瓷质状态卡 + 一键开启/解除幕帘 + 立即锁屏 + 快捷导航 + 退出。
public struct MenuBarDropdown: View {
    @EnvironmentObject var appModel: AppModel
    @EnvironmentObject var router: ControlCenterRouter

    public var onDismissPopover: (() -> Void)?
    public var onQuit: () -> Void

    public init(
        onDismissPopover: (() -> Void)? = nil,
        onQuit: @escaping () -> Void = { exit(0) }
    ) {
        self.onDismissPopover = onDismissPopover
        self.onQuit = onQuit
    }

    public var body: some View {
        MenuBarDropdownContent(
            sentinels: appModel.sentinels,
            privacyShield: appModel.privacyShield,
            sleepHold: appModel.sleepHold,
            localInstrument: appModel.localInstrument,
            router: router,
            onDismissPopover: onDismissPopover,
            onQuit: onQuit
        )
        .onAppear {
            appModel.registerVisibleSurface()
        }
        .onDisappear {
            appModel.unregisterVisibleSurface()
        }
    }
}

private struct MenuBarDropdownContent: View {
    @ObservedObject var sentinels: SentinelsModel
    @ObservedObject var privacyShield: PrivacyShieldModel
    @ObservedObject var sleepHold: SleepHoldModel
    @ObservedObject var localInstrument: LocalInstrumentModel
    @ObservedObject var router: ControlCenterRouter
    @Environment(\.openControlCenter) private var openControlCenter
    @Environment(\.colorScheme) private var colorScheme

    let onDismissPopover: (() -> Void)?
    let onQuit: () -> Void

    private var isDark: Bool { colorScheme == .dark }
    private static let hardwareThumbnail: NSImage? = HardwareCutoutThumbnailCache.shared.thumbnail(
        for: MacHardwareProfile.current.assetName
    )

    var body: some View {
        VStack(alignment: .leading, spacing: DesignMetrics.Spacing.s2) {
            // 本机硬件瓷质状态微卡（自动匹配当前 Mac 型号，使用 88px 下采样缩略图缓存避免 4MB 全图解码）
            HStack(spacing: DesignMetrics.Spacing.s3) {
                hardwareCutoutImage
                    .frame(width: 44, height: 44)
                    .padding(4)
                    .background(CicadaPalette.recessedWell(isDark: isDark))
                    .clipShape(RoundedRectangle(cornerRadius: DesignMetrics.Radius.sm, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: DesignMetrics.Radius.sm, style: .continuous)
                            .strokeBorder(CicadaPalette.hairline(isDark: isDark), lineWidth: 0.8)
                    )

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(statusDotColor)
                            .frame(width: 6, height: 6)
                            .shadow(color: statusDotColor.opacity(0.5), radius: 3)
                        Text(modeHeadline)
                            .font(CicadaTypography.bodyStrong)
                            .foregroundStyle(CicadaPalette.inkPrimary(isDark: isDark))
                    }
                    Text("\(localInstrument.formattedDisplayLeaseDuration) · \(statusDetail)")
                        .font(CicadaTypography.caption)
                        .monospacedDigit()
                        .foregroundStyle(CicadaPalette.inkSecondary(isDark: isDark))
                        .lineLimit(1)
                }
                Spacer()
            }
            .padding(DesignMetrics.Spacing.s3)
            .cicadaGalleryCard(isDark: isDark, cornerRadius: DesignMetrics.Radius.md)

            // 主操作：告警/守护中优先提供一键解除或停止，空闲/幕帘下切换隐私幕帘
            if sentinels.state == .warning || sentinels.state == .running {
                Button {
                    Task {
                        if sentinels.state == .warning {
                            await sentinels.unlock()
                        } else {
                            await sentinels.stop()
                        }
                        await sentinels.refresh()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: sentinels.state == .warning ? "bell.slash.fill" : "shield.slash.fill")
                            .font(.system(size: 12, weight: .semibold))
                        Text(sentinels.state == .warning ? "解除离席告警" : "停止离席守护")
                            .font(CicadaTypography.bodyStrong)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 36)
                    .background(CicadaPalette.crimsonDeep)
                    .foregroundStyle(.white)
                    .clipShape(RoundedRectangle(cornerRadius: DesignMetrics.Radius.sm, style: .continuous))
                }
                .buttonStyle(CicadaTactileButtonStyle(pressedScale: 0.96, hoverScale: 1.01))
            }

            Button {
                onDismissPopover?()
                privacyShield.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: privacyShield.isEngaged ? "eye" : "sparkles")
                        .font(.system(size: 12, weight: .semibold))
                    Text(privacyShield.isEngaged ? "解除幕帘" : "开启幕帘")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(CicadaPrimaryJadeButtonStyle(isDark: isDark, height: 36, cornerRadius: DesignMetrics.Radius.sm))
            .help(privacyShield.isEngaged ? "验证身份后解除幕帘" : "可拨动幕帘查看桌面，不能操作下方窗口")

            // 立即锁屏（⌘⌃Q）
            Button {
                onDismissPopover?()
                privacyShield.onEscalateToSystemLock?()
            } label: {
                HStack(spacing: DesignMetrics.Spacing.s2) {
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 12.5, weight: .semibold))
                    Text("立即锁屏")
                        .font(CicadaTypography.bodyStrong)
                    Spacer()
                    Text("⌘⌃Q")
                        .font(CicadaTypography.caption)
                        .monospacedDigit()
                        .opacity(0.76)
                }
                .padding(.horizontal, DesignMetrics.Spacing.s3)
                .frame(height: 34)
                .background(CicadaPalette.emberMid.opacity(isDark ? 0.16 : 0.10))
                .foregroundStyle(isDark ? CicadaPalette.emberBright : CicadaPalette.emberDeep)
                .clipShape(RoundedRectangle(cornerRadius: DesignMetrics.Radius.sm, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: DesignMetrics.Radius.sm, style: .continuous)
                        .strokeBorder(CicadaPalette.emberMid.opacity(isDark ? 0.30 : 0.22), lineWidth: 1)
                )
            }
            .buttonStyle(CicadaTactileButtonStyle(pressedScale: 0.96, hoverScale: 1.01))

            VStack(spacing: 2) {
                MenuBarButton(icon: "rectangle.split.2x1", title: "控制中心") {
                    openSection(.overview)
                }
                MenuBarButton(icon: "qrcode", title: "设备配对") {
                    openSection(.maintenance)
                }
                MenuBarButton(icon: "slider.horizontal.3", title: "设置") {
                    openSection(.settings)
                }
            }
            .padding(.top, 2)

            Rectangle()
                .fill(CicadaPalette.hairline(isDark: isDark))
                .frame(height: 1)
                .padding(.vertical, 2)

            MenuBarButton(icon: "power", title: "退出应用", tint: CicadaPalette.crimsonAccent(isDark: isDark), textTint: CicadaPalette.crimsonAccent(isDark: isDark)) {
                onQuit()
            }
        }
        .padding(DesignMetrics.Spacing.s3)
        .frame(width: 280)
        .task(id: "menubar-refresh") {
            await sentinels.refresh()
        }
    }

    @ViewBuilder
    private var hardwareCutoutImage: some View {
        if let thumb = Self.hardwareThumbnail {
            Image(nsImage: thumb)
                .resizable()
                .scaledToFit()
        } else {
            Image(MacHardwareProfile.current.assetName, bundle: .module)
                .resizable()
                .scaledToFit()
        }
    }

    private func openSection(_ section: NavSection) {
        if let openControlCenter {
            openControlCenter(section)
        } else {
            router.selection = section
        }
    }

    private var statusDotColor: Color {
        switch sentinels.state {
        case .warning:
            return CicadaPalette.crimsonAccent(isDark: isDark)
        case .running:
            return CicadaPalette.emberMid
        case .idle:
            if privacyShield.isEngaged || localInstrument.isRelayConnected || localInstrument.isLocalNetworkReady {
                return CicadaPalette.jadeAccent(isDark: isDark)
            }
            return CicadaPalette.inkTertiary(isDark: isDark)
        }
    }

    private var modeHeadline: String {
        if sentinels.state == .running || sentinels.state == .warning {
            return sentinels.state.title
        }
        if privacyShield.isEngaged {
            return privacyShield.activeTheme.displayName
        }
        if localInstrument.isContinuousProtectionActive {
            return MacHardwareProfile.current.isDesktop ? "无限防休眠" : "无限防合盖"
        }
        let isAwakeActive = sleepHold.isActive
            || localInstrument.nativePowerAssertionActive
            || localInstrument.activeLeaseRemainingSeconds > 0
        return isAwakeActive ? "保持常亮" : "待命就绪"
    }

    private var statusDetail: String {
        switch sentinels.state {
        case .running:
            return "正在守护"
        case .warning:
            return sentinels.diagnostic?.message ?? "发现异常活动"
        case .idle:
            if privacyShield.isEngaged {
                return privacyShield.inputMode.statusText
            }
            if localInstrument.isRelayConnected {
                if let rtt = localInstrument.relayRttMs {
                    return "远程 \(rtt)ms"
                }
                return "远程已连"
            }
            return localInstrument.isLocalNetworkReady ? "同网就绪" : "未连接"
        }
    }
}

struct MenuBarStatusCard: View {
    let state: SentinelState
    let detail: String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = colorScheme == .dark
        HStack(spacing: DesignMetrics.Spacing.s3) {
            StatusIcon(state: state, size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(state.title)
                    .font(CicadaTypography.bodyStrong)
                    .foregroundStyle(CicadaPalette.inkPrimary(isDark: isDark))
                Text(detail)
                    .font(CicadaTypography.caption)
                    .foregroundStyle(CicadaPalette.inkSecondary(isDark: isDark))
            }
            Spacer()
        }
        .padding(DesignMetrics.Spacing.s3)
        .cicadaGalleryCard(isDark: isDark, cornerRadius: DesignMetrics.Radius.sm)
    }
}

struct MenuBarButton: View {
    let icon: String
    let title: String
    var tint: Color? = nil
    var textTint: Color? = nil
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = colorScheme == .dark
        let resolvedIconTint = tint ?? CicadaPalette.inkSecondary(isDark: isDark)
        let resolvedTextTint = textTint ?? CicadaPalette.inkPrimary(isDark: isDark)

        Button {
            CicadaHaptics.tap()
            action()
        } label: {
            HStack(spacing: DesignMetrics.Spacing.s3) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(resolvedIconTint)
                    .frame(width: 18)
                Text(title)
                    .font(CicadaTypography.bodyStrong)
                    .foregroundStyle(resolvedTextTint)
                Spacer()
            }
            .padding(.horizontal, DesignMetrics.Spacing.s3)
            .frame(height: 32)
            .contentShape(RoundedRectangle(cornerRadius: DesignMetrics.Radius.sm, style: .continuous))
        }
        .buttonStyle(MenuBarButtonStyle(tint: tint ?? CicadaPalette.inkPrimary(isDark: isDark)))
    }
}

struct MenuBarButtonStyle: ButtonStyle {
    var tint: Color = .cicadaTextPrimary

    func makeBody(configuration: Configuration) -> some View {
        MenuBarButtonStyleBody(configuration: configuration, tint: tint)
    }
}

private struct MenuBarButtonStyleBody: View {
    let configuration: ButtonStyle.Configuration
    let tint: Color
    @State private var isHovered = false

    var body: some View {
        configuration.label
            .background(backgroundColor)
            .clipShape(RoundedRectangle(cornerRadius: DesignMetrics.Radius.sm, style: .continuous))
            .animation(.easeOut(duration: 0.1), value: isHovered)
            .onHover { isHovered = $0 }
    }

    private var backgroundColor: Color {
        if configuration.isPressed { return tint.opacity(0.13) }
        return isHovered ? tint.opacity(0.08) : .clear
    }
}

#Preview {
    MenuBarDropdown()
        .environmentObject(AppModel())
        .environmentObject(ControlCenterRouter())
        .padding()
        .background(.cicadaBgSurface)
}
