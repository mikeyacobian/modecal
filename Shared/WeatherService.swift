import Foundation
#if canImport(CoreLocation)
import CoreLocation
#endif

/// WeatherKit is the preferred provider. Open-Meteo remains a fallback when WeatherKit
/// is not authorized yet (for example in the first ~30 minutes after enabling the capability).
protocol WeatherSource: Sendable {
    func forecast(at date: Date, location: WeatherLocation) async throws -> WeatherSourcePayload
}

struct WeatherSourcePayload: Sendable {
    var forecast: WeatherForecast
    var provider: WeatherProvider
    var attribution: WeatherAttributionInfo? = nil
    var primaryError: String? = nil
}

enum WeatherProvider: String, Codable, Sendable {
    case weatherKit, openMeteo, sample
    var title: String {
        switch self {
        case .weatherKit: "Apple Weather"
        case .openMeteo: "Open-Meteo"
        case .sample: "Sample weather"
        }
    }
}

struct WeatherAttributionInfo: Codable, Equatable, Sendable {
    var legalPageURL: URL
    var combinedMarkLightURL: URL
    var combinedMarkDarkURL: URL
    var combinedMarkLightData: Data? = nil
    var combinedMarkDarkData: Data? = nil
    static let legalFallback = URL(string: "https://weatherkit.apple.com/legal-attribution.html")!
    static let maxCachedMarkBytes = 64 * 1024

    func markData(forDarkScheme: Bool) -> Data? {
        forDarkScheme ? combinedMarkDarkData : combinedMarkLightData
    }

    static func fetchMarkData(from url: URL, session: URLSession? = nil) async -> Data? {
        if url.isFileURL {
            guard let data = try? Data(contentsOf: url),
                  !data.isEmpty, data.count <= maxCachedMarkBytes else { return nil }
            return data
        }
        let activeSession: URLSession
        let ownsSession: Bool
        if let session {
            activeSession = session
            ownsSession = false
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 3
            configuration.timeoutIntervalForResource = 4
            configuration.waitsForConnectivity = false
            activeSession = URLSession(configuration: configuration)
            ownsSession = true
        }
        defer { if ownsSession { activeSession.invalidateAndCancel() } }
        guard let (data, response) = try? await activeSession.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200,
              !data.isEmpty, data.count <= maxCachedMarkBytes else { return nil }
        return data
    }
}

enum WeatherKitAvailability {
    /// Detect Swift task cancellations as well as cancelled URLSession/WeatherKit requests.
    static func isCancellation(_ error: Error) -> Bool {
        var current: (any Error)? = error
        var depth = 0
        while let err = current, depth < 4 {
            if err is CancellationError { return true }
            if let urlError = err as? URLError, urlError.code == .cancelled { return true }
            let ns = err as NSError
            if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return true }
            current = ns.userInfo[NSUnderlyingErrorKey] as? any Error
            depth += 1
        }
        return false
    }

    /// 401 / not-authorized means the capability is not live yet; use Open-Meteo until it is.
    static func shouldFallback(toOpenMeteo error: Error) -> Bool {
        if isCancellation(error) { return false }
        let ns = error as NSError
        if ns.code == 401 { return true }
        if let urlError = error as? URLError, urlError.code == .userAuthenticationRequired { return true }
        let text = ([ns.domain, ns.localizedDescription, ns.localizedFailureReason, String(describing: error)]
            .compactMap { $0 })
            .joined(separator: " ")
            .lowercased()
        return text.contains("401") || text.contains("unauth") || text.contains("not authorized")
            || text.contains("not entitled") || text.contains("denied")
    }

    static func wmoCode(conditionName: String) -> Int {
        switch conditionName {
        case "clear", "hot": return 0
        case "mostlyClear", "partlyCloudy", "sunShowers": return 2
        case "cloudy", "windy", "breezy": return 3
        case "foggy", "haze", "smoky", "blowingDust": return 45
        case "drizzle", "heavyDrizzle": return 51
        case "rain", "heavyRain": return 61
        case "snow", "blizzard", "flurries", "sleet", "wintryMix", "freezingRain", "hail", "heavySnow": return 71
        case "thunderstorms", "strongStorms", "isolatedThunderstorms", "tropicalStorm", "hurricane": return 95
        default: return 3
        }
    }

    static func hourStart(_ date: Date, calendar: Calendar = .current) -> Date {
        calendar.dateInterval(of: .hour, for: date)?.start ?? date
    }

    static func describe(_ error: Error) -> String {
        func describeNS(_ ns: NSError, depth: Int = 0) -> String {
            var parts = ["domain=\(ns.domain)", "code=\(ns.code)", ns.localizedDescription]
            if let reason = ns.localizedFailureReason, !reason.isEmpty { parts.append(reason) }
            if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError, depth < 4 {
                parts.append("underlying: \(describeNS(underlying, depth: depth + 1))")
            }
            return parts.joined(separator: " | ")
        }
        return "\(type(of: error)): \(describeNS(error as NSError))"
    }
}

