import SwiftUI

/// 警戒告警态左侧文字区：热力绯红状态标签 + 标题 + 触发原因 + 描述 + 停止按钮。
struct AlarmLeftPanel: View {
    let reason: String
    let onStop: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DesignMetrics.Spacing.s2) {
            HStack(spacing: 7) {
                Circle()
                    .fill(Color(red: 1.0, green: 0.32, blue: 0.28))
                    .frame(width: 7, height: 7)
                    .shadow(color: Color.red.opacity(0.9), radius: 6)
                Text("CICADA SENTRY · ALARMING")
                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    .tracking(1.3)
                    .foregroundStyle(.white.opacity(0.88))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color.red.opacity(0.28))
            .clipShape(Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.24), lineWidth: 0.8))

            Spacer()

            VStack(alignment: .leading, spacing: 6) {
                Text("Cicada 警戒已触发", bundle: .module)
                    .font(.system(size: 27, weight: .heavy))
                    .tracking(-0.4)
                    .foregroundStyle(.white)

                if !reason.isEmpty {
                    Text(reason)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color(red: 1.0, green: 0.86, blue: 0.78))
                }

                Text("此 Mac 已联网并正在监控你的行为。", bundle: .module)
                    .font(.system(size: 13.5))
                    .foregroundStyle(.white.opacity(0.76))
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(alertSummary)

            Button(action: onStop) {
                Label(String(localized: "停止警戒", bundle: .module), systemImage: "stop.fill")
            }
            .buttonStyle(AlarmStopButtonStyle())
            .padding(.top, 10)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var alertSummary: String {
        let title = String(localized: "Cicada 警戒已触发", bundle: .module)
        return reason.isEmpty ? title : "\(title)：\(reason)"
    }
}

private struct AlarmStopButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .background(.white.opacity(configuration.isPressed ? 0.78 : 0.94))
            .foregroundStyle(Color(red: 0.08, green: 0.08, blue: 0.10))
            .clipShape(Capsule())
            .overlay(
                Capsule()
                    .stroke(Color.red.opacity(0.55), lineWidth: 1.2)
            )
            .shadow(color: .black.opacity(0.26), radius: 10, y: 4)
    }
}

#Preview {
    AlarmLeftPanel(reason: "合上盖子") {}
        .frame(width: 390, height: 316)
        .background(Color.black.opacity(0.7))
        .preferredColorScheme(.dark)
}
