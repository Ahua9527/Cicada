import AppKit
import CicadaUI
import CoreLocation
import Security
import WeatherKit

private actor WeatherAttributionCache {
    static let shared = WeatherAttributionCache()
    private var cached: WeatherAttribution?

    func attribution(from service: WeatherService) async throws -> WeatherAttribution {
        if let cached {
            return cached
        }
        let fetched = try await service.attribution
        cached = fetched
        return fetched
    }
}

/// 一次授权动作只取一次位置。各块屏幕共享同一份天气，离开实况时立即停止。
@MainActor
final class ShieldWeatherController: NSObject, @preconcurrency CLLocationManagerDelegate {
    typealias WeatherFetcher = @Sendable (CLLocation, Date?) async throws -> ShieldWeather?
    typealias SleepFunction = @Sendable (TimeInterval) async -> Void

    static let minimumRefreshDelay: TimeInterval = 30
    static let maximumRefreshDelay: TimeInterval = 1800
    static let failureBackoffSchedule: [TimeInterval] = [60, 120, 300, 900]

    private weak var model: PrivacyShieldModel?
    /// 复用单个 CLLocationManager 实例，避免反复创建一次性对象读取 authorizationStatus 建立多余 XPC。
    private var locationManager: CLLocationManager?
    private var isSessionActive = false
    private var requested = false
    private(set) var isPermissionDenied = false
    private var timeout: Task<Void, Never>?
    private var refresh: Task<Void, Never>?
    private var lastLocation: CLLocation?
    private let weatherFetcher: WeatherFetcher
    private let sleep: SleepFunction

    private var sharedLocationManager: CLLocationManager {
        if let locationManager {
            return locationManager
        }
        let created = CLLocationManager()
        created.desiredAccuracy = kCLLocationAccuracyThreeKilometers
        locationManager = created
        return created
    }

    init(
        model: PrivacyShieldModel,
        weatherFetcher: @escaping WeatherFetcher = ShieldWeatherController.fetch,
        sleep: @escaping SleepFunction = { seconds in
            try? await Task.sleep(for: .seconds(seconds))
        }
    ) {
        self.model = model
        self.weatherFetcher = weatherFetcher
        self.sleep = sleep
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
        locationManager?.delegate = nil
        locationManager?.stopUpdatingLocation()
        isSessionActive = false
        requested = false
        NotificationCenter.default.removeObserver(self)
        timeout?.cancel()
        timeout = nil
        refresh?.cancel()
        refresh = nil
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
        guard Self.isAuthorized(sharedLocationManager.authorizationStatus) else {
            unavailable("定位未授权或服务已关闭")
            return
        }
        // 开幕帘或切换材质时，复用正在进行的定位与实况请求。
        if isSessionActive, model.environment.scene == .live { return }
        if model.environment.scene == .live,
           let location = lastLocation,
           let weather = model.environment.weather,
           Date() < weather.expires
        {
            if !isPermissionDenied && (refresh == nil || refresh?.isCancelled == true) {
                timeout?.cancel()
                startWeatherRefreshLoop(for: location, initialDelay: Self.refreshDelay(for: weather))
            }
            return
        }
        begin(allowWhenEngaged: true)
    }

    private func begin(allowWhenEngaged: Bool = false) {
        guard let model else { return }
        let manager = sharedLocationManager
        let currentStatus = manager.authorizationStatus
        let isAuthorized = Self.isAuthorized(currentStatus)
        if model.isEngaged && !(allowWhenEngaged && isAuthorized) { return }
        if !NSApp.isActive && !isAuthorized { return }
        stop()
        model.environment = ShieldEnvironment(.live, status: isAuthorized ? "正在获取大致位置" : "等待定位许可")
        isSessionActive = true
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
        guard isSessionActive, manager === locationManager else { return }
        requestIfReady()
    }