struct DemoWeatherSource: WeatherSource {
    func forecast(at date: Date, location: WeatherLocation) async throws -> WeatherSourcePayload {
        WeatherSourcePayload(forecast: DemoWeather.forecast(at: date), provider: .sample)
    }
}

struct OpenMeteoSource: WeatherSource {
    static func url(for location: WeatherLocation) -> URL {
        var components = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        components.queryItems = [
            URLQueryItem(name: "latitude", value: String(format: "%.4f", location.latitude)),
            URLQueryItem(name: "longitude", value: String(format: "%.4f", location.longitude)),
            URLQueryItem(name: "hourly", value: "temperature_2m,weather_code,is_day"),
            URLQueryItem(name: "temperature_unit", value: "fahrenheit"),
            URLQueryItem(name: "timeformat", value: "unixtime"),
            URLQueryItem(name: "timezone", value: "auto"),
            URLQueryItem(name: "forecast_days", value: "3")
        ]
        return components.url!
    }

    func forecast(at date: Date, location: WeatherLocation) async throws -> WeatherSourcePayload {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 3
        configuration.timeoutIntervalForResource = 4
        configuration.waitsForConnectivity = false
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(from: Self.url(for: location))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return WeatherSourcePayload(forecast: try Self.decode(data, at: date), provider: .openMeteo)
    }

    static func decode(_ data: Data, at date: Date) throws -> WeatherForecast {
        struct Response: Decodable {
            struct Hours: Decodable {
                let time: [Double]
                let temperature_2m: [Double]
                let weather_code: [Int]
                let is_day: [Int]
            }
            let hourly: Hours
        }
        let h = try JSONDecoder().decode(Response.self, from: data).hourly
        guard !h.time.isEmpty, h.time.count == h.temperature_2m.count,
              h.time.count == h.weather_code.count, h.time.count == h.is_day.count else {
            throw URLError(.cannotParseResponse)
        }
        let hours = h.time.indices.map { index in
            HourlyWeather(date: Date(timeIntervalSince1970: h.time[index]),
                          fahrenheit: h.temperature_2m[index], code: h.weather_code[index], isDay: h.is_day[index] == 1)
        }
        return WeatherForecast(fetchedAt: date, hours: hours)
    }
}

struct FallbackWeatherSource: WeatherSource {
    var primary: any WeatherSource
    var fallback: any WeatherSource

    func forecast(at date: Date, location: WeatherLocation) async throws -> WeatherSourcePayload {
        do {
            return try await primary.forecast(at: date, location: location)
        } catch {
            if WeatherKitAvailability.isCancellation(error) { throw error }
            guard WeatherKitAvailability.shouldFallback(toOpenMeteo: error) else { throw error }
            try Task.checkCancellation()
            var payload = try await fallback.forecast(at: date, location: location)
            payload.primaryError = WeatherKitAvailability.describe(error)
            return payload
        }
    }
}

#if canImport(WeatherKit) && (os(iOS) || os(watchOS))
import WeatherKit
#if canImport(CoreLocation)
import CoreLocation
#endif

struct WeatherKitSource: WeatherSource {
    func forecast(at date: Date, location: WeatherLocation) async throws -> WeatherSourcePayload {
        let coordinate = CLLocation(latitude: location.latitude, longitude: location.longitude)
        let hourly = try await WeatherService.shared.weather(for: coordinate, including: .hourly)
        let calendar = Calendar.current
        let hours = hourly.map { hour in
            HourlyWeather(
                date: WeatherKitAvailability.hourStart(hour.date, calendar: calendar),
                fahrenheit: hour.temperature.converted(to: .fahrenheit).value,
                code: WeatherKitAvailability.wmoCode(conditionName: String(describing: hour.condition)),
                isDay: hour.isDaylight,
                symbolName: hour.symbolName)
        }
        let attribution = try? await WeatherService.shared.attribution
        let info: WeatherAttributionInfo?
        if let attribution {
            async let darkData = WeatherAttributionInfo.fetchMarkData(from: attribution.combinedMarkDarkURL)
            async let lightData = WeatherAttributionInfo.fetchMarkData(from: attribution.combinedMarkLightURL)
            info = WeatherAttributionInfo(
                legalPageURL: attribution.legalPageURL,
                combinedMarkLightURL: attribution.combinedMarkLightURL,
                combinedMarkDarkURL: attribution.combinedMarkDarkURL,
                combinedMarkLightData: await lightData,
                combinedMarkDarkData: await darkData)
        } else {
            info = nil
        }
        return WeatherSourcePayload(forecast: WeatherForecast(fetchedAt: date, hours: Array(hours)),
                                    provider: .weatherKit, attribution: info)
    }
}
#endif

