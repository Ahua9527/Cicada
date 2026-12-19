import SwiftUI

/// 相机预览占位视图（深黑曜石镜头舱质感 + 高对比清晰说明文字）。
///
/// 实际相机预览（授权后）由 Xcode 宿主的 `CameraSessionController` +
/// `CameraPreviewView`（NSView）提供，CicadaUI 只做占位。
/// `overlayContent` 可叠加操作按钮（如「开启相机」）。
struct CameraPreviewPlaceholder<OverlayContent: View>: View {
    var title: String = "相机未开"
    var subtitle: String = "请在系统设置中允许访问相机"
    @ViewBuilder var overlayContent: OverlayContent

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DesignMetrics.Radius.md, style: .continuous)
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.08, green: 0.09, blue: 0.12),
                    Color(red: 0.04, green: 0.05, blue: 0.07),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            // 顶部光学镜头弧光
            LinearGradient(
                colors: [Color.white.opacity(0.08), .clear],
                startPoint: .top,
                endPoint: .center
            )

            VStack(spacing: DesignMetrics.Spacing.s3) {
                Image(systemName: "camera.fill")
                    .font(.system(size: 28, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.58))
                VStack(spacing: 4) {
                    Text(title)
                        .font(CicadaTypography.cardTitle)
                        .foregroundStyle(Color.white.opacity(0.88))
                    Text(subtitle)
                        .font(CicadaTypography.caption)
                        .foregroundStyle(Color.white.opacity(0.58))
                }
                overlayContent
            }
            .padding(DesignMetrics.Spacing.s4)
        }
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
        )
    }
}

extension CameraPreviewPlaceholder where OverlayContent == EmptyView {
    init(title: String = "相机未开", subtitle: String = "请在系统设置中允许访问相机") {
        self.init(title: title, subtitle: subtitle, overlayContent: { EmptyView() })
    }
}

#Preview {
    CameraPreviewPlaceholder()
        .frame(width: 320, height: 240)
        .padding()
        .background(.cicadaBgSurface)
}
