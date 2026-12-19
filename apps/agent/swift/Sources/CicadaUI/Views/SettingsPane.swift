import SwiftUI

/// 设置页：PaneHeader + 瓷白石英分段条 + 4 个瓷质卡片（按 tab 切换）。
struct SettingsPane: View {
    @SceneStorage("settings.tab") private var tab: SettingsTab = .connection
    @EnvironmentObject var appModel: AppModel
    @EnvironmentObject var router: ControlCenterRouter
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showHelp = false

    var body: some View {
        let isDark = colorScheme == .dark
        ScrollView {
            VStack(alignment: .leading, spacing: DesignMetrics.Spacing.s5) {
                PaneHeader(
                    title: "更多设置",
                    subtitle: "连接、守护、通知与抓拍设置",
                    trailing: {
                        HelpButton { showHelp = true }
                            .popover(isPresented: $showHelp, arrowEdge: .top) { HelpSheet() }
                    }
                )
                SettingsTabBar(selection: $tab)
                if let sentrySaveError {
                    HStack(spacing: DesignMetrics.Spacing.s3) {
                        InlineMessage(
                            kind: .err,
                            text: String(localized: "保存失败：", bundle: .module) + sentrySaveError
                        )
                        Button(String(localized: "重试", bundle: .module)) {
                            Task { await appModel.config.retrySentrySave() }
                        }
                        .buttonStyle(GhostButtonStyle())
                    }
                    .transition(sentrySaveErrorTransition)
                }
                Group {
                    switch tab {
                    case .connection: ConnectionCard(model: appModel.config)
                    case .protection: ProtectionCard(model: appModel.config)
                    case .alerts:     AlertsCard(model: appModel.config)
                    case .recording:  RecordingCard(model: appModel.config)
                    }
                }
                .transition(.opacity)
            }
            .animation(.easeOut(duration: 0.2), value: sentrySaveError)
            .padding(DesignMetrics.Spacing.s6)
        }
        .background(CicadaPalette.canvas(isDark: isDark))
        .onAppear { consumePendingTab() }
        .onChange(of: router.pendingSettingsTab) { _ in consumePendingTab() }
    }

    private var sentrySaveError: String? {
        guard case let .err(error) = appModel.config.sentrySaveState else { return nil }
        return error
    }

    private var sentrySaveErrorTransition: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top))
    }

    /// 消费一次性子页路由命令。
    private func consumePendingTab() {
        guard let pending = router.pendingSettingsTab else { return }
        tab = pending
        router.pendingSettingsTab = nil
    }
}

/// 设置页子导航 Tab 枚举。public：供 `ControlCenterRouter.pendingSettingsTab` 与宿主路由使用。
public enum SettingsTab: String, CaseIterable, Hashable {
    case connection
    case protection
    case alerts
    case recording

    var title: String {
        switch self {
        case .connection: return "连接"
        case .protection: return "守护"
        case .alerts:     return "通知"
        case .recording:  return "抓拍"
        }
    }

    var systemImage: String {
        switch self {
        case .connection: return "network"
        case .protection: return "shield"
        case .alerts:     return "bell"
        case .recording:  return "camera"
        }
    }

    var activeSystemImage: String {
        switch self {
        case .connection: return "network"
        case .protection: return "shield.fill"
        case .alerts:     return "bell.fill"
        case .recording:  return "camera.fill"
        }
    }
}

/// 统一使用瓷白石英液态玻璃分段胶囊，与主控台保持 100% 视觉同源。
struct SettingsTabBar: View {
    @Binding var selection: SettingsTab
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        CicadaGlassSegmentedControl(
            options: SettingsTab.allCases.map {
                CicadaSegmentOption(
                    value: $0,
                    title: $0.title,
                    systemImage: $0.systemImage,
                    activeSystemImage: $0.activeSystemImage
                )
            },
            selection: $selection,
            height: 38,
            isDark: colorScheme == .dark
        )
        .frame(maxWidth: 360)
    }
}

#Preview {
    SettingsPane()
        .environmentObject(AppModel())
        .environmentObject(ControlCenterRouter())
        .frame(width: 640, height: 600)
}