    @objc private func requestIfReady() {
        guard isSessionActive, let manager = locationManager else { return }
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
        guard isSessionActive, manager === locationManager else { return }
        unavailable((error as? CLError)?.code == .denied ? "定位未授权" : "暂时无法定位")
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard isSessionActive, manager === locationManager, let model else { return }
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
        guard model.supportsWeatherKit, !isPermissionDenied else {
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

    func startWeatherRefreshLoop(for location: CLLocation, initialDelay: TimeInterval) {
        refresh?.cancel()
        guard !isPermissionDenied else {
            model?.environment.status = "当前构建没有 WeatherKit 权限"
            refresh = nil
            return
        }
        let fetcher = weatherFetcher
        let sleepFn = sleep
        refresh = Task { [weak self, weak model] in
            if initialDelay > 0 {
                await sleepFn(initialDelay)
                guard !Task.isCancelled, self != nil, model != nil else { return }
            }
            var lastRain: Date? = model?.environment.weather?.lastRain
            var consecutiveFailures = 0
            repeat {
                do {
                    let sample = try await fetcher(location, lastRain)
                    guard !Task.isCancelled, self != nil else { return }
                    if let sample {
                        consecutiveFailures = 0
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
                        consecutiveFailures += 1
                        model?.environment.status = "天气数据无效或已过期"
                    }
                } catch WeatherError.permissionDenied {
                    guard !Task.isCancelled, let self else { return }
                    self.isPermissionDenied = true
                    model?.environment.status = "当前构建没有 WeatherKit 权限"
                    self.refresh = nil
                    return
                } catch {
                    guard !Task.isCancelled, self != nil else { return }
                    consecutiveFailures += 1
                    // 错误详情可能带有位置或服务请求信息，不输出。
                    model?.environment.status = "天气服务不可用或离线"
                }
                let wait = Self.refreshDelay(
                    for: model?.environment.weather,
                    consecutiveFailures: consecutiveFailures
                )
                await sleepFn(wait)
            } while !Task.isCancelled && self != nil && model != nil
        }
    }

    nonisolated static func failureBackoffDelay(consecutiveFailures: Int) -> TimeInterval {
        let index = min(max(0, consecutiveFailures - 1), failureBackoffSchedule.count - 1)
        return failureBackoffSchedule[index]
    }

    /// 过期前先更新，并强制保底 >= 30s 防止临近过期空转；失败时按 60s → 120s → 300s → 900s 指数退避。
    nonisolated static func refreshDelay(
        for weather: ShieldWeather?,
        now: Date = Date(),
        consecutiveFailures: Int = 0
    ) -> TimeInterval {
        refreshDelay(expiresAt: weather?.expires, now: now, consecutiveFailures: consecutiveFailures)
    }

    nonisolated static func refreshDelay(
        expiresAt: Date?,
        now: Date = Date(),
        consecutiveFailures: Int = 0
    ) -> TimeInterval {
        if consecutiveFailures > 0 {
            return failureBackoffDelay(consecutiveFailures: consecutiveFailures)
        }
        guard let expiresAt else { return 120 }
        let remaining = expiresAt.timeIntervalSince(now)
        guard remaining > 0 else { return 120 }
        let raw = remaining > 60 ? min(maximumRefreshDelay, remaining - 60) : remaining
        return max(minimumRefreshDelay, raw)
    }

    /// 仅在非网络/离线/超时/取消/权限拒绝的逐小时查询异常时回退单独请求 `.current`，避免离线双倍请求放大。
    nonisolated static func shouldFallbackToCurrentOnly(after error: Error) -> Bool {
        if error is CancellationError { return false }
        if let weatherError = error as? WeatherError, weatherError == .permissionDenied {
            return false
        }
        if error is URLError { return false }

        var current: NSError? = error as NSError
        var depth = 0
        while let nsError = current, depth < 6 {
            let domain = nsError.domain
            if domain == NSURLErrorDomain
                || domain == (kCFErrorDomainCFNetwork as String)
                || domain == NSPOSIXErrorDomain
            {
                return false
            }
            current = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
            depth += 1
        }
        return true
    }

    nonisolated private static func fetch(for location: CLLocation, previousRain: Date?) async throws -> ShieldWeather? {
        let service = WeatherService.shared
        let now = Date()
        let start = now.addingTimeInterval(-6 * 3600)
        async let attribution = WeatherAttributionCache.shared.attribution(from: service)
        let current: CurrentWeather
        let past: [HourWeather]
        do {
            let (conditions, hours) = try await service.weather(
                for: location, including: .current, .hourly(startDate: start, endDate: now)
            )
            current = conditions
            // 只用已经结束的整小时，不能把预报或降雨概率当作历史。
            past = hours.filter { $0.date >= start && $0.date.addingTimeInterval(3600) <= now }
        } catch {
            guard shouldFallbackToCurrentOnly(after: error) else {
                throw error
            }
            // 历史降雨只用于模拟窗上残留水珠，仅在逐小时数据集缺失时单独请求实况。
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
