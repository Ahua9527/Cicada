import SwiftUI

/// 维护页网格按钮容器（4 个及以内 2 列，其余 3 列）。
struct FolderGridButton: View {
    let actions: [FolderAction]

    static func columnCount(for actionCount: Int) -> Int {
        actionCount <= 4 ? 2 : 3
    }

    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: DesignMetrics.Spacing.s3), count: Self.columnCount(for: actions.count))
    }

    var body: some View {
        LazyVGrid(columns: columns, spacing: DesignMetrics.Spacing.s3) {
            ForEach(actions) { action in
                FolderButton(action: action)
            }
        }
    }
}

/// 单个文件夹操作按钮（连续曲率瓷槽 + 语义化悬停描边 + 触感反馈）。
struct FolderButton: View {
    let action: FolderAction
    @State private var hover = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if action.requiresHoldConfirmation {
                HoldToConfirmButton(
                    tint: .cicadaDanger,
                    cornerRadius: DesignMetrics.Radius.md,
                    action: action.action
                ) {
                    content
                }
            } else {
                Button {
                    CicadaHaptics.tap()
                    action.action()
                } label: {
                    content
                }
                .buttonStyle(.plain)
            }
        }
        .onHover { isHovering in
            if reduceMotion {
                hover = isHovering
            } else {
                withAnimation(CicadaMotion.hoverSpring) {
                    hover = isHovering
                }
            }
        }
    }

    private var content: some View {
        let isDark = colorScheme == .dark
        let shape = RoundedRectangle(cornerRadius: DesignMetrics.Radius.md, style: .continuous)
        let accentHover: Color = action.isDanger
            ? CicadaPalette.crimsonMid
            : CicadaPalette.jadeMid

        return VStack(spacing: DesignMetrics.Spacing.s2) {
            Image(systemName: action.systemImage)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(action.isDanger ? CicadaPalette.crimsonAccent(isDark: isDark) : (hover ? CicadaPalette.jadeAccent(isDark: isDark) : CicadaPalette.inkPrimary(isDark: isDark)))
                .frame(width: 34, height: 34)
                .background(
                    hover
                        ? accentHover.opacity(isDark ? 0.18 : 0.11)
                        : CicadaPalette.elevatedCard(isDark: isDark)
                )
                .clipShape(RoundedRectangle(cornerRadius: DesignMetrics.Radius.sm, style: .continuous))
            Text(action.label)
                .font(CicadaTypography.caption)
                .foregroundStyle(action.isDanger ? CicadaPalette.crimsonAccent(isDark: isDark) : CicadaPalette.inkSecondary(isDark: isDark))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, DesignMetrics.Spacing.s4)
        .padding(.horizontal, DesignMetrics.Spacing.s3)
        .background(hover ? accentHover.opacity(isDark ? 0.12 : 0.07) : CicadaPalette.recessedWell(isDark: isDark))
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(
                hover ? accentHover.opacity(0.36) : CicadaPalette.hairline(isDark: isDark),
                lineWidth: 1
            )
        )
        .scaleEffect(CicadaMotion.hoverScale(isHovering: hover, reduceMotion: reduceMotion))
    }
}

#Preview {
    FolderGridButton(actions: [
        FolderAction(systemImage: "trash", label: "清空缓存", isDanger: false, action: {}),
        FolderAction(systemImage: "arrow.triangle.2.circlepath", label: "重启服务", isDanger: false, action: {}),
        FolderAction(systemImage: "doc.on.doc", label: "导出日志", isDanger: false, action: {}),
        FolderAction(systemImage: "exclamationmark.triangle", label: "重置配置", isDanger: true, action: {}),
        FolderAction(systemImage: "magnifyingglass", label: "诊断", isDanger: false, action: {}),
        FolderAction(systemImage: "xmark.octagon", label: "强制停止", isDanger: true, action: {}),
    ])
    .padding()
    .background(.cicadaBgSurface)
    .frame(width: 400)
}
