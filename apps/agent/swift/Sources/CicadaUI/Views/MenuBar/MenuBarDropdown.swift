import SwiftUI

/// 280pt 画廊极简菜单栏下拉：本机硬件状态卡 + 一键拉起/拉开隐私幕帘 + 立即系统锁屏 + 配对码 + 打开控制仪 + 退出。
public struct MenuBarDropdown: View {
    @EnvironmentObject var appModel: AppModel
    @EnvironmentObject var router: ControlCenterRouter
    @Environment(\.openControlCenter) private var openControlCenter
    @Environment(\.colorScheme) private var colorScheme

    public var onQuit: () -> Void

    public init(onQuit: @escaping () -> Void = { exit(0) }) {
        self.onQuit = onQuit
    }

    private var isDark: Bool { colorScheme == .dark }

    public var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            // 本机硬件状态微卡（自动匹配当前 Mac 型号）
            HStack(spacing: 10) {
                Image(MacHardwareProfile.current.assetName, bundle: .module)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 44, height: 44)
                    .padding(3)
                    .background(isDark ? Color(red: 0.10, green: 0.11, blue: 0.14) : Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text(modeHeadline)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.cicadaTextPrimary)
                    Text("\(appModel.localInstrument.formattedLeaseDuration) · \(statusDetail)")
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(.cicadaTextTertiary)
                        .lineLimit(1)
                }
                Spacer()
            }
            .padding(10)
            .background(Color.cicadaBgSurface2)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(.cicadaBorderSubtle, lineWidth: 1)
            )

            // 主操作：一键开启 / 解除隐私幕帘（蝉翼翡翠青主按钮 + 微交互）
            Button {
                appModel.privacyShield.toggle()
            } label: {
                Text(appModel.privacyShield.isEngaged ? "解除幕帘" : "开启幕帘")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(CicadaPrimaryJadeButtonStyle(isDark: isDark, height: 36, cornerRadius: 12))

            // 立即锁屏（⌘⌃Q）
            Button {
                appModel.privacyShield.disengage()
                appModel.privacyShield.onEscalateToSystemLock?()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "lock.shield")
                        .font(.system(size: 12.5, weight: .semibold))
                    Text("立即锁屏")
                        .font(.system(size: 12.5, weight: .semibold))
                    Spacer()
                    Text("⌘⌃Q")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .opacity(0.72)
                }
                .padding(.horizontal, 10)
                .frame(height: 34)
                .background(CicadaPalette.emberMid.opacity(0.11))
                .foregroundStyle(isDark ? CicadaPalette.emberBright : CicadaPalette.emberDeep)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(CicadaPalette.emberMid.opacity(0.22), lineWidth: 1)
                )
            }
            .buttonStyle(CicadaTactileButtonStyle(pressedScale: 0.96, hoverScale: 1.01))

            MenuBarButton(icon: "qrcode", title: "设备配对") {
                openSection(.maintenance)
            }
            MenuBarButton(icon: "rectangle.split.2x1", title: "控制中心") {
                openSection(.overview)
            }
            MenuBarButton(icon: "wifi", title: "连接设置") {
                openSection(.settings)
            }

            Divider()

            MenuBarButton(icon: "arrow.right.square", title: "退出应用", tint: .cicadaDanger) {
                onQuit()
            }
        }
        .padding(10)
        .frame(width: 280)
        .task(id: "menubar-refresh") {
            await appModel.sentinels.refresh()
        }
    }

    private func openSection(_ section: NavSection) {
        if let openControlCenter {
            openControlCenter(section)
        } else {
            router.selection = section
        }
    }

    private var modeHeadline: String {
        if appModel.sentinels.state == .running || appModel.sentinels.state == .warning {
            return appModel.sentinels.state.title
        }
        return appModel.privacyShield.isEngaged ? appModel.privacyShield.activeTheme.displayName : "保持常亮"
    }

    private var statusDetail: String {
        switch appModel.sentinels.state {
        case .running:
            return "正在守护"
        case .warning:
            return appModel.sentinels.diagnostic?.message ?? "发现异常活动"
        case .idle:
            if appModel.privacyShield.isEngaged {
                return "屏幕防窥中"
            }
            if appModel.localInstrument.isRelayConnected {
                if let rtt = appModel.localInstrument.relayRttMs {
                    return "远程 \(rtt)ms"
                }
                return "远程已连"
            }
            return appModel.localInstrument.bonjourEnabled ? "同网就绪" : "未连接"
        }
    }
}

struct MenuBarStatusCard: View {
    let state: SentinelState
    let detail: String

    var body: some View {
        HStack(spacing: DesignMetrics.Spacing.s3) {
            StatusIcon(state: state, size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(state.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.cicadaTextPrimary)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.cicadaTextTertiary)
            }
            Spacer()
        }
        .padding(DesignMetrics.Spacing.s3)
        .background(Color.cicadaBgSurface2)
        .clipShape(RoundedRectangle(cornerRadius: DesignMetrics.Radius.md))
        .overlay(
            RoundedRectangle(cornerRadius: DesignMetrics.Radius.md)
                .stroke(.cicadaBorderSubtle, lineWidth: 1)
        )
    }
}

struct MenuBarButton: View {
    let icon: String
    let title: String
    var tint: Color = .cicadaTextPrimary
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: DesignMetrics.Spacing.s3) {
                Image(systemName: icon)
                    .font(.system(size: 13))
                    .foregroundStyle(tint)
                    .frame(width: 18)
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.cicadaTextPrimary)
                Spacer()
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(MenuBarButtonStyle(tint: tint))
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
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .animation(.easeOut(duration: 0.1), value: isHovered)
            .onHover { isHovered = $0 }
    }

    private var backgroundColor: Color {
        if configuration.isPressed { return tint.opacity(0.12) }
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
