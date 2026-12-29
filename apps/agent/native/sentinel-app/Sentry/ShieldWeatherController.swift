import AppKit
import CicadaUI
import CoreLocation
import Security
import WeatherKit

/// 一次授权动作只取一次位置。各块屏幕共享同一份天气，离开实况时立即停止。
@MainActor
final class ShieldWeatherController: NSObject, @preconcurrency CLLocationManagerDelegate {
    private weak var model: PrivacyShieldModel?
    private var manager: CLLocationManager?
    private var requested = false
    private var timeout: Task<Void, Never>?
    private var refresh: Task<Void, Never>?
    private var lastLocation: CLLocation?

    init(model: PrivacyShieldModel) {
        self.model = model
        super.init()
        if let task = SecTaskCreateFromSelf(nil) {
            model.supportsWeatherKit = SecTaskCopyValueForEntitlement(
                task, "com.apple.developer.weatherkit" as CFString, nil
            ) as? Bool == true
        }
        model.onRequestWeather = { [weak self] in self?.begin() }
        model.onStopWeather = { [weak self] in self?.stop() }
    }

    func stop() {
        manager?.delegate = nil
        manager?.stopUpdatingLocation()
        manager = nil
        requested = false
        NotificationCenter.default.removeObserver(self)
        timeout?.cancel()
        refresh?.cancel()
    }

    private func unavailable(_ reason: String) {
        stop()
        lastLocation = nil
        model?.environment = ShieldEnvironment(.live, status: reason)
    }

    private static func isAuthorized(_ status: CLAuthorizationStatus) -> Bool {
        status == .authorizedAlways
    }

    /// 若用户已在引导页或系统设置中授予过定位权限，静默启动或恢复本地日照与天气定时刷新（绝不触发系统弹窗）。
    func beginIfAlreadyAuthorized() {
        guard let model else { return }
        guard Self.isAuthorized(CLLocationManager().authorizationStatus) else {
            unavailable("定位未授权或服务已关闭")
            return
        }
        // 开幕帘或切换材质时，复用正在进行的定位与实况请求。
        if manager != nil, model.environment.scene == .live { return }
        if model.environment.scene == .live,
           let location = lastLocation,
           let weather = model.environment.weather,
           Date() < weather.expires
        {
            if refresh == nil || refresh?.isCancelled == true {
                timeout?.cancel()
                startWeatherRefreshLoop(for: location, initialDelay: Self.refreshDelay(for: weather))
            }
            return
        }
        begin(allowWhenEngaged: true)
    }

