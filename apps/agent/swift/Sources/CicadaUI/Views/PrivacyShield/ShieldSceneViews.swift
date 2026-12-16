import SwiftUI
import WeatherKit

struct ShieldScenePicker: View {
    @ObservedObject var model: PrivacyShieldModel
    var offerLocation = true

    var body: some View {
        // 原生分段控件会按最长的中文标签为六段预留宽度，超出控制中心的弹窗。
        HStack(spacing: 2) {
            ForEach(ShieldScene.allCases.filter { offerLocation || $0 != .live }, id: \.self) { scene in
                let selected = scene == model.environment.scene
                Button {
                    if !selected {
                        model.selectScene(scene)
                        if scene == .live, offerLocation {
                            model.onRequestWeather?()
                        }
                    }
                } label: {
                    Text(scene == .dusk ? "雨后傍晚" : scene.title)
                        .font(.system(size: 12, weight: selected ? .semibold : .regular))
                        .foregroundStyle(.primary.opacity(selected ? 1 : 0.82))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: 27)
                        .background(Color.primary.opacity(selected ? 0.16 : 0), in: Capsule())
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(scene.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Color.primary.opacity(0.065), in: Capsule())
    }
}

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
            Text("光影经转换").foregroundStyle(.white.opacity(0.74))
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
        .foregroundStyle(.white)
        .tint(.white)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.black.opacity(0.62), in: Capsule())
    }
}

/// 只在控制中心出现，幕帘内不提供定位入口。
private struct LocalLightOptions: View {
    @ObservedObject var model: PrivacyShieldModel
    let date: Date

    var body: some View {
        VStack(spacing: 8) {
            Text(model.environment.details(at: date))
                .monospacedDigit()
                .multilineTextAlignment(.center)
                .lineSpacing(4)
            if model.environment.currentWeather(at: date) != nil {
                Text(model.environment.summary(at: date))
            }
            Text(model.supportsWeatherKit
                 ? "单次定位，在本机计算日照，并将约 5 公里精度的位置发送给 Apple 天气。坐标不写入磁盘。"
                 : "当前构建未启用 WeatherKit。可单次定位计算本地日照，坐标不写入磁盘。")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button(model.environment.status.isEmpty && model.environment.weather == nil ? "本次使用所在地" : "重新定位") {
                model.onRequestWeather?()
            }
            .disabled(model.isEngaged)
        }
        .font(.callout)
    }
}

struct ShieldLightingOptions: View {
    @ObservedObject var model: PrivacyShieldModel

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { timeline in
            VStack(spacing: 14) {
                Text("隐私幕帘").font(.headline)
                Picker("材质", selection: $model.activeTheme) {
                    ForEach(PrivacyShieldTheme.allCases) { theme in
                        Text(theme.displayName).tag(theme)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                VStack(alignment: .leading, spacing: 6) {
                    Text("窗外天光（三种材质共用）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ShieldScenePicker(model: model)
                }
                if model.environment.scene == .live {
                    LocalLightOptions(model: model, date: timeline.date)
                    if let weather = model.environment.currentWeather(at: timeline.date) {
                        WeatherCredit(weather: weather)
                    }
                } else {
                    Text(model.environment.summary(at: timeline.date))
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(20)
            .frame(width: 460)
        }
    }
}
