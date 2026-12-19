import SwiftUI

/// Primary 按钮样式：深浅色自适应蝉翼翡翠青渐变 + 顶部微光 + 触感弹性微交互。
struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PrimaryBody(configuration: configuration)
    }

    private struct PrimaryBody: View {
        let configuration: Configuration
        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var isHovered = false

        var body: some View {
            let isDark = colorScheme == .dark
            let shape = RoundedRectangle(cornerRadius: DesignMetrics.Radius.sm, style: .continuous)

            configuration.label
                .font(CicadaTypography.bodyStrong)
                .padding(.horizontal, DesignMetrics.Spacing.s4)
                .padding(.vertical, DesignMetrics.Spacing.s2)
                .background(
                    ZStack {
                        CicadaPalette.jadeButtonGradient(isDark: isDark)
                        LinearGradient(
                            colors: [.white.opacity(isHovered ? 0.22 : 0.12), .clear],
                            startPoint: .top,
                            endPoint: .center
                        )
                    }
                )
                .foregroundStyle(.white)
                .clipShape(shape)
                .overlay(shape.strokeBorder(.white.opacity(isHovered ? 0.30 : 0.18), lineWidth: 1))
                .shadow(
                    color: CicadaPalette.jadeMid.opacity(configuration.isPressed ? 0.14 : (isHovered ? 0.32 : 0.20)),
                    radius: configuration.isPressed ? 4 : (isHovered ? 12 : 8),
                    y: configuration.isPressed ? 1 : (isHovered ? 4 : 3)
                )
                .scaleEffect(configuration.isPressed ? 0.96 : (isHovered ? 1.01 : 1.0))
                .animation(
                    reduceMotion ? .easeOut(duration: 0.1) : .spring(response: 0.22, dampingFraction: 0.68),
                    value: configuration.isPressed
                )
                .animation(.easeOut(duration: 0.14), value: isHovered)
                .onHover { isHovered = $0 }
                .onChange(of: configuration.isPressed) { pressed in
                    if pressed { CicadaHaptics.tap() }
                }
        }
    }
}

/// Ghost 按钮样式：瓷质浅槽背景 + 柔和悬停抬升 + 触感微交互。
struct GhostButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        GhostBody(configuration: configuration)
    }

    private struct GhostBody: View {
        let configuration: Configuration
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var isHovered = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: DesignMetrics.Radius.sm, style: .continuous)

            configuration.label
                .font(CicadaTypography.bodyStrong)
                .padding(.horizontal, DesignMetrics.Spacing.s4)
                .padding(.vertical, DesignMetrics.Spacing.s2)
                .background(configuration.isPressed ? Color.cicadaBgHover : (isHovered ? Color.cicadaBgSurface2 : Color.cicadaBGElevated))
                .foregroundStyle(.cicadaTextPrimary)
                .clipShape(shape)
                .overlay(shape.strokeBorder(isHovered ? Color.cicadaBorderStrong.opacity(0.6) : Color.cicadaBorder, lineWidth: 1))
                .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
                .animation(
                    reduceMotion ? .easeOut(duration: 0.1) : .spring(response: 0.22, dampingFraction: 0.68),
                    value: configuration.isPressed
                )
                .animation(.easeOut(duration: 0.12), value: isHovered)
                .onHover { isHovered = $0 }
                .onChange(of: configuration.isPressed) { pressed in
                    if pressed { CicadaHaptics.tap() }
                }
        }
    }
}

/// Danger 按钮样式：绯红柔底 + 高对比绯红文字 + 触感微交互。
struct DangerButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        DangerBody(configuration: configuration)
    }

    private struct DangerBody: View {
        let configuration: Configuration
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var isHovered = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: DesignMetrics.Radius.sm, style: .continuous)

            configuration.label
                .font(CicadaTypography.bodyStrong)
                .padding(.horizontal, DesignMetrics.Spacing.s4)
                .padding(.vertical, DesignMetrics.Spacing.s2)
                .background(Color.cicadaDanger.opacity(configuration.isPressed ? 0.22 : (isHovered ? 0.16 : 0.11)))
                .foregroundStyle(.cicadaDanger)
                .clipShape(shape)
                .overlay(shape.strokeBorder(.cicadaDanger.opacity(isHovered ? 0.42 : 0.28), lineWidth: 1))
                .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
                .animation(
                    reduceMotion ? .easeOut(duration: 0.1) : .spring(response: 0.22, dampingFraction: 0.68),
                    value: configuration.isPressed
                )
                .animation(.easeOut(duration: 0.12), value: isHovered)
                .onHover { isHovered = $0 }
                .onChange(of: configuration.isPressed) { pressed in
                    if pressed { CicadaHaptics.tap() }
                }
        }
    }
}

/// Small 按钮样式：小尺寸深浅色自适应蝉翼翡翠青按钮 + 触感微交互。
struct SmallButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        SmallBody(configuration: configuration)
    }

    private struct SmallBody: View {
        let configuration: Configuration
        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            let isDark = colorScheme == .dark
            let shape = RoundedRectangle(cornerRadius: DesignMetrics.Radius.xs, style: .continuous)

            configuration.label
                .font(CicadaTypography.caption)
                .padding(.horizontal, DesignMetrics.Spacing.s3)
                .padding(.vertical, DesignMetrics.Spacing.s1)
                .background(CicadaPalette.jadeButtonGradient(isDark: isDark))
                .foregroundStyle(.white)
                .clipShape(shape)
                .scaleEffect(configuration.isPressed ? 0.95 : 1.0)
                .animation(
                    reduceMotion ? .easeOut(duration: 0.1) : .spring(response: 0.22, dampingFraction: 0.68),
                    value: configuration.isPressed
                )
                .onChange(of: configuration.isPressed) { pressed in
                    if pressed { CicadaHaptics.tap() }
                }
        }
    }
}

#Preview {
    VStack(spacing: 12) {
        Button("Primary") {}
            .buttonStyle(PrimaryButtonStyle())
        Button("Ghost") {}
            .buttonStyle(GhostButtonStyle())
        Button("Danger") {}
            .buttonStyle(DangerButtonStyle())
        Button("Small") {}
            .buttonStyle(SmallButtonStyle())
    }
    .padding()
    .background(.cicadaBgSurface)
    .frame(width: 200)
}
