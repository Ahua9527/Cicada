import SwiftUI

/// 警戒全屏内容层：660×316 切面光学玻璃板 + 热力绯红威慑眼。
public struct AlarmOverlayContent: View {
    let reason: String
    let onStop: () -> Void

    public init(reason: String, onStop: @escaping () -> Void) {
        self.reason = reason
        self.onStop = onStop
    }

    public var body: some View {
        HStack(spacing: 0) {
            AlarmLeftPanel(reason: reason, onStop: onStop)

            Rectangle()
                .fill(
                    LinearGradient(
                        colors: [.clear, .white.opacity(0.20), .clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .frame(width: 1)
                .padding(.vertical, 28)

            AlarmEye(mode: .alarming)
                .padding(.horizontal, 34)
                .accessibilityHidden(true)
        }
        .frame(width: 660, height: 316, alignment: .center)
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
    }
}

#Preview {
    ZStack {
        LinearGradient(
            colors: [
                Color(red: 0.98, green: 0.45, blue: 0.09),
                Color(red: 0.94, green: 0.27, blue: 0.27),
                Color(red: 0.42, green: 0.02, blue: 0.06),
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        Rectangle().fill(.ultraThinMaterial).opacity(0.45)
        AlarmOverlayContent(reason: "合上盖子") {}
    }
    .clipShape(RoundedRectangle(cornerRadius: 34))
    .background(.black)
}
