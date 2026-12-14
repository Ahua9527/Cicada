import SwiftUI

/// 维护页网格按钮容器（4 个及以内 2 列，其余 3 列）。
struct FolderGridButton: View {
    let actions: [FolderAction]

    static func columnCount(for actionCount: Int) -> Int {
        actionCount <= 4 ? 2 : 3
    }

    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible()), count: Self.columnCount(for: actions.count))
    }

    var body: some View {
        LazyVGrid(columns: columns, spacing: DesignMetrics.Spacing.s3) {
            ForEach(actions) { action in
                FolderButton(action: action)
            }
        }
    }
}

/// 单个文件夹操作按钮。
struct FolderButton: View {
    let action: FolderAction
    @State private var hover = false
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
                Button(action: action.action) {
                    content
                }
                .buttonStyle(.plain)
            }
        }
        .onHover { isHovering in
            if reduceMotion {
                // 减弱动态效果：只保留颜色变化，不做弹簧动画。
                hover = isHovering
            } else {
                withAnimation(CicadaMotion.hoverSpring) {
                    hover = isHovering
                }
            }
        }
    }

    private var content: some View {
        VStack(spacing: DesignMetrics.Spacing.s2) {
            Image(systemName: action.systemImage)
                .font(.title3)
                .foregroundStyle(action.isDanger ? .cicadaDanger : .cicadaTextPrimary)
            Text(action.label)
                .font(.caption)
                .foregroundStyle(.cicadaTextSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(DesignMetrics.Spacing.s4)
        .background(hover ? Color.cicadaAccent.opacity(0.12) : Color.cicadaBgBase)
        .overlay(
            RoundedRectangle(cornerRadius: DesignMetrics.Radius.md)
                .stroke(
                    hover ? AnyShapeStyle(.cicadaAccent.opacity(0.3)) : AnyShapeStyle(.cicadaBorderSubtle),
                    lineWidth: 1
                )
        )
        .clipShape(RoundedRectangle(cornerRadius: DesignMetrics.Radius.md))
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
