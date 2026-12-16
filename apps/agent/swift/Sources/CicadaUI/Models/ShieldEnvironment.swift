import Foundation
import WeatherKit

/// 仅供本机选择，远端仍只识别三种 PrivacyShieldTheme。
public enum ShieldScene: String, CaseIterable, Sendable {
    case dusk, day, rain, night, live, clock

    public var title: String {
        switch self {
        case .dusk: return "雨后的傍晚"
        case .day: return "晴昼"
        case .rain: return "阵雨"
        case .night: return "夜色"
        case .live: return "所在地"
        case .clock: return "时钟估光"
        }
    }
}

struct SunPosition {
    let elevation: Double
    let azimuth: Double

    // USNO /faq/sun_approx、/faq/GAST、/faq/alt_az。UTC → 赤经赤纬 → 本地地平坐标。
    // 太阳中心的几何高度，不做地平线折射修正。方位从正北顺时针，东经为正。
    static func compute(date: Date, latitude: Double, longitude: Double) -> Self? {
        guard (-90...90).contains(latitude), (-180...180).contains(longitude),
              date.timeIntervalSince1970.isFinite else { return nil }
        let d = (date.timeIntervalSince1970 - 946_728_000) / 86_400
        let rad = Double.pi / 180
        let anomaly = (357.529 + 0.98560028 * d) * rad
        let mean = 280.459 + 0.98564736 * d
        let ecliptic = (mean + 1.915 * sin(anomaly) + 0.020 * sin(2 * anomaly)) * rad
        let tilt = (23.439 - 0.00000036 * d) * rad
        let ra = atan2(cos(tilt) * sin(ecliptic), cos(ecliptic))
        let dec = asin(sin(tilt) * sin(ecliptic))
        let sidereal = (18.697375 + 24.065709824279 * d).truncatingRemainder(dividingBy: 24)
        let hourAngle = (sidereal * 15 + longitude) * rad - ra
        let lat = latitude * rad
        let east = -cos(dec) * sin(hourAngle)
        let north = cos(lat) * sin(dec) - sin(lat) * cos(dec) * cos(hourAngle)
        let up = sin(lat) * sin(dec) + cos(lat) * cos(dec) * cos(hourAngle)
        return Self(
            elevation: atan2(up, hypot(east, north)) / rad,
            azimuth: (atan2(east, north) / rad + 360).truncatingRemainder(dividingBy: 360)
        )
    }
}

/// 只保留着色所需的数值和时间，不保留含坐标的 WeatherMetadata。
public struct ShieldWeather {
    public enum Kind: String { case dry = "无降水", rain = "雨", snow = "雪", mixed = "雨夹雪", hail = "冰雹" }

    let observed: Date
    public let expires: Date
    let clouds: Double
    let kind: Kind
    let millimetersPerHour: Double
    let wind: Double
    let celsius: Double
    let humidity: Double
    public let lastRain: Date?
    let hasHistory: Bool
    let credit: WeatherAttribution

    public init?(
        observed: Date, expires: Date, clouds: Double, kind: Kind, millimetersPerHour: Double,
        wind: Double, celsius: Double, humidity: Double, lastRain: Date?, hasHistory: Bool,
        credit: WeatherAttribution, now: Date
    ) {
        guard (-300...3600).contains(now.timeIntervalSince(observed)),
              expires > now, expires.timeIntervalSince1970.isFinite,
              (0...1).contains(clouds), (0...1).contains(humidity),
              millimetersPerHour.isFinite, millimetersPerHour >= 0,
              wind.isFinite, wind >= 0, celsius.isFinite else { return nil }
        self.observed = observed
        self.expires = min(expires, observed.addingTimeInterval(3600))
        self.clouds = clouds
        self.kind = kind
        self.millimetersPerHour = millimetersPerHour
        self.wind = wind
        self.celsius = celsius
        self.humidity = humidity
        self.lastRain = lastRain
        self.hasHistory = hasHistory
        self.credit = credit
    }

