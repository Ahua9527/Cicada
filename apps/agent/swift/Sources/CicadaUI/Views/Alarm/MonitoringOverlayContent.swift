import SwiftUI

/// 警戒非告警态内容层：660×316 切面光学玻璃板 + 熔岩琥珀威慑眼（不含告警原因与停止按钮）。
///
/// 避免监控刚启动但尚未告警时暴露「停止警戒」导致误按中断整次监控。
/// 宿主按 `sentry.isAlrming` 在本视图与 `AlarmOverlayContent` 之间切换。
public struct MonitoringOverlayContent: View {
    public let triggersSummary: String

    public init(triggersSummary: String = "断电或断网将立即报警") {
        self.triggersSummary = triggersSummary
    }

    public var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: DesignMetrics.Spacing.s2) {
                HStack(spacing: 7) {
                    Circle()
                        .fill(CicadaPalette.emberBright)
                        .frame(width: 6.5, height: 6.5)
                        .shadow(color: CicadaPalette.emberMid.opacity(0.85), radius: 5)
                    Text("离席守护")
                        .font(CicadaTypography.caption)
                        .tracking(0.6)
                        .foregroundStyle(.white.opacity(0.78))
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(.white.opacity(0.07))
                .clipShape(Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(0.12), lineWidth: 0.8))

                Spacer()

                VStack(alignment: .leading, spacing: 6) {
                    Text("正在守护")
                        .font(.system(size: 28, weight: .bold))
                        .tracking(-0.5)
                        .foregroundStyle(.white)

                    Text("电脑已锁定，正在守护现场安全。")
                        .font(CicadaTypography.body)
                        .foregroundStyle(.white.opacity(0.76))
                }

                Text(triggersSummary)
                    .font(CicadaTypography.caption)
                    .foregroundStyle(.white.opacity(0.56))
                    .padding(.top, DesignMetrics.Spacing.s2)
            }
            .padding(DesignMetrics.Spacing.s8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)

            // 极细光学分隔丝
            Rectangle()
                .fill(
                    LinearGradient(
                        colors: [.clear, .white.opacity(0.16), .clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .frame(width: 1)
                .padding(.vertical, DesignMetrics.Spacing.s7)

            AlarmEye(mode: .armed)
                .padding(.horizontal, DesignMetrics.Spacing.s8)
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
        .clipShape(RoundedRectangle(cornerRadius: 34, style: .continuous))
}