    private func begin(allowWhenEngaged: Bool = false) {
        guard let model else { return }
        let currentStatus = CLLocationManager().authorizationStatus
        let isAuthorized = Self.isAuthorized(currentStatus)
        if model.isEngaged && !(allowWhenEngaged && isAuthorized) { return }
        if !NSApp.isActive && !isAuthorized { return }
        stop()
        model.environment = ShieldEnvironment(.live, status: isAuthorized ? "正在获取大致位置" : "等待定位许可")
        let manager = CLLocationManager()
        self.manager = manager
        manager.desiredAccuracy = kCLLocationAccuracyThreeKilometers
        manager.delegate = self
        NotificationCenter.default.addObserver(
            self, selector: #selector(requestIfReady),
            name: NSApplication.didBecomeActiveNotification, object: nil
        )
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))
            guard !Task.isCancelled else { return }
            self?.unavailable("定位超时")
        }
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        } else {
            requestIfReady()
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard manager === self.manager else { return }
        requestIfReady()
    }

    @objc private func requestIfReady() {
        guard let manager else { return }
        switch manager.authorizationStatus {
        case .authorizedAlways:
            guard !requested else { return }
            requested = true
            model?.environment.status = "正在获取大致位置"
            manager.requestLocation()
        case .denied, .restricted:
            unavailable("定位未授权或服务已关闭")
        case .notDetermined:
            if requested { unavailable("定位授权已重置") }
        @unknown default:
            unavailable("定位不可用")
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard manager === self.manager else { return }
        unavailable((error as? CLError)?.code == .denied ? "定位未授权" : "暂时无法定位")
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard manager === self.manager, let model else { return }
        timeout?.cancel()
        guard let fix = locations.last, (0...25_000).contains(fix.horizontalAccuracy),
              (-1200...30).contains(fix.timestamp.timeIntervalSinceNow),
              CLLocationCoordinate2DIsValid(fix.coordinate) else {
            unavailable("定位无效或已过期")
            return
        }
        // 约 5 km 网格；精确位置不传给着色层或天气服务。
        let latitude = (fix.coordinate.latitude * 20).rounded() / 20
        let longitude = (fix.coordinate.longitude * 20).rounded() / 20
        model.environment = ShieldEnvironment(latitude: latitude, longitude: longitude, status: "正在获取天气")
        // 预热没有拿到实况时，最多保留五分钟粗略位置。
        expireIfIdle(after: 300)
        guard model.supportsWeatherKit else {
            model.environment.status = "当前构建没有 WeatherKit 权限"
            return
        }

        let location = CLLocation(latitude: latitude, longitude: longitude)
        lastLocation = location
        startWeatherRefreshLoop(for: location, initialDelay: 0)
    }

    private func expireIfIdle(after delay: TimeInterval) {
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, let model = self.model, !model.isEngaged else { return }
            self.lastLocation = nil
            model.selectScene(.clock)
        }
    }

    private func startWeatherRefreshLoop(for location: CLLocation, initialDelay: TimeInterval) {
        refresh?.cancel()
        refresh = Task { [weak self, weak model] in
            if initialDelay > 0 {
                try? await Task.sleep(for: .seconds(initialDelay))
                guard !Task.isCancelled, self != nil, model != nil else { return }
            }
            var lastRain: Date? = model?.environment.weather?.lastRain
            repeat {
                do {
                    let sample = try await Self.fetch(for: location, previousRain: lastRain)
                    guard !Task.isCancelled, self != nil else { return }
                    if let sample {
                        lastRain = sample.lastRain
                        model?.environment.weather = sample
                        model?.environment.status = ""
                        if model?.isEngaged == false {
                            // 预热成功后停止轮询，首次开帘仍可直接使用有效实况。
                            self?.stop()
                            self?.expireIfIdle(after: sample.expires.timeIntervalSinceNow)
                            return
                        }
                    } else {
                        model?.environment.status = "天气数据无效或已过期"
                    }
                } catch {
                    guard !Task.isCancelled, self != nil else { return }
                    // 错误详情可能带有位置或服务请求信息，不输出。
                    model?.environment.status = "天气服务不可用或离线"
                }
                let wait = Self.refreshDelay(for: model?.environment.weather)
                try? await Task.sleep(for: .seconds(wait))
            } while !Task.isCancelled && self != nil && model != nil
        }
    }

    // 过期前先更新；若服务仍返回同一份观测，等它到期再取，避免循环请求。
    private static func refreshDelay(for weather: ShieldWeather?) -> TimeInterval {
        guard let remaining = weather?.expires.timeIntervalSinceNow, remaining > 0 else { return 120 }
        return remaining > 60 ? min(1800, remaining - 60) : remaining
    }

    private static func fetch(for location: CLLocation, previousRain: Date?) async throws -> ShieldWeather? {
        let service = WeatherService.shared
        let now = Date()
        let start = now.addingTimeInterval(-6 * 3600)
        async let attribution = service.attribution
        let current: CurrentWeather
        let past: [HourWeather]
        do {
            let (conditions, hours) = try await service.weather(
                for: location, including: .current, .hourly(startDate: start, endDate: now)
            )
            current = conditions
            // 只用已经结束的整小时，不能把预报或降雨概率当作历史。
            past = hours.filter { $0.date >= start && $0.date.addingTimeInterval(3600) <= now }
        } catch WeatherError.permissionDenied {
            throw WeatherError.permissionDenied
        } catch {
            // 历史降雨只用于模拟窗上残留水珠，缺失时单独请求实况。
            try Task.checkCancellation()
            current = try await service.weather(for: location, including: .current)
            past = []
        }
        // WeatherKit 的速度 Measurement 转为 mm/h，不能照搬 REST 响应的单位。
        let intensity = current.precipitationIntensity.converted(to: .metersPerSecond).value * 3_600_000
        let kind: ShieldWeather.Kind
        switch current.condition {
        case .blizzard, .blowingSnow, .flurries, .heavySnow, .snow, .sunFlurries: kind = .snow
        case .sleet, .wintryMix: kind = .mixed
        case .hail: kind = .hail
        case .rain, .drizzle, .freezingDrizzle, .freezingRain, .heavyRain, .sunShowers: kind = .rain
        default: kind = intensity > 0 ? .rain : .dry
        }
        var lastRain = previousRain
        for hour in past where hour.precipitation == .rain || hour.precipitation == .mixed {
            guard hour.precipitationAmount.converted(to: .millimeters).value > 0 else { continue }
            lastRain = max(lastRain ?? .distantPast, hour.date.addingTimeInterval(1800))
        }
        if kind == .rain || kind == .mixed { lastRain = current.date }
        return try await ShieldWeather(
            observed: current.date, expires: current.metadata.expirationDate,
            clouds: current.cloudCover, kind: kind, millimetersPerHour: intensity,
            wind: current.wind.speed.converted(to: .metersPerSecond).value,
            celsius: current.temperature.converted(to: .celsius).value, humidity: current.humidity,
            lastRain: lastRain, hasHistory: !past.isEmpty, credit: attribution, now: Date(),
            windDirection: current.wind.direction.converted(to: .degrees).value,
            dewPoint: current.dewPoint.converted(to: .celsius).value,
            visibility: current.visibility.converted(to: .meters).value,
            foggy: current.condition == .foggy
        )
    }
}
