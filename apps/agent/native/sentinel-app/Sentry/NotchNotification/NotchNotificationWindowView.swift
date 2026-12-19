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
        Rectangle()
            .foregroundStyle(.black)
            .mask(notchBackgroundMaskGroup)
            .frame(
                width: notchSize.width + notchCornerRadius * 2,
                height: notchSize.height
            )
            .shadow(
                color: .black.opacity(vm.status == .opened ? 1 : 0),
                radius: 16
            )
    }

    private var notchBackgroundMaskGroup: some View {
        Rectangle()
            .foregroundStyle(.black)
            .frame(
                width: notchSize.width,
                height: notchSize.height
            )
            .clipShape(.rect(
                bottomLeadingRadius: notchCornerRadius,
                bottomTrailingRadius: notchCornerRadius
            ))
            .overlay { concaveEarMask(isLeading: true) }
            .overlay { concaveEarMask(isLeading: false) }
    }

    private func concaveEarMask(isLeading: Bool) -> some View {
        let horizontalOffset = notchCornerRadius + vm.spacing - 0.5
        return ZStack(alignment: isLeading ? .topTrailing : .topLeading) {
            Rectangle()
                .frame(width: notchCornerRadius, height: notchCornerRadius)
                .foregroundStyle(.black)
            Rectangle()
                .clipShape(.rect(
                    topLeadingRadius: isLeading ? 0 : notchCornerRadius,
                    topTrailingRadius: isLeading ? notchCornerRadius : 0
                ))
                .foregroundStyle(.white)
                .frame(
                    width: notchCornerRadius + vm.spacing,
                    height: notchCornerRadius + vm.spacing
                )
                .blendMode(.destinationOut)
        }
        .compositingGroup()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: isLeading ? .topLeading : .topTrailing)
        .offset(x: isLeading ? -horizontalOffset : horizontalOffset, y: -0.5)
    }
}
