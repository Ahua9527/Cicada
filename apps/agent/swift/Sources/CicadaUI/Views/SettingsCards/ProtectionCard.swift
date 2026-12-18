import SwiftUI

/// 防护设置卡：3 个触发器 Toggle（合盖/断网/断电）。
struct ProtectionCard: View {
    @ObservedObject var model: ConfigModel

    var body: some View {
        Card(title: "离席守护") {
            VStack(spacing: 0) {
                SettingRow(title: "合盖报警", desc: "锁屏后电脑被合上时立即报警") {
                    Toggle("", isOn: $model.sentry.sentryTriggersLidEnabled)
                        .labelsHidden()
                        .tint(.cicadaAccent)
                }
                SettingRow(title: "断网报警", desc: "锁屏后网络断开时立即报警") {
                    Toggle("", isOn: $model.sentry.sentryTriggersInternetEnabled)
                        .labelsHidden()
                        .tint(.cicadaAccent)
                }
                SettingRow(title: "断电报警", desc: "锁屏后电源拔掉时立即报警") {
                    Toggle("", isOn: $model.sentry.sentryTriggersPowerEnabled)
                        .labelsHidden()
                        .tint(.cicadaAccent)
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
