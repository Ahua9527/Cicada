import SwiftUI
import WeatherKit

/// Apple Weather 法律归属标注：昼夜自适应光学液态玻璃胶囊，与幕帘状态胶囊保持同源质感。
struct WeatherCredit: View {
    let weather: ShieldWeather
    var shield: PrivacyShieldModel?
    var isDark: Bool = true
    @State private var showSources = false

    var body: some View {
        let markURL = isDark ? weather.credit.combinedMarkLightURL : weather.credit.combinedMarkDarkURL
        let fgColor = isDark ? Color.white.opacity(0.86) : CicadaPalette.inkPrimary(isDark: false).opacity(0.82)

        HStack(spacing: DesignMetrics.Spacing.s2) {
            AsyncImage(url: markURL) { image in
                image.resizable().scaledToFit().frame(height: 14)
            } placeholder: {
                Text(weather.credit.serviceName)
            }
            if shield != nil {
                Button("数据来源") { showSources = true }
                    .popover(isPresented: $showSources) {
                        ScrollView {
                            if #available(macOS 13.3, *) {
                                Text(weather.credit.legalAttributionText)
                                    .font(CicadaTypography.caption)
                            } else {
                                Text(weather.credit.legalPageURL.absoluteString)
                                    .font(CicadaTypography.code)
                            }
                        }
                        .padding(DesignMetrics.Spacing.s4)
                        .frame(width: 380, height: 260)
                    }
            } else {
                Link("数据来源", destination: weather.credit.legalPageURL)
            }
        }
        .font(CicadaTypography.caption)
        .buttonStyle(.plain)
        .foregroundStyle(fgColor)
        .tint(fgColor)
        .padding(.horizontal, DesignMetrics.Spacing.s3)
        .frame(height: 30)
        .background(
            ZStack {
                Rectangle().fill(.ultraThinMaterial)
                isDark
                    ? Color(red: 0.08, green: 0.10, blue: 0.14).opacity(0.68)
                    : Color.white.opacity(0.72)
            }
        )
        .clipShape(Capsule())
        .overlay(
            Capsule().strokeBorder(
                isDark ? Color.white.opacity(0.16) : Color.white.opacity(0.92),
                lineWidth: 1
            )
        )
        .shadow(color: .black.opacity(isDark ? 0.30 : 0.08), radius: 10, y: 4)
    }
}
