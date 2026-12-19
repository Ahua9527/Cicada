import SwiftUI

/// 带翡翠青焦点高光的内凹文本输入框。
struct CicadaTextField: View {
    let title: String
    @Binding var text: String
    let hint: String?
    @FocusState private var isFocused: Bool
    @Environment(\.colorScheme) private var colorScheme

    init(title: String, text: Binding<String>, hint: String? = nil) {
        self.title = title
        self._text = text
        self.hint = hint
    }

    var body: some View {
        let isDark = colorScheme == .dark
        let shape = RoundedRectangle(cornerRadius: DesignMetrics.Radius.sm, style: .continuous)

        VStack(alignment: .leading, spacing: DesignMetrics.Spacing.s2) {
            Text(title)
                .font(CicadaTypography.caption)
                .foregroundStyle(CicadaPalette.inkSecondary(isDark: isDark))
                .accessibilityHidden(true)

            TextField("", text: $text)
                .textFieldStyle(.plain)
                .font(CicadaTypography.code)
                .foregroundStyle(CicadaPalette.inkPrimary(isDark: isDark))
                .focused($isFocused)
                .accessibilityLabel(Text(title))
                .accessibilityHint(Text(hint ?? ""))
                .padding(.horizontal, DesignMetrics.Spacing.s3)
                .frame(height: 40)
                .background(CicadaPalette.recessedWell(isDark: isDark))
                .clipShape(shape)
                .overlay(
                    shape.strokeBorder(
                        isFocused
                            ? CicadaPalette.jadeMid
                            : CicadaPalette.hairline(isDark: isDark),
                        lineWidth: isFocused ? 1.5 : 1
                    )
                )
                .shadow(
                    color: isFocused ? CicadaPalette.jadeMid.opacity(isDark ? 0.25 : 0.14) : .clear,
                    radius: 8
                )
                .animation(CicadaMotion.focusGlow, value: isFocused)

            if let hint {
                Text(hint)
                    .font(CicadaTypography.caption)
                    .foregroundStyle(CicadaPalette.inkTertiary(isDark: isDark))
                    .accessibilityHidden(true)
            }
        }
    }
}

#Preview {
    CicadaTextField(title: "Bark Endpoint", text: .constant("https://api.day.app/xxx"), hint: "输入 Bark 服务端地址")
        .padding()
        .background(.cicadaBgSurface2)
        .frame(width: 400)
}
