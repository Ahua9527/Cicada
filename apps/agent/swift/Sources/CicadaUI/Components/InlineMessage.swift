import SwiftUI

/// 内联状态消息（ok / err），连续曲率胶囊感微提示。
struct InlineMessage: View {
    enum Kind { case ok, err }
    let kind: Kind
    let text: String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = colorScheme == .dark
        let color: Color = kind == .ok
            ? CicadaPalette.jadeAccent(isDark: isDark)
            : CicadaPalette.crimsonAccent(isDark: isDark)
        let shape = RoundedRectangle(cornerRadius: DesignMetrics.Radius.xs, style: .continuous)

        HStack(spacing: DesignMetrics.Spacing.s2) {
            Image(systemName: kind == .ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                .font(.system(size: 12, weight: .semibold))
            Text(text)
                .font(CicadaTypography.caption)
        }
        .padding(.horizontal, DesignMetrics.Spacing.s3)
        .padding(.vertical, 6)
        .background(color.opacity(isDark ? 0.15 : 0.10))
        .foregroundStyle(color)
        .clipShape(shape)
        .overlay(shape.strokeBorder(color.opacity(0.24), lineWidth: 0.8))
    }
}

#Preview {
    VStack(spacing: 8) {
        InlineMessage(kind: .ok, text: "配置已保存")
        InlineMessage(kind: .err, text: "保存失败：无法写入文件")
    }
    .padding()
    .background(.cicadaBgSurface)
    .frame(width: 300)
}
