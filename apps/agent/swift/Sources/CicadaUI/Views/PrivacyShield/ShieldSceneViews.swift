import SwiftUI
import WeatherKit

/// Apple Weather 法律归属标注：仅在实况天气生效时低调展示于幕帘角落。
struct WeatherCredit: View {
    let weather: ShieldWeather
    var shield: PrivacyShieldModel?
    @State private var showSources = false

    var body: some View {
        HStack(spacing: 8) {
            AsyncImage(url: weather.credit.combinedMarkLightURL) { image in
                image.resizable().scaledToFit().frame(height: 15)
            } placeholder: {
                Text(weather.credit.serviceName)
            }
            if shield != nil {
                Button("数据来源") { showSources = true }
                    .popover(isPresented: $showSources) {
                        ScrollView {
                            if #available(macOS 13.3, *) {
                                Text(weather.credit.legalAttributionText)
                            } else {
                                Text(weather.credit.legalPageURL.absoluteString)
                            }
                        }
                        .padding()
                        .frame(width: 380, height: 260)
                    }
            } else {
                Link("数据来源", destination: weather.credit.legalPageURL)
            }
        }
        .font(.caption)
        .buttonStyle(.plain)
        .foregroundStyle(.white.opacity(0.86))
        .tint(.white)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color.black.opacity(0.45), in: Capsule())
    }
}