enum ModeCalWeatherProviders {
    static var preferred: any WeatherSource {
        #if canImport(WeatherKit) && (os(iOS) || os(watchOS))
        FallbackWeatherSource(primary: WeatherKitSource(), fallback: OpenMeteoSource())
        #else
        OpenMeteoSource()
        #endif
    }
}

enum WeatherOrigin: String, Sendable {
    case live, cached, sample
    var title: String { self == .live ? "Live forecast" : self == .cached ? "Cached forecast" : "Sample weather" }
}

struct WeatherResult: Sendable {
    let forecast: WeatherForecast
    let origin: WeatherOrigin
    let place: ResolvedWeatherLocation
    var provider: WeatherProvider = .sample
    var attribution: WeatherAttributionInfo? = nil
    var primaryError: String? = nil
}

private struct WeatherCache: Codable {
    var forecast: WeatherForecast
    var latitude: Double
    var longitude: Double
    var provider: WeatherProvider?
    var attribution: WeatherAttributionInfo?
}

/// One short request at most every 30 minutes per location, also after failures. App + widget share the cache.
actor WeatherRepository {
    static let shared = WeatherRepository()
    private let defaults: UserDefaults?
    private let source: any WeatherSource
    init(suiteName: String = SharedSettings.appGroup, source: any WeatherSource = ModeCalWeatherProviders.preferred) {
        defaults = UserDefaults(suiteName: suiteName)
        self.source = source
    }

    func resolvedPlace(now: Date = .now) -> ResolvedWeatherLocation {
        WeatherLocationResolver.resolve(
            watch: SharedSettings.loadWatchLocation(defaults: defaults),
            phone: SharedSettings.loadPhoneLocation(defaults: defaults),
            fallback: SharedSettings.loadDefaultLocation(defaults: defaults),
            now: now)
    }

    private func cached() -> WeatherCache? {
        guard let data = defaults?.data(forKey: "weather.forecast.v1") else { return nil }
        if let cache = try? JSONDecoder().decode(WeatherCache.self, from: data) { return cache }
        // Legacy cache was a bare forecast for fixed Boston coordinates.
        if let forecast = try? JSONDecoder().decode(WeatherForecast.self, from: data) {
            return WeatherCache(forecast: forecast, latitude: WeatherLocation.boston.latitude,
                                longitude: WeatherLocation.boston.longitude, provider: .openMeteo)
        }
        return nil
    }

    private func covers(_ forecast: WeatherForecast, date: Date) -> Bool {
        forecast.covers(ModeSchedule.window(at: date))
    }

    private func matches(_ cache: WeatherCache, _ location: WeatherLocation) -> Bool {
        abs(cache.latitude - location.latitude) < 0.01 && abs(cache.longitude - location.longitude) < 0.01
    }

    func available(at date: Date, now: Date = .now) -> WeatherResult {
        let place = resolvedPlace(now: now)
        if let cache = cached(), matches(cache, place.location), covers(cache.forecast, date: date),
           date.timeIntervalSince(cache.forecast.fetchedAt) < 24 * 3600 {
            return WeatherResult(forecast: cache.forecast, origin: .cached, place: place,
                                 provider: cache.provider ?? .openMeteo, attribution: cache.attribution)
        }
        return WeatherResult(forecast: DemoWeather.forecast(at: date), origin: .sample, place: place, provider: .sample)
    }

    func refresh(at date: Date, now: Date = .now) async -> WeatherResult {
        let place = resolvedPlace(now: now)
        let attemptKey = "weather.attempt.v4"
        let attemptLocationKey = "weather.attempt.location.v4"
        let lastAttempt = defaults?.object(forKey: attemptKey) as? Date ?? .distantPast
        let lastAttemptLocation = defaults?.string(forKey: attemptLocationKey)
        let lastAttemptProvider = defaults?.string(forKey: "weather.attempt.provider.v4")
        let placeKey = String(format: "%.2f,%.2f", place.location.latitude, place.location.longitude)
        let samePlace = lastAttemptLocation == placeKey
        // A legacy Open-Meteo-only cache should not block the first WeatherKit attempt.
        if samePlace, lastAttemptProvider != nil, date.timeIntervalSince(lastAttempt) < 30 * 60 {
            return available(at: date, now: now)
        }
        let previousAttempt = defaults?.object(forKey: attemptKey) as? Date
        let previousAttemptLocation = defaults?.string(forKey: attemptLocationKey)
        defaults?.set(date, forKey: attemptKey)
        defaults?.set(placeKey, forKey: attemptLocationKey)
        do {
            let payload = try await source.forecast(at: date, location: place.location)
            guard covers(payload.forecast, date: date) else { return available(at: date, now: now) }
            var attribution = payload.attribution
            if let existing = cached()?.attribution, var incoming = attribution {
                if incoming.combinedMarkDarkData == nil, incoming.combinedMarkDarkURL == existing.combinedMarkDarkURL {
                    incoming.combinedMarkDarkData = existing.combinedMarkDarkData
                }
                if incoming.combinedMarkLightData == nil, incoming.combinedMarkLightURL == existing.combinedMarkLightURL {
                    incoming.combinedMarkLightData = existing.combinedMarkLightData
                }
                attribution = incoming
            }
            let cache = WeatherCache(forecast: payload.forecast, latitude: place.location.latitude,
                                     longitude: place.location.longitude, provider: payload.provider,
                                     attribution: attribution)
            if let data = try? JSONEncoder().encode(cache) {
                defaults?.set(data, forKey: "weather.forecast.v1")
            }
            defaults?.set(payload.provider.rawValue, forKey: "weather.attempt.provider.v4")
            if let error = payload.primaryError {
                defaults?.set(error, forKey: "weather.lastError.v1")
            } else {
                defaults?.removeObject(forKey: "weather.lastError.v1")
            }
            return WeatherResult(forecast: payload.forecast, origin: .live, place: place,
                                 provider: payload.provider, attribution: attribution,
                                 primaryError: payload.primaryError)
        } catch let error where WeatherKitAvailability.isCancellation(error) {
            if let previousAttempt { defaults?.set(previousAttempt, forKey: attemptKey) }
            else { defaults?.removeObject(forKey: attemptKey) }
            if let previousAttemptLocation { defaults?.set(previousAttemptLocation, forKey: attemptLocationKey) }
            else { defaults?.removeObject(forKey: attemptLocationKey) }
            return available(at: date, now: now)
        } catch {
            defaults?.set("failed", forKey: "weather.attempt.provider.v4")
            defaults?.set(WeatherKitAvailability.describe(error), forKey: "weather.lastError.v1")
            var result = available(at: date, now: now)
            result.primaryError = WeatherKitAvailability.describe(error)
            return result
        }
    }
}

