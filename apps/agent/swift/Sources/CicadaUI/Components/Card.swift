import SwiftUI

/// 通用瓷质画廊容器卡片，供设置、维护区复用。
struct Card<Header: View, Content: View>: View {
    let title: String
    @ViewBuilder let trailing: Header
    @ViewBuilder let content: () -> Content
    @Environment(\.colorScheme) private var colorScheme

    init(title: String, @ViewBuilder trailing: () -> Header, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.trailing = trailing()
        self.content = content
    }

    /// 无 header（trailing）时的便捷构造，避免调用点写 `Card(title:) { EmptyView() }`。
    init(title: String, @ViewBuilder content: @escaping () -> Content) where Header == EmptyView {
        self.title = title
        self.trailing = EmptyView()
        self.content = content
    }

    var body: some View {
        let isDark = colorScheme == .dark
        VStack(alignment: .leading, spacing: DesignMetrics.Spacing.s4) {
            HStack(alignment: .center) {
                Text(title)
                    .font(CicadaTypography.cardTitle)
                    .foregroundStyle(CicadaPalette.inkPrimary(isDark: isDark))
                Spacer()
                trailing
            }
            content()
        }
        .padding(DesignMetrics.Spacing.s5)
        .cicadaGalleryCard(isDark: isDark, cornerRadius: DesignMetrics.Radius.lg)
    }
}

#Preview {
    Card(title: "触发器") {
        VStack(alignment: .leading, spacing: 8) {
            Text("合盖触发")
                .font(CicadaTypography.body)
            Text("电源断开触发")
                .font(CicadaTypography.body)
        }
    }
    .padding()
    .background(.cicadaBgSurface)
    .frame(width: 400)
}
