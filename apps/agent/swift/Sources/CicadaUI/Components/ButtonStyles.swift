import SwiftUI

/// Primary 按钮样式：蝉翼翡翠青渐变 + 触感弹性微交互。
struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, DesignMetrics.Spacing.s4)
            .padding(.vertical, DesignMetrics.Spacing.s2)
            .background(CicadaPalette.jadeButtonGradient(isDark: false))
            .foregroundStyle(.white)
            .clipShape(RoundedRectangle(cornerRadius: DesignMetrics.Radius.md, style: .continuous))
            .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
            .animation(.spring(response: 0.22, dampingFraction: 0.68), value: configuration.isPressed)
            .onChange(of: configuration.isPressed) { pressed in
                if pressed { CicadaHaptics.tap() }
            }
    }
}

/// Ghost 按钮样式：elevated 背景，secondary 文字，default 边框，触感微交互。
struct GhostButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, DesignMetrics.Spacing.s4)
            .padding(.vertical, DesignMetrics.Spacing.s2)
            .background(configuration.isPressed ? Color.cicadaBgHover : Color.cicadaBGElevated)
            .foregroundStyle(.cicadaTextSecondary)
            .clipShape(RoundedRectangle(cornerRadius: DesignMetrics.Radius.md, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: DesignMetrics.Radius.md, style: .continuous)
                    .stroke(.cicadaBorder, lineWidth: 1)
            )
            .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
            .animation(.spring(response: 0.22, dampingFraction: 0.68), value: configuration.isPressed)
            .onChange(of: configuration.isPressed) { pressed in
                if pressed { CicadaHaptics.tap() }
            }
    }
}

/// Danger 按钮样式：danger 软背景，danger 文字，danger 软边框，触感微交互。
struct DangerButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, DesignMetrics.Spacing.s4)
            .padding(.vertical, DesignMetrics.Spacing.s2)
            .background(Color.cicadaDanger.opacity(configuration.isPressed ? 0.22 : 0.12))
            .foregroundStyle(.cicadaDanger)
            .clipShape(RoundedRectangle(cornerRadius: DesignMetrics.Radius.md, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: DesignMetrics.Radius.md, style: .continuous)
                    .stroke(.cicadaDanger.opacity(0.3), lineWidth: 1)
            )
            .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
            .animation(.spring(response: 0.22, dampingFraction: 0.68), value: configuration.isPressed)
            .onChange(of: configuration.isPressed) { pressed in
                if pressed { CicadaHaptics.tap() }
            }
    }
}

/// Small 按钮样式：小尺寸蝉翼翡翠青按钮 + 触感微交互。
struct SmallButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.caption.weight(.semibold))
            .padding(.horizontal, DesignMetrics.Spacing.s3)
            .padding(.vertical, DesignMetrics.Spacing.s1)
            .background(CicadaPalette.jadeButtonGradient(isDark: false))
            .foregroundStyle(.white)
            .clipShape(RoundedRectangle(cornerRadius: DesignMetrics.Radius.sm, style: .continuous))
            .scaleEffect(configuration.isPressed ? 0.95 : 1.0)
            .animation(.spring(response: 0.22, dampingFraction: 0.68), value: configuration.isPressed)
            .onChange(of: configuration.isPressed) { pressed in
                if pressed { CicadaHaptics.tap() }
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