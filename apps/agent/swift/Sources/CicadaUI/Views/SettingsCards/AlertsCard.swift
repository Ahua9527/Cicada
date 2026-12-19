import SwiftUI

/// 告警设置卡：声音流体开关 + Bark 通知流体开关 + Bark Endpoint 输入。
struct AlertsCard: View {
    @ObservedObject var model: ConfigModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = colorScheme == .dark
        Card(title: "异常通知") {
            VStack(alignment: .leading, spacing: 0) {
                SettingRow(title: "警报音效", desc: "检测到异常时播放警示音") {
                    CicadaFluidToggle(
                        isOn: $model.sentry.sentryAlarmsSoundsEnabled,
                        isDark: isDark,
                        width: 48,
                        height: 26
                    )
                }
                SettingRow(title: "推送通知", desc: "检测到异常时发通知到手机", showDivider: false) {
                    CicadaFluidToggle(
                        isOn: barkEnabledBinding,
                        isDark: isDark,
                        width: 48,
                        height: 26
                    )
                }
                CicadaTextField(
                    title: "推送地址",
                    text: $model.sentry.sentryNotificationConfigBark.endpoint,
                    hint: "填写手机 Bark 推送地址，例如 https://api.day.app/xxx"
                )
                .padding(.top, DesignMetrics.Spacing.s3)
            }
        }
    }

    /// 把 NotificationType != .none 映射成 Bool 绑定。
    private var barkEnabledBinding: Binding<Bool> {
        Binding(
            get: { model.sentry.sentryAlarmsNotificationType != .none },
            set: { newValue in
                model.sentry.sentryAlarmsNotificationType = newValue ? .bark : .none
            }
        )
    }
}

#Preview {
    AlertsCard(model: ConfigModel())
        .padding()
        .background(.cicadaBgSurface)
        .frame(width: 500)
}
