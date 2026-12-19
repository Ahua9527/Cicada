import SwiftUI

/// Pane 顶部标题 + 副标题 + 右侧帮助按钮。
struct PaneHeader<Trailing: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder let trailing: () -> Trailing
    @Environment(\.colorScheme) private var colorScheme

    init(title: String, subtitle: String, @ViewBuilder trailing: @escaping () -> Trailing) {
        self.title = title
        self.subtitle = subtitle
        self.trailing = trailing
    }

    var body: some View {
        let isDark = colorScheme == .dark
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: DesignMetrics.Spacing.s1) {
                Text(title)
                    .font(CicadaTypography.sectionTitle)
                    .tracking(-0.3)
                    .foregroundStyle(CicadaPalette.inkPrimary(isDark: isDark))
                Text(subtitle)
                    .font(CicadaTypography.body)
                    .foregroundStyle(CicadaPalette.inkSecondary(isDark: isDark))
            }
            Spacer()
            trailing()
        }
    }
}

/// 帮助圆钮（统一使用圆形陶瓷图标样式）。
struct HelpButton: View {
    var action: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    init(action: @escaping () -> Void = {}) {
        self.action = action
    }

    var body: some View {
        let isDark = colorScheme == .dark
        Button(action: action) {
            Image(systemName: "questionmark")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(CicadaPalette.inkSecondary(isDark: isDark))
        }
        .buttonStyle(CicadaIconCircleButtonStyle(size: 30, isDark: isDark))
        .accessibilityLabel(String(localized: "帮助", bundle: .module))
    }
}

#Preview {
    PaneHeader(title: "Cicada 控制中心", subtitle: "状态、控制与配置的统一入口") {
        HelpButton()
    }
    .padding()
    .background(.cicadaBgSurface)
    .frame(width: 500)
}
