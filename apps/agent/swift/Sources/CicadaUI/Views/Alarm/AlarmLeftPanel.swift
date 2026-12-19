import SwiftUI

/// 警戒告警态左侧文字区：热力绯红状态标签 + 标题 + 触发原因 + 描述 + 停止按钮。
struct AlarmLeftPanel: View {
    let reason: String
    let onStop: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DesignMetrics.Spacing.s2) {
            HStack(spacing: 7) {
                Circle()
                    .fill(CicadaPalette.crimsonBright)
                    .frame(width: 7, height: 7)
                    .shadow(color: CicadaPalette.crimsonMid.opacity(0.9), radius: 6)
                Text("异常警报")
                    .font(CicadaTypography.caption)
                    .tracking(0.6)
                    .foregroundStyle(.white.opacity(0.94))
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .background(CicadaPalette.crimsonMid.opacity(0.32))
            .clipShape(Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.24), lineWidth: 0.8))

            Spacer()

            VStack(alignment: .leading, spacing: 6) {
                Text("发现异常")
                    .font(.system(size: 28, weight: .bold))
                    .tracking(-0.5)
                    .foregroundStyle(.white)

                if !reason.isEmpty {
                    Text(reason)
                        .font(CicadaTypography.cardTitle)
                        .foregroundStyle(Color(red: 1.0, green: 0.86, blue: 0.78))
                }

                Text("已记录本次异常并发送提醒。")
                    .font(CicadaTypography.body)
                    .foregroundStyle(.white.opacity(0.80))
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(alertSummary)

            Button(action: onStop) {
                Label("解除警报", systemImage: "stop.fill")
            }
            .buttonStyle(AlarmStopButtonStyle())
            .padding(.top, DesignMetrics.Spacing.s3)
        }
        .padding(DesignMetrics.Spacing.s8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var alertSummary: String {
        let title = "发现异常"
        return reason.isEmpty ? title : "\(title)：\(reason)"
    }
}

private struct AlarmStopButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        AlarmStopButtonBody(configuration: configuration)
    }

    private struct AlarmStopButtonBody: View {
        let configuration: Configuration
        @State private var isHovered = false
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            configuration.label
                .font(CicadaTypography.bodyStrong)
                .padding(.horizontal, DesignMetrics.Spacing.s5)
                .frame(height: 40)
                .background(.white.opacity(configuration.isPressed ? 0.82 : (isHovered ? 1.0 : 0.94)))
                .foregroundStyle(CicadaPalette.inkPrimary(isDark: false))
                .clipShape(Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(CicadaPalette.crimsonMid.opacity(isHovered ? 0.65 : 0.45), lineWidth: 1.2)
                )
                .shadow(color: .black.opacity(0.28), radius: isHovered ? 14 : 10, y: 4)
                .scaleEffect(configuration.isPressed ? 0.955 : (isHovered ? 1.02 : 1.0))
                .animation(
                    reduceMotion ? .easeOut(duration: 0.1) : .spring(response: 0.22, dampingFraction: 0.66),
                    value: configuration.isPressed
                )
                .animation(.easeOut(duration: 0.14), value: isHovered)
                .onHover { isHovered = $0 }
                .onChange(of: configuration.isPressed) { pressed in
                    if pressed { CicadaHaptics.confirm() }
                }
        }
    }
}

#Preview {
    AlarmLeftPanel(reason: "合上盖子") {}
        .frame(width: 390, height: 316)
        .background(Color.black.opacity(0.7))
        .preferredColorScheme(.dark)
}
