import Foundation
import WeatherKit

/// 仅供本机选择，远端仍只识别三种 PrivacyShieldTheme。
public enum ShieldScene: String, CaseIterable, Sendable {
    case dusk, day, rain, fog, snow, night, live, clock

    public var title: String {
        switch self {
        case .dusk: return "雨后的傍晚"
        case .day: return "晴昼"
        case .rain: return "阵雨"
        case .fog: return "晨雾"
        case .snow: return "飘雪"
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
    let windDirection: Double
    let celsius: Double
    let humidity: Double
    let dewPoint: Double
    let visibility: Double
    let foggy: Bool
    public let lastRain: Date?
    let hasHistory: Bool
    let credit: WeatherAttribution

    public init?(
        observed: Date, expires: Date, clouds: Double, kind: Kind, millimetersPerHour: Double,
        wind: Double, celsius: Double, humidity: Double, lastRain: Date?, hasHistory: Bool,
        credit: WeatherAttribution, now: Date, windDirection: Double = 0,
        dewPoint: Double? = nil, visibility: Double = 20_000, foggy: Bool = false
    ) {
        guard (-300...3600).contains(now.timeIntervalSince(observed)),
              expires > now, expires.timeIntervalSince1970.isFinite,
              (0...1).contains(clouds), (0...1).contains(humidity),
              millimetersPerHour.isFinite, millimetersPerHour >= 0,
              wind.isFinite, wind >= 0, celsius.isFinite, windDirection.isFinite,
              visibility.isFinite, visibility >= 0, dewPoint?.isFinite != false else { return nil }
        self.observed = observed
        self.expires = min(expires, observed.addingTimeInterval(3600))
        self.clouds = clouds
        self.kind = kind
        self.millimetersPerHour = millimetersPerHour
        self.wind = wind
        self.windDirection = windDirection
        self.celsius = celsius
        self.humidity = humidity
        self.dewPoint = dewPoint ?? celsius - (1 - humidity) * 20
        self.visibility = visibility
        self.foggy = foggy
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

    var lightSource: String {
        guard scene == .live else { return scene.title }
        return site == nil ? ShieldScene.clock.title : "本地日照"
    }

    func summary(at date: Date) -> String {
        switch scene {
        case .clock: return "本地时钟估光 · 未使用定位和天气"
        case .live:
            guard site != nil else { return (status.isEmpty ? "尚未定位" : status) + " · " + lightSource }
            guard let weather = currentWeather(at: date) else {
                return lightSource + " · " + (self.weather == nil ? status : "天气已过期，仅用日照")
            }
            return lightSource + " · 天气观测 " + weather.observed.formatted(date: .omitted, time: .shortened)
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
    let crosswind: Float
    let fog: Float
    let frost: Float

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
            case .fog: sun = SunPosition(elevation: 10, azimuth: 108)
            case .snow: sun = SunPosition(elevation: 17, azimuth: 152)
            case .night: sun = SunPosition(elevation: -29, azimuth: 315)
            case .live, .clock:
                sun = environment.sun(at: date) ?? SunPosition(
                    elevation: -52 * cos(Double(hour) * .pi / 12), azimuth: Double(hour) * 15
                )
            }
        }
        let elevation = Float(sun.elevation)
        let day = smoothstep(-9, 11, elevation)
        // 样片也走相同的光照和水汽计算。时钟估光不会推断出雨雪。
        let sample: (clouds: Float, degrees: Float, humidity: Float, wind: Float, direction: Float)
        switch scene {
        case .rain: sample = (0.94, 13, 0.96, 5.8, 240)
        case .fog: sample = (0.55, 6, 0.99, 0.7, 115)
        case .snow: sample = (0.87, -5, 0.89, 3.2, 65)
        case .dusk: sample = (0.42, 19, 0.84, 2.4, 270)
        case .night: sample = (0.16, 10, 0.76, 1.3, 145)
        default: sample = (0.20, 21, 0.60, 1.7, 120)
        }
        let clouds = weather.map { Float($0.clouds) } ?? sample.clouds
        let degrees = weather.map { Float($0.celsius) } ?? sample.degrees
        let humidity = weather.map { Float($0.humidity) } ?? sample.humidity
        let wind = min(1, (weather.map { Float($0.wind) } ?? sample.wind) / 12)
        // 气象风向表示来向。虚拟窗朝南，从东方来的风向画面右侧移动。
        let bearing = weather.map { Float($0.windDirection) } ?? sample.direction
        let crosswind = sin(bearing * .pi / 180) * wind
        let spread = weather.map { Float(max(0, $0.celsius - $0.dewPoint)) } ?? (1 - humidity) * 20
        let visibility = weather.map { Float($0.visibility) } ?? (scene == .fog ? 420 : 20_000)
        let fog = max(weather?.foggy == true ? 0.82 : 0, 1 - smoothstep(150, 6500, visibility))

        // 低角度日光穿过更厚的大气，云和雾让直射光转为漫射光。日落后只保留暮光。
        let warm = smoothstep(-7, 2, elevation) * (1 - smoothstep(7, 24, elevation))
        let gold = warm * (1 - 0.88 * clouds * clouds) * (1 - 0.6 * fog)
        let airMass = 0.36 + 0.64 * smoothstep(-1, 32, elevation)
        let direct = smoothstep(-1, 4, elevation) * airMass * exp(-3.5 * clouds * clouds - 3 * fog)
        let side = -sin(sun.azimuth * .pi / 180) * cos(sun.elevation * .pi / 180)
        let light = SIMD2<Float>(0.5 + Float(side) * 0.37, 0.63 - sin(elevation * .pi / 180) * 0.78)
        let sunColor = mix([0.58, 0.72, 1], mix([1, 0.97, 0.88], [1, 0.62, 0.29], gold), day)
        let cold = 1 - smoothstep(-7, 16, degrees)
        let sky = mix([0.71, 0.85, 0.99], [0.56, 0.65, 0.76], clouds)
        let diffuse = mix(sky, [0.98, 0.68, 0.49], gold) + SIMD3<Float>(-0.04, 0, 0.065) * cold
        let ambient = mix([0.07, 0.115, 0.20], diffuse, day)
        let ice = mix([0.93, 0.96, 0.99], [0.52, 0.34, 0.23], gold)

        let intensity = weather.map { Float(min(1, sqrt($0.millimetersPerHour / 7))) }
        let rain: Float
        let snow: Float
        // 明确的雨雪观测优先。只有混合降水才按温度分配两相比例。
        switch weather?.kind {
        case .rain, .hail:
            rain = max(0.10, intensity ?? 0)
            snow = 0
        case .mixed:
            let liquid = 0.1 + 0.8 * smoothstep(-2, 3, degrees)
            rain = max(0.24, intensity ?? 0) * liquid
            snow = max(0.24, intensity ?? 0) * (1 - liquid)
        case .snow:
            rain = 0
            snow = max(0.24, intensity ?? 0)
        case .dry:
            rain = 0
            snow = 0
        case nil:
            rain = scene == .rain ? 0.86 : 0
            snow = scene == .snow ? 0.84 : 0
        }

        // 远处的能见度和近处的玻璃结雾是两件事。日晒升温使表面变干，冷湿时水膜逐渐结霜。
        let condensate = (1 - smoothstep(0.25, 5, spread)) * (1 - 0.65 * direct) * (1 - 0.42 * wind)
        let residue: Float
        if let weather {
            residue = weather.wetness(at: date, direct: direct)
        } else if scene == .dusk {
            residue = 0.94 * exp(-elapsed / 2200)
        } else if scene == .clock || scene == .live {
            // 无观测时保留雨窗自身的凝露，太阳升高后变薄，不虚构窗外正在降水。
            residue = 0.68 - 0.36 * direct
        } else {
            residue = 0
        }
        let frost = (1 - smoothstep(-5, 1, degrees + direct * 5)) * min(1, condensate + snow * 0.62 + residue)
        let wet = max(residue, min(1, rain * 2), condensate * 0.38) * (1 - frost * 0.88)
        let mist = min(1, 0.08 + 0.36 * wet + 0.44 * condensate + 0.16 * humidity * cold + frost * 0.18)
        return Self(
            hour: hour, lightPos: light, dayFactor: day, goldenFactor: gold, snowFactor: 1 - day,
            sunColor: sunColor, ambientColor: ambient, flutedBaseTint: mix([0.06, 0.08, 0.12], ice, day),
            isDark: day < 0.38, direct: direct, clouds: clouds, wetness: wet, mist: mist,
            rain: rain, snowfall: snow, wind: wind, crosswind: crosswind, fog: fog, frost: frost
        )
    }

    /// 按实际经过时间收敛，天气更新、定位到达或观测过期都不重置风场和粒子。
    func interpolated(toward target: Self, dt: Float) -> Self {
        let light = 1 - exp(-dt / 1.25)
        let water = 1 - exp(-dt / 2.6)
        func blend(_ a: Float, _ b: Float, _ amount: Float) -> Float {
            abs(b - a) < 0.0001 ? b : a + (b - a) * amount
        }
        return Self(
            hour: target.hour, lightPos: lightPos + (target.lightPos - lightPos) * light,
            dayFactor: blend(dayFactor, target.dayFactor, light), goldenFactor: blend(goldenFactor, target.goldenFactor, light),
            snowFactor: blend(snowFactor, target.snowFactor, light), sunColor: Self.mix(sunColor, target.sunColor, light),
            ambientColor: Self.mix(ambientColor, target.ambientColor, light), flutedBaseTint: Self.mix(flutedBaseTint, target.flutedBaseTint, light),
            isDark: target.isDark, direct: blend(direct, target.direct, light), clouds: blend(clouds, target.clouds, light),
            wetness: blend(wetness, target.wetness, water), mist: blend(mist, target.mist, water),
            rain: blend(rain, target.rain, light), snowfall: blend(snowfall, target.snowfall, light),
            wind: blend(wind, target.wind, light), crosswind: blend(crosswind, target.crosswind, light),
            fog: blend(fog, target.fog, water), frost: blend(frost, target.frost, water)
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
