import SwiftUI

/// 帮助面板：简介 + 可用触发器（编号列表）+ 注意事项（项目符号列表）。
struct HelpSheet: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = colorScheme == .dark
        VStack(alignment: .leading, spacing: DesignMetrics.Spacing.s4) {
            Text("离开时防窥保活，有人乱动立即提醒。")
                .font(CicadaTypography.body)
                .foregroundStyle(CicadaPalette.inkSecondary(isDark: isDark))

            Rectangle()
                .fill(CicadaPalette.hairline(isDark: isDark))
                .frame(height: 1)

            HelpSection(title: "报警条件", icon: "bolt.fill") {
                HelpNumberedList(items: [
                    "电脑被合上",
                    "网络被断开",
                    "电源被拔掉",
                ])
            }

            Rectangle()
                .fill(CicadaPalette.hairline(isDark: isDark))
                .frame(height: 1)

            HelpSection(title: "使用提示", icon: "exclamationmark.triangle.fill") {
                HelpBulletList(items: [
                    "开启任一报警条件与通知后即可生效",
                    "锁屏后才会启动离席异常检测",
                    "异常抓拍需要先允许访问相机",
                    "手机通知需要填写有效的推送地址",
                ])
            }
        }
        .padding(DesignMetrics.Spacing.s6)
        .frame(width: 400)
        .background(CicadaPalette.elevatedCard(isDark: isDark))
        .clipShape(RoundedRectangle(cornerRadius: DesignMetrics.Radius.lg, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DesignMetrics.Radius.lg, style: .continuous)
                .strokeBorder(CicadaPalette.hairline(isDark: isDark), lineWidth: 1)
        )
    }
}

/// 帮助小节：图标 + 标题 + 内容。
struct HelpSection<Content: View>: View {
    let title: String
    let icon: String
    @ViewBuilder let content: () -> Content
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = colorScheme == .dark
        VStack(alignment: .leading, spacing: DesignMetrics.Spacing.s3) {
            HStack(spacing: DesignMetrics.Spacing.s2) {
                Image(systemName: icon)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(CicadaPalette.jadeAccent(isDark: isDark))
                Text(title)
                    .font(CicadaTypography.cardTitle)
                    .foregroundStyle(CicadaPalette.inkPrimary(isDark: isDark))
            }
            content()
        }
    }
}

/// 编号列表：编号用高对比翡翠色 + monospacedDigit。
struct HelpNumberedList: View {
    let items: [String]
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = colorScheme == .dark
        VStack(alignment: .leading, spacing: DesignMetrics.Spacing.s2) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                HStack(alignment: .top, spacing: DesignMetrics.Spacing.s3) {
                    Text("\(index + 1)")
                        .font(CicadaTypography.bodyStrong)
                        .monospacedDigit()
                        .foregroundStyle(CicadaPalette.jadeAccent(isDark: isDark))
                        .frame(width: 18, alignment: .leading)
                    Text(item)
                        .font(CicadaTypography.body)
                        .foregroundStyle(CicadaPalette.inkSecondary(isDark: isDark))
                }
            }
        }
    }
}

/// 项目符号列表：高对比翡翠色圆点。
struct HelpBulletList: View {
    let items: [String]
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = colorScheme == .dark
        VStack(alignment: .leading, spacing: DesignMetrics.Spacing.s2) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .top, spacing: DesignMetrics.Spacing.s3) {
                    Circle()
                        .fill(CicadaPalette.jadeAccent(isDark: isDark))
                        .frame(width: 5, height: 5)
                        .padding(.top, 6)
                    Text(item)
                        .font(CicadaTypography.body)
                        .foregroundStyle(CicadaPalette.inkSecondary(isDark: isDark))
                }
            }
        }
    }
}

#Preview {
    HelpSheet()
        .padding()
        .background(.cicadaBgBase)
}
