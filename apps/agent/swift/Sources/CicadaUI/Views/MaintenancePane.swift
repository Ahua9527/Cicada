import SwiftUI

/// 维护页：运行时 / 文件夹 / SleepHold 状态 / 诊断 四个 Card。
///
/// 开机自启项、界面语言与「运行启动检查」按钮通过 `@Environment` 注入宿主行为：
/// - `launchAtLoginToggle`：宿主注入真实 `LaunchAtLogin.Toggle`（写 SMLoginItemSetEnabled）。
///   库默认占位仅写 `@AppStorage("launchAtLogin")`，不真正注册自启。
/// - `interfaceLanguageStore`：宿主注入 `InterfaceLanguageStore.shared`，回退到
///   `@AppStorage("app.interfaceLanguage")`。
/// - `runStartupChecks`：宿主注入 `AppDelegate.runStartupChecks()` 走启动诊断链路。
///   `nil`（库默认）时回退到 `appModel.refreshAll()` 刷新 IPC 快照。
/// - `folderActions`：`FolderGrid` 的按钮行为（见 FolderGrid.swift）。
struct MaintenancePane: View {
    @EnvironmentObject var appModel: AppModel
    @Environment(\.launchAtLoginToggle) private var launchAtLoginToggle
    @Environment(\.interfaceLanguageStore) private var languageStore
    @Environment(\.runStartupChecks) private var runStartupChecks
    @Environment(\.sleepHoldInstallCommand) private var sleepHoldInstallCommand
    @Environment(\.launchSleepHoldInstaller) private var launchSleepHoldInstaller
    @Environment(\.openSetupGuide) private var openSetupGuide
    @Environment(\.copyTextToPasteboard) private var copyTextToPasteboard
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("app.interfaceLanguage") private var fallbackInterfaceLanguage: String = "auto"
    @State private var showHelp = false

    var body: some View {
        let isDark = colorScheme == .dark
        ScrollView {
            VStack(alignment: .leading, spacing: DesignMetrics.Spacing.s5) {
                PaneHeader(
                    title: "系统维护",
                    subtitle: "开机启动、本地文件与服务状态",
                    trailing: {
                        HelpButton { showHelp = true }
                            .popover(isPresented: $showHelp, arrowEdge: .top) { HelpSheet() }
                    }
                )

                Card(title: "通用设置") {
                    VStack(spacing: 0) {
                        SettingRow(title: "开机启动", desc: "登录电脑时自动启动应用与服务") {
                            launchAtLoginToggle.makeView()
                        }
                        if let languageStore {
                            StoreDrivenLanguageRow(store: languageStore)
                        } else {
                            InterfaceLanguageRow(interfaceLanguage: $fallbackInterfaceLanguage)
                        }
                    }
                }

                Card(title: "本地文件") {
                    FolderGrid()
                }

                Card(title: "唤醒服务") {
                    SleepHoldCells(model: appModel.sleepHold)
                    Group {
                        if let d = appModel.sleepHold.diagnostic {
                            DiagnosticStrip(diag: d)
                                .id(d.motionKey)
                                .transition(diagnosticTransition)
                        }
                    }
                    .animation(.easeOut(duration: 0.2), value: appModel.sleepHold.diagnostic?.motionKey)

                    if let recoveryAction = appModel.sleepHold.recoveryAction {
                        SettingRow(
                            title: recoveryAction == .install
                                ? "开启服务"
                                : "修复服务",
                            desc: launchSleepHoldInstaller != nil
                                ? "一键开启后台唤醒服务，无需复杂操作"
                                : (recoveryAction == .install
                                    ? "复制下方命令在终端执行即可开启"
                                    : "服务暂未响应，可在终端执行命令修复"),
                            showDivider: false
                        ) {
                            if let launchSleepHoldInstaller {
                                Button("一键开启") {
                                    let outcome = launchSleepHoldInstaller()
                                    switch outcome {
                                    case .enabled:
                                        Task { await appModel.sleepHold.refresh() }
                                    case .requiresApproval:
                                        openSetupGuide?()
                                    case .failed:
                                        openSetupGuide?()
                                    }
                                }
                                .buttonStyle(PrimaryButtonStyle())
                            } else if let copyTextToPasteboard {
                                Button("复制命令") {
                                    copyTextToPasteboard(sleepHoldInstallCommand)
                                }
                                .buttonStyle(PrimaryButtonStyle())
                            }
                        }
                        if launchSleepHoldInstaller == nil {
                            Text(sleepHoldInstallCommand)
                                .font(CicadaTypography.code)
                                .foregroundStyle(CicadaPalette.inkSecondary(isDark: isDark))
                                .textSelection(.enabled)
                                .padding(.horizontal, DesignMetrics.Spacing.s3)
                                .padding(.vertical, DesignMetrics.Spacing.s2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(CicadaPalette.recessedWell(isDark: isDark))
                                .clipShape(RoundedRectangle(cornerRadius: DesignMetrics.Radius.sm, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: DesignMetrics.Radius.sm, style: .continuous)
                                        .strokeBorder(CicadaPalette.hairline(isDark: isDark), lineWidth: 1)
                                )
                                .accessibilityLabel(sleepHoldInstallCommand)
                        }
                    }
                }

                Card(title: "状态检查") {
                    Button("立即检查") {
                        if let runStartupChecks {
                            runStartupChecks()
                        } else {
                            Task { await appModel.refreshAll() }
                        }
                    }
                    .buttonStyle(PrimaryButtonStyle())
                } content: {
                    Group {
                        if let d = appModel.startupDiagnostic {
                            DiagnosticStrip(diag: d)
                                .id(d.motionKey)
                                .transition(diagnosticTransition)
                        } else {
                            HStack(spacing: DesignMetrics.Spacing.s2) {
                                Circle()
                                    .fill(CicadaPalette.jadeAccent(isDark: isDark))
                                    .frame(width: 6, height: 6)
                                Text("当前一切正常")
                                    .font(CicadaTypography.caption)
                                    .foregroundStyle(CicadaPalette.inkSecondary(isDark: isDark))
                            }
                        }
                    }
                    .animation(.easeOut(duration: 0.2), value: appModel.startupDiagnostic?.motionKey)
                }
            }
            .padding(DesignMetrics.Spacing.s6)
        }
        .background(CicadaPalette.canvas(isDark: isDark))
    }

    private var diagnosticTransition: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top))
    }

}

private struct StoreDrivenLanguageRow: View {
    @ObservedObject var store: InterfaceLanguageStore

    var body: some View {
        InterfaceLanguageRow(interfaceLanguage: $store.interfaceLanguage)
    }
}

private struct InterfaceLanguageRow: View {
    @Binding var interfaceLanguage: String

    var body: some View {
        SettingRow(
            title: "界面语言",
            desc: "切换应用显示语言",
            showDivider: false
        ) {
            Picker("", selection: $interfaceLanguage) {
                Text(String(localized: "跟随系统", bundle: .module)).tag("auto")
                Text(String(localized: "简体中文", bundle: .module)).tag("zh-Hans")
                Text("English").tag("en")
            }
            .labelsHidden()
            .frame(width: 140)
        }
    }
}

#Preview {
    MaintenancePane()
        .environmentObject(AppModel())
        .frame(width: 640, height: 600)
}
