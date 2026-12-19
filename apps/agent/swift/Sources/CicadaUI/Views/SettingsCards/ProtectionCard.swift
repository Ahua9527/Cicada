import SwiftUI

/// 防护设置卡：3 个触发器流体开关（合盖/断网/断电）。
struct ProtectionCard: View {
    @ObservedObject var model: ConfigModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = colorScheme == .dark
        Card(title: "离席守护") {
            VStack(spacing: 0) {
                SettingRow(title: "合盖报警", desc: "锁屏后电脑被合上时立即报警") {
                    CicadaFluidToggle(
                        isOn: $model.sentry.sentryTriggersLidEnabled,
                        isDark: isDark,
                        width: 48,
                        height: 26
                    )
                }
                SettingRow(title: "断网报警", desc: "锁屏后网络断开时立即报警") {
                    CicadaFluidToggle(
                        isOn: $model.sentry.sentryTriggersInternetEnabled,
                        isDark: isDark,
                        width: 48,
                        height: 26
                    )
                }
                SettingRow(title: "断电报警", desc: "锁屏后电源拔掉时立即报警", showDivider: false) {
                    CicadaFluidToggle(
                        isOn: $model.sentry.sentryTriggersPowerEnabled,
                        isDark: isDark,
                        width: 48,
                        height: 26
                    )
                }
            }
        }
    }
}

#Preview {
    ProtectionCard(model: ConfigModel())
        .padding()
        .background(.cicadaBgSurface)
        .frame(width: 500)
}
