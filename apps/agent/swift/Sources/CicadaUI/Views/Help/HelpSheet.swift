import SwiftUI

/// 帮助面板：简介 + 可用触发器（编号列表）+ 注意事项（项目符号列表）。
struct HelpSheet: View {
    var body: some View {
        VStack(alignment: .leading, spacing: DesignMetrics.Spacing.s4) {
            Text("离开时防窥保活，有人乱动立即提醒。")
                .font(.subheadline)
                .foregroundStyle(.cicadaTextSecondary)

            Divider()

            HelpSection(title: "报警条件", icon: "bolt.fill") {
                HelpNumberedList(items: [
                    "电脑被合上",
                    "网络被断开",
                    "电源被拔掉",
                ])
            }

            Divider()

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
        .frame(width: 420)
        .background(Color.cicadaBgSurface)
        .clipShape(RoundedRectangle(cornerRadius: DesignMetrics.Radius.lg))
        .overlay(
            RoundedRectangle(cornerRadius: DesignMetrics.Radius.lg)
                .stroke(.cicadaBorder, lineWidth: 1)
        )
    }
}

/// 帮助小节：图标 + 标题 + 内容。
struct HelpSection<Content: View>: View {
    let title: String
    let icon: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: DesignMetrics.Spacing.s3) {
            HStack(spacing: DesignMetrics.Spacing.s2) {
                Image(systemName: icon)
                    .font(.subheadline)
                    .foregroundStyle(.cicadaAccent)
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.cicadaTextPrimary)
            }
            content()
        }
    }
}

/// 编号列表：编号用 accent 色 + monospacedDigit。
struct HelpNumberedList: View {
    let items: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: DesignMetrics.Spacing.s2) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                HStack(alignment: .top, spacing: DesignMetrics.Spacing.s3) {
                    Text("\(index + 1)")
                        .font(.subheadline.weight(.medium).monospacedDigit())
                        .foregroundStyle(.cicadaAccent)
                        .frame(width: 18, alignment: .leading)
                    Text(item)
                        .font(.subheadline)
                        .foregroundStyle(.cicadaTextSecondary)
                }
            }
        }
    }
}

/// 项目符号列表：accent 色圆点。
struct HelpBulletList: View {
    let items: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: DesignMetrics.Spacing.s2) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .top, spacing: DesignMetrics.Spacing.s3) {
                    Circle()
                        .fill(.cicadaAccent)
                        .frame(width: 5, height: 5)
                        .padding(.top, 6)
                    Text(item)
                        .font(.subheadline)
                        .foregroundStyle(.cicadaTextSecondary)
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