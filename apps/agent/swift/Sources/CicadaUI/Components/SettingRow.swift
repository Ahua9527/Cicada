import SwiftUI

/// 行式配置项（左标题+描述，右控件）。
struct SettingRow<Control: View>: View {
    let title: String
    let desc: String
    var showDivider: Bool = true
    @ViewBuilder let control: () -> Control
    @Environment(\.colorScheme) private var colorScheme

    init(
        title: String,
        desc: String,
        showDivider: Bool = true,
        @ViewBuilder control: @escaping () -> Control
    ) {
        self.title = title
        self.desc = desc
        self.showDivider = showDivider
        self.control = control
    }

    var body: some View {
        let isDark = colorScheme == .dark
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(CicadaTypography.bodyStrong)
                    .foregroundStyle(CicadaPalette.inkPrimary(isDark: isDark))
                Text(desc)
                    .font(CicadaTypography.caption)
                    .foregroundStyle(CicadaPalette.inkSecondary(isDark: isDark))
            }
            .accessibilityHidden(true)
            Spacer(minLength: DesignMetrics.Spacing.s6)
            control()
                .accessibilityLabel(Text(title))
                .accessibilityHint(Text(desc))
        }
        .padding(.vertical, DesignMetrics.Spacing.s3)
        .overlay(alignment: .bottom) {
            if showDivider {
                Rectangle()
                    .fill(CicadaPalette.hairline(isDark: isDark))
                    .frame(height: 1)
            }
        }
    }
}

#Preview {
    VStack(spacing: 0) {
        SettingRow(title: "合盖触发", desc: "检测到 MacBook 合盖时触发警戒") {
            Toggle("", isOn: .constant(true)).labelsHidden().tint(.cicadaAccent)
        }
        SettingRow(title: "Bark 通知", desc: "通过 Bark 推送警戒通知", showDivider: false) {
            Toggle("", isOn: .constant(false)).labelsHidden().tint(.cicadaAccent)
        }
    }
    .padding()
    .background(.cicadaBgSurface2)
    .frame(width: 400)
}