#if canImport(CoreLocation)
/// When-in-use, reduced-accuracy fixes for the Watch or iPhone. The widget only reads the cache.
@MainActor
final class DeviceLocationMonitor: NSObject, CLLocationManagerDelegate {
    enum Role { case watch, phone }
    static let watch = DeviceLocationMonitor(role: .watch)
    static let phone = DeviceLocationMonitor(role: .phone)

    private let role: Role
    private let manager = CLLocationManager()
    private var geocoding = false

    private init(role: Role) {
        self.role = role
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
        manager.distanceFilter = 500
        #if !os(watchOS)
        manager.pausesLocationUpdatesAutomatically = true
        #endif
    }

    func start() {
        switch manager.authorizationStatus {
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        case .authorizedAlways, .authorizedWhenInUse:
            manager.requestLocation()
        default:
            clearStoredFix()
        }
    }

    func refresh() { start() }

    private func clearStoredFix() {
        switch role {
        case .watch: SharedSettings.clearWatchLocation()
        case .phone: SharedSettings.clearPhoneLocation()
        }
    }

    private func store(_ location: WeatherLocation) {
        switch role {
        case .watch: SharedSettings.applyWatchLocation(location)
        case .phone: SharedSettings.applyPhoneLocation(location)
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in start() }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let fix = locations.last else { return }
        let coordinate = fix.coordinate
        Task { @MainActor in
            var location = WeatherLocation(latitude: coordinate.latitude, longitude: coordinate.longitude,
                                           name: "Current location")
            if !geocoding {
                geocoding = true
                if let mark = try? await CLGeocoder().reverseGeocodeLocation(fix) {
                    let parts = [mark.first?.locality, mark.first?.administrativeArea].compactMap { $0 }
                    if !parts.isEmpty { location.name = parts.joined(separator: ", ") }
                    else if let name = mark.first?.name, !name.isEmpty { location.name = name }
                }
                geocoding = false
            }
            store(location)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {
        // Keep the last valid fix; resolver freshness handles a stale one.
    }
}
#endif
