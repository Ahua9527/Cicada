import CicadaUI
import SwiftUI

struct NotchNotificationWindowView: View {
    @ObservedObject var vm: NotchNotificationViewModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dismissHover = false

    private var notchSize: CGSize {
        switch vm.status {
        case .closed:
            CGSize(
                width: max(0, vm.deviceNotchRect.width - 4),
                height: max(0, vm.deviceNotchRect.height - 4)
            )
        case .opened:
            vm.openedSize
        }
    }

    private var notchCornerRadius: CGFloat {
        switch vm.status {
        case .closed: 8
        case .opened: 32
        }
    }

    var body: some View {
        ZStack(alignment: .top) {
            notch
                .zIndex(0)
                .disabled(true)
                .opacity(vm.status == .opened ? 1 : 0)

            Group {
                if vm.status == .opened {
                    VStack(spacing: vm.spacing) {
                        header
                        if let payload = vm.payload {
                            NotchNotificationCardView(payload: payload, vm: vm)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                    .padding(vm.spacing)
                    .frame(maxWidth: vm.openedSize.width, maxHeight: vm.openedSize.height)
                    .zIndex(1)
                }
            }
            .transition(
                (reduceMotion
                    ? AnyTransition.opacity
                    : AnyTransition.scale(scale: 0.92, anchor: .top)
                        .combined(with: .opacity)
                        .combined(with: .offset(y: -vm.openedSize.height / 2)))
                    .animation(reduceMotion ? .easeOut(duration: 0.2) : vm.animation)
            )
        }
        .animation(reduceMotion ? nil : vm.animation, value: vm.status)
        .preferredColorScheme(.dark)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var header: some View {
        HStack {
            Text("cicada.")
                .font(CicadaTypography.brand)
                .tracking(-0.5)
                .foregroundStyle(.white)
            Spacer()
            Button(action: vm.dismissNotification) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(dismissHover ? 1 : 0.72))
                    .frame(width: 26, height: 26)
                    .background(dismissHover ? Color.white.opacity(0.14) : Color.white.opacity(0.06))
                    .clipShape(Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .onHover { dismissHover = $0 }
            .onDisappear { dismissHover = false }
            .animation(.easeOut(duration: 0.12), value: dismissHover)
            .accessibilityLabel(String(localized: "Dismiss notification"))
        }
    }

    private var notch: some View {
        NotchBackgroundShape(cornerRadius: notchCornerRadius)
            .fill(.black)
            .frame(
                width: notchSize.width + notchCornerRadius * 2,
                height: notchSize.height
            )
            .shadow(
                color: .black.opacity(vm.status == .opened ? 1 : 0),
                radius: 16
            )
    }
}

/// 单路径矢量刘海轮廓（左右凹耳 + 底部圆角），替代 `.mask` + 双 `compositingGroup` + 双 `destinationOut` 离屏合成层。
struct NotchBackgroundShape: Shape {
    var cornerRadius: CGFloat

    var animatableData: CGFloat {
        get { cornerRadius }
        set { cornerRadius = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let r = min(cornerRadius, rect.width / 4, rect.height / 2)
        guard r > 0 else { return Path(rect) }
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        // 左凹耳：顶边向右相切后平滑下折进入左侧壁
        p.addArc(
            tangent1End: CGPoint(x: rect.minX + r, y: rect.minY),
            tangent2End: CGPoint(x: rect.minX + r, y: rect.minY + r),
            radius: r
        )
        // 左下圆角
        p.addArc(
            tangent1End: CGPoint(x: rect.minX + r, y: rect.maxY),
            tangent2End: CGPoint(x: rect.minX + 2 * r, y: rect.maxY),
            radius: r
        )
        // 右下圆角
        p.addArc(
            tangent1End: CGPoint(x: rect.maxX - r, y: rect.maxY),
            tangent2End: CGPoint(x: rect.maxX - r, y: rect.maxY - r),
            radius: r
        )
        // 右凹耳：右侧壁向上相切后平滑外折至右上顶角
        p.addArc(
            tangent1End: CGPoint(x: rect.maxX - r, y: rect.minY),
            tangent2End: CGPoint(x: rect.maxX, y: rect.minY),
            radius: r
        )
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        p.closeSubpath()
        return p
    }
}
