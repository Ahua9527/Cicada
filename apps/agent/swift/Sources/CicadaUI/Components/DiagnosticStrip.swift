import SwiftUI

/// 语义告警条（支持 `.warn` 琥珀与 `.danger` 绯红），仅在 `diagnostic != nil` 时出现。
struct DiagnosticStrip: View {
    let diag: Diagnostic
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = colorScheme == .dark
        let tint: Color = diag.level == .danger
            ? CicadaPalette.crimsonAccent(isDark: isDark)
            : CicadaPalette.amberAccent(isDark: isDark)
        let shape = RoundedRectangle(cornerRadius: DesignMetrics.Radius.sm, style: .continuous)

        HStack(alignment: .top, spacing: DesignMetrics.Spacing.s3) {
            Image(systemName: diag.level == .danger ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(tint)
                .padding(.top, 1)
            Text(diag.message)
                .font(CicadaTypography.caption)
                .foregroundStyle(tint)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
        }
        .padding(.horizontal, DesignMetrics.Spacing.s4)
        .padding(.vertical, DesignMetrics.Spacing.s3)
        .background(tint.opacity(isDark ? 0.14 : 0.09))
        .clipShape(shape)
        .overlay(shape.strokeBorder(tint.opacity(0.28), lineWidth: 1))
    }
}

#Preview {
    VStack(spacing: 12) {
        DiagnosticStrip(diag: Diagnostic(level: .warn, message: "检测到异常活动：合盖触发器已激活"))
        DiagnosticStrip(diag: Diagnostic(level: .danger, message: "警戒已触发：电源断开"))
    }
    .padding()
    .background(.cicadaBgSurface)
    .frame(width: 400)
}
