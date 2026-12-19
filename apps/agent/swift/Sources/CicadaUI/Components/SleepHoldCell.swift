import SwiftUI

/// SleepHold 状态指标微卡（内凹瓷槽 + 高对比数据层级）。
struct SleepHoldCell: View {
    let cell: SleepHoldCellData
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = colorScheme == .dark
        let shape = RoundedRectangle(cornerRadius: DesignMetrics.Radius.sm, style: .continuous)

        VStack(alignment: .leading, spacing: DesignMetrics.Spacing.s1) {
            Text(cell.label)
                .font(CicadaTypography.caption)
                .foregroundStyle(CicadaPalette.inkSecondary(isDark: isDark))
            Text(cell.value)
                .font(cell.isMono ? CicadaTypography.code : CicadaTypography.cardTitle)
                .monospacedDigit()
                .foregroundStyle(cell.ok ? CicadaPalette.jadeAccent(isDark: isDark) : CicadaPalette.inkPrimary(isDark: isDark))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, DesignMetrics.Spacing.s3)
        .padding(.vertical, DesignMetrics.Spacing.s3)
        .background(CicadaPalette.recessedWell(isDark: isDark))
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(CicadaPalette.hairline(isDark: isDark), lineWidth: 1)
        )
    }
}

#Preview {
    HStack(spacing: DesignMetrics.Spacing.s3) {
        SleepHoldCell(cell: SleepHoldCellData(label: "状态", value: "活跃", isMono: false, ok: true))
        SleepHoldCell(cell: SleepHoldCellData(label: "电源", value: "sleep_disabled", isMono: false, ok: true))
        SleepHoldCell(cell: SleepHoldCellData(label: "活跃数", value: "1", isMono: true, ok: true))
    }
    .padding()
    .background(.cicadaBgSurface)
    .frame(width: 500)
}
