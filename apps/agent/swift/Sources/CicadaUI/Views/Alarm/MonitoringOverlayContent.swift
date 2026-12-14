import SwiftUI

/// 警戒非告警态内容层：660×316 切面光学玻璃板 + 熔岩琥珀威慑眼（不含告警原因与停止按钮）。
///
/// 避免监控刚启动但尚未告警时暴露「停止警戒」导致误按中断整次监控。
/// 宿主按 `sentry.isAlrming` 在本视图与 `AlarmOverlayContent` 之间切换。
public struct MonitoringOverlayContent: View {
    public init() {}

    public var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: DesignMetrics.Spacing.s2) {
                HStack(spacing: 7) {
                    Circle()
                        .fill(Color(red: 0.96, green: 0.52, blue: 0.14))
                        .frame(width: 6.5, height: 6.5)
                        .shadow(color: Color(red: 0.96, green: 0.52, blue: 0.14).opacity(0.8), radius: 5)
                    Text("CICADA SENTRY · ARMED")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .tracking(1.4)
                        .foregroundStyle(.white.opacity(0.62))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.white.opacity(0.06))
                .clipShape(Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(0.10), lineWidth: 0.8))

                Spacer()

                VStack(alignment: .leading, spacing: 6) {
                    Text("Cicada 已激活", bundle: .module)
                        .font(.system(size: 28, weight: .heavy))
                        .tracking(-0.4)
                        .foregroundStyle(.white)

                    Text("此 Mac 已联网并正在监控你的行为。", bundle: .module)
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(.white.opacity(0.72))
                }

                Text("合盖、断电或断网将即刻触发告警与录像", bundle: .module)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.42))
                    .padding(.top, 8)
            }
            .padding(32)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)

            // 极细光学分隔丝
            Rectangle()
                .fill(
                    LinearGradient(
                        colors: [.clear, .white.opacity(0.14), .clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .frame(width: 1)
                .padding(.vertical, 28)

            AlarmEye(mode: .armed)
                .padding(.horizontal, 34)
                .accessibilityHidden(true)
        }
        .frame(width: 660, height: 316, alignment: .center)
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
    }
}

#Preview {
    MonitoringOverlayContent()
        .background(Color(red: 0.08, green: 0.07, blue: 0.09).opacity(0.9))
        .clipShape(RoundedRectangle(cornerRadius: 34))
}
