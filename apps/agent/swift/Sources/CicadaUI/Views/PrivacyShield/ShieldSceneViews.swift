import SwiftUI
import WeatherKit

/// 与着色器共用观测有效期。没有实况时明确说明光照来源，不显示 Apple Weather 标识。
struct WeatherCredit: View {
    let environment: ShieldEnvironment
    let date: Date
    let isDark: Bool
    @State private var showSources = false

    var body: some View {
        let weather = environment.currentWeather(at: date)
        let fgColor = isDark ? Color.white.opacity(0.86) : CicadaPalette.inkPrimary(isDark: false).opacity(0.82)

        VStack(alignment: .trailing, spacing: DesignMetrics.Spacing.s2) {
            shieldButton {
                showSources.toggle()
            } label: {
                HStack(spacing: DesignMetrics.Spacing.s2) {
                    if let credit = weather?.credit {
                        AsyncImage(url: isDark ? credit.combinedMarkLightURL : credit.combinedMarkDarkURL) { image in
                            image.resizable().scaledToFit().frame(height: 14)
                                .accessibilityLabel(credit.serviceName)
                        } placeholder: {
                            Text(credit.serviceName)
                        }
                        Text("数据来源")
                    } else {
                        Text(environment.lightSource)
                    }
                }
                .padding(.horizontal, DesignMetrics.Spacing.s3)
                .frame(height: 30)
                .background(glass)
                .clipShape(Capsule())
                .overlay(
                    Capsule().strokeBorder(
                        isDark ? Color.white.opacity(0.16) : Color.white.opacity(0.92),
                        lineWidth: 1
                    )
                )
            }
            .help("数据来源")

            // 在幕帘内展开，不弹出会抢占远程工作窗口焦点的独立窗口。
            if showSources {
                VStack(alignment: .leading, spacing: DesignMetrics.Spacing.s2) {
                    Text(environment.summary(at: date))
                        .fontWeight(.medium)
                    if let credit = weather?.credit {
                        if #available(macOS 13.3, *) {
                            Text(credit.legalAttributionText)
                        } else {
                            Text(credit.legalPageURL.absoluteString)
                                .font(CicadaTypography.code)
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(DesignMetrics.Spacing.s4)
                .frame(maxWidth: 380, alignment: .leading)
                .background(glass)
                .clipShape(RoundedRectangle(cornerRadius: 14))
            }
        }
        .font(CicadaTypography.caption)
        .buttonStyle(.plain)
        .foregroundStyle(fgColor)
        .tint(fgColor)
        .shadow(color: .black.opacity(isDark ? 0.30 : 0.08), radius: 10, y: 4)
    }

    private var glass: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial)
            isDark
                ? Color(red: 0.08, green: 0.10, blue: 0.14).opacity(0.68)
                : Color.white.opacity(0.72)
        }
    }
}