    // 晴、暖、有风时蒸发更快。只从已发生的液态降水计算残留量。
    func wetness(at date: Date, direct: Float) -> Float {
        if kind == .rain || kind == .mixed { return 1 }
        guard let lastRain else { return 0 }
        let age = date.timeIntervalSince(lastRain)
        guard (0..<21600).contains(age) else { return 0 }
        let evaporation = 0.5 + (1 - humidity) * 0.9 + min(1, wind / 9)
            + max(0, celsius - 8) / 35 + Double(direct) * 0.85
        return Float(exp(-age * evaporation / 6400))
    }
}

public struct ShieldEnvironment {
    public let scene: ShieldScene
    public var status: String
    public var weather: ShieldWeather?
    // 仅在本次使用期间保存宿主传来的粗略位置，不参与持久化、IPC 或日志。
    private var site: (latitude: Double, longitude: Double)?

    public init(_ scene: ShieldScene, status: String = "") {
        self.scene = scene
        self.status = status
    }

    public init(latitude: Double, longitude: Double, status: String) {
        self.init(.live, status: status)
        self.site = (latitude, longitude)
    }

    func sun(at date: Date) -> SunPosition? {
        guard let site else { return nil }
        return SunPosition.compute(date: date, latitude: site.latitude, longitude: site.longitude)
    }

    func currentWeather(at date: Date) -> ShieldWeather? {
        guard let weather, date < weather.expires,
              date.timeIntervalSince(weather.observed) >= -300 else { return nil }
        return weather
    }

    func summary(at date: Date) -> String {
        switch scene {
        case .clock: return "本地时钟估光 · 未使用定位和天气"
        case .live:
            guard site != nil else { return (status.isEmpty ? "尚未定位" : status) + " · 时钟估光" }
            guard let weather = currentWeather(at: date) else {
                return "本地日照 · " + (self.weather == nil ? status : "天气已过期，仅用日照")
            }
            return "本地日照 · 天气观测 " + weather.observed.formatted(date: .omitted, time: .shortened)
        default: return scene.title + " · 模拟"
        }
    }

    func details(at date: Date) -> String {
        guard let sun = sun(at: date) else { return summary(at: date) }
        let angles = String(format: "太阳高度 %.1f° · 方位 %.1f°", sun.elevation, sun.azimuth)
        guard let w = currentWeather(at: date) else { return angles + " · " + summary(at: date) }
        let conditions = String(format: "云量 %.0f%% · %@ %.1f mm/h · 风速 %.1f m/s · %.1f°C · 湿度 %.0f%%",
                                w.clouds * 100, w.kind.rawValue, w.millimetersPerHour, w.wind, w.celsius, w.humidity * 100)
        let history = w.lastRain.map { "近期降雨约 " + $0.formatted(date: .omitted, time: .shortened) }
            ?? (w.hasHistory ? "近几小时未记录到雨" : "暂无降雨历史")
        return [angles, conditions, history + " · 数据有效至 " + w.expires.formatted(date: .omitted, time: .shortened)].joined(separator: "\n")
    }
}

/// 太阳方向、散射天光和直射光分开计算，低太阳高度与厚云都能压低直射光。
public struct CircadianAtmosphere: Equatable, Sendable {
    public let hour: Float
    public let lightPos: SIMD2<Float>
    public let dayFactor: Float
    public let goldenFactor: Float
    /// 旧材质的冷色权重。飘雪另由实况降水类型决定。
    public let snowFactor: Float
    public let sunColor: SIMD3<Float>
    public let ambientColor: SIMD3<Float>
    public let flutedBaseTint: SIMD3<Float>
    public let isDark: Bool
    let direct: Float
    let clouds: Float
    let wetness: Float
    let mist: Float
    let rain: Float
    let snowfall: Float
    let wind: Float

    public static func compute(
        date: Date = Date(), slotOverride: SolarSlot = .auto,
        environment: ShieldEnvironment = .init(.clock), elapsed: Float = 0
    ) -> Self {
        let seconds = date.timeIntervalSince1970 + Double(TimeZone.current.secondsFromGMT(for: date))
        let hour = Float((seconds / 3600).truncatingRemainder(dividingBy: 24))
        let weather = environment.currentWeather(at: date)
        let scene = environment.scene
        let sun: SunPosition
        // 保持原有白纱时段预设。只有显式选择的样片使用固定光位。
        switch slotOverride {
        case .dawn: sun = SunPosition(elevation: 6, azimuth: 96)
        case .noon: sun = SunPosition(elevation: 62, azimuth: 185)
        case .sunset: sun = SunPosition(elevation: 5, azimuth: 255)
        case .night: sun = SunPosition(elevation: -36, azimuth: 320)
        case .auto:
            switch scene {
            case .dusk: sun = SunPosition(elevation: 6.5, azimuth: 258)
            case .day: sun = SunPosition(elevation: 54, azimuth: 147)
            case .rain: sun = SunPosition(elevation: 24, azimuth: 228)
            case .night: sun = SunPosition(elevation: -29, azimuth: 315)
            case .live, .clock:
                sun = environment.sun(at: date) ?? SunPosition(
                    elevation: -52 * cos(Double(hour) * .pi / 12), azimuth: Double(hour) * 15
                )
            }
        }
        let elevation = Float(sun.elevation)
        let day = smoothstep(-9, 11, elevation)
        let clouds = weather.map { Float($0.clouds) } ?? (scene == .rain ? 0.98 : scene == .dusk ? 0.48 : 0.18)
        let direct = smoothstep(-1.5, 5, elevation) * (1 - smoothstep(0.12, 1, clouds))
        let warm = smoothstep(-7, 2, elevation) * (1 - smoothstep(7, 21, elevation))
        let gold = warm * (1 - 0.88 * clouds * clouds)
        // 将朝南的虚拟窗投影到画幅，天顶时水平分量自然趋零。
        let side = -sin(sun.azimuth * .pi / 180) * cos(sun.elevation * .pi / 180)
        let light = SIMD2<Float>(0.5 + Float(side) * 0.30, 0.41 - sin(elevation * .pi / 180) * 0.6)
        let sunColor = mix([0.68, 0.80, 0.96], mix([1, 0.99, 0.96], [1, 0.71, 0.39], gold), day)
        let ambient = mix([0.07, 0.10, 0.16], mix([0.93, 0.95, 0.98], [0.94, 0.85, 0.76], gold), day)
        let ice = mix([0.93, 0.96, 0.99], [0.24, 0.18, 0.13], gold * 0.86)
        let intensity = Float(min(1, sqrt((weather?.millimetersPerHour ?? 0) / 7)))
        let rain = weather.map { w -> Float in
            switch w.kind {
            case .rain, .hail: return max(0.09, intensity)
            case .mixed: return max(0.05, intensity * 0.5)
            case .dry, .snow: return 0
            }
        } ?? (scene == .rain ? 0.86 : 0)
        let snow: Float = weather?.kind == .snow ? max(0.24, intensity) : weather?.kind == .mixed ? rain : 0
        let wind = weather.map { Float(min($0.wind / 10, 1)) } ?? (scene == .rain ? 0.58 : 0.17)
        let wet: Float
        switch scene {
        case .dusk: wet = 0.94 * exp(-elapsed / 2200)
        case .clock: wet = 0.68
        case .rain: wet = 1
        case .day, .night: wet = 0
        case .live: wet = weather?.wetness(at: date, direct: direct) ?? 0
        }
        let humidity = weather.map { Float($0.humidity) } ?? (scene == .rain ? 0.98 : 0.60)
        let mist = min(1, 0.07 + wet * 0.52 + smoothstep(0.72, 1, humidity) * 0.35)
        return Self(
            hour: hour, lightPos: light, dayFactor: day, goldenFactor: gold, snowFactor: 1 - day,
            sunColor: sunColor, ambientColor: ambient, flutedBaseTint: mix([0.06, 0.08, 0.12], ice, day),
            isDark: day < 0.38, direct: direct, clouds: clouds, wetness: wet, mist: mist,
            rain: rain, snowfall: snow, wind: wind
        )
    }

    private static func smoothstep(_ lo: Float, _ hi: Float, _ x: Float) -> Float {
        let t = max(0, min(1, (x - lo) / (hi - lo)))
        return t * t * (3 - 2 * t)
    }

    private static func mix(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ t: Float) -> SIMD3<Float> {
        a + (b - a) * t
    }
}
