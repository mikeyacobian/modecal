import Foundation

struct HourlyWeather: Codable, Equatable, Identifiable, Sendable {
    let date: Date
    let fahrenheit: Double
    let code: Int
    let isDay: Bool
    var symbolName: String? = nil
    var id: Date { date }
    var temperature: String { "\(Int(fahrenheit.rounded()))°" }
    /// Spoken condition paired with the visible symbol and temperature.
    var conditionText: String {
        switch code {
        case 0: "Clear"
        case 1, 2: "Partly"
        case 3: "Cloud"
        case 45, 48: "Fog"
        case 51...57: "Drizzle"
        case 61...67, 80...82: "Rain"
        case 71...77, 85, 86: "Snow"
        case 95...99: "Storm"
        default: "Cloud"
        }
    }
    var symbol: String {
        if let symbolName, !symbolName.isEmpty { return symbolName }
        switch code {
        case 0: return isDay ? "sun.max.fill" : "moon.stars.fill"
        case 1, 2: return isDay ? "cloud.sun.fill" : "cloud.moon.fill"
        case 3: return "cloud.fill"
        case 45, 48: return "cloud.fog.fill"
        case 51...57: return "cloud.drizzle.fill"
        case 61...67, 80...82: return "cloud.rain.fill"
        case 71...77, 85, 86: return "cloud.snow.fill"
        case 95...99: return "cloud.bolt.rain.fill"
        default: return "cloud.fill"
        }
    }
}

struct WeatherForecast: Codable, Equatable, Sendable {
    let fetchedAt: Date
    let hours: [HourlyWeather]

    /// A usable cache must cover every visible hour, including those after midnight.
    func covers(_ window: DateInterval, calendar: Calendar = .current) -> Bool {
        WeatherAxis.dates(in: window).allSatisfy { date in
            let hourStart = calendar.dateInterval(of: .hour, for: date)!.start
            return hours.contains { abs($0.date.timeIntervalSince(hourStart)) < 1 }
        }
    }
}

struct WeatherColumn: Identifiable, Sendable {
    let date: Date
    let fraction: Double
    let weather: HourlyWeather
    var id: Date { date }
}

enum WeatherAxis {
    static func dates(in window: DateInterval) -> [Date] {
        guard window.duration > 0 else { return [] }
        var dates: [Date] = []
        var date = window.start
        while date < window.end {
            dates.append(date)
            date = date.addingTimeInterval(3600)
        }
        return dates
    }

    /// Uses the exact event window. A missing forecast hour gets a deterministic sample.
    static func columns(in window: DateInterval, forecast: WeatherForecast?,
                        calendar: Calendar = .current) -> [WeatherColumn] {
        dates(in: window).map { date in
            let hourStart = calendar.dateInterval(of: .hour, for: date)!.start
            let weather = forecast?.hours.first { abs($0.date.timeIntervalSince(hourStart)) < 1 }
                ?? DemoWeather.hour(at: date, calendar: calendar)
            return WeatherColumn(date: date,
                fraction: date.timeIntervalSince(window.start) / window.duration, weather: weather)
        }
    }
}

enum DemoWeather {
    static func hour(at date: Date, calendar: Calendar = .current) -> HourlyWeather {
        let hour = calendar.component(.hour, from: date)
        let temperatures = [43.0, 42, 41, 40, 40, 41, 42, 44, 46, 48, 50, 52,
                            53, 54, 54, 53, 51, 49, 47, 46, 45, 44, 44, 43]
        return HourlyWeather(date: date, fahrenheit: temperatures[hour],
                             code: [0, 2, 3, 2][hour % 4], isDay: (7..<17).contains(hour))
    }
    static func forecast(at date: Date, calendar: Calendar = .current) -> WeatherForecast {
        let start = calendar.startOfDay(for: date)
        let end = calendar.date(byAdding: .day, value: 2, to: start)!
        var hours: [HourlyWeather] = []
        var tick = start
        while tick < end {
            hours.append(hour(at: tick, calendar: calendar))
            tick = tick.addingTimeInterval(3600)
        }
        return WeatherForecast(fetchedAt: date, hours: hours)
    }
}


/// A named coordinate used for weather. Device fixes expire; the user default does not.
struct WeatherLocation: Codable, Equatable, Sendable {
    static let boston = WeatherLocation(latitude: 42.36, longitude: -71.06, name: "Boston, MA", updatedAt: Date(timeIntervalSince1970: 0))
    static let defaultContextKey = "modecal.defaultLocation.v1"
    static let phoneContextKey = "modecal.phoneLocation.v1"
    static let watchContextKey = "modecal.watchLocation.v1"
    static let didChange = Notification.Name("ModeCal.weatherLocationChanged")
    static let isRemoteKey = "modecal.weatherLocation.isRemote"

    var latitude: Double
    var longitude: Double
    var name: String
    var updatedAt: Date = .now

    var isValid: Bool {
        latitude.isFinite && longitude.isFinite &&
        (-90...90).contains(latitude) && (-180...180).contains(longitude) &&
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var summary: String { "\(name) · \(String(format: "%.2f, %.2f", latitude, longitude))" }
}

enum WeatherLocationSource: String, Sendable {
    case watch, phone, fallback
    var title: String {
        switch self {
        case .watch: "Watch location"
        case .phone: "iPhone location"
        case .fallback: "Default location"
        }
    }
}

struct ResolvedWeatherLocation: Equatable, Sendable {
    var location: WeatherLocation
    var source: WeatherLocationSource
}

enum WeatherLocationResolver {
    /// A device fix older than this is treated as unavailable.
    static let deviceFixLifetime: TimeInterval = 24 * 3600

    /// Watch first, then iPhone, then the user-editable default (Boston if the default is invalid).
    static func resolve(watch: WeatherLocation?, phone: WeatherLocation?, fallback: WeatherLocation,
                        now: Date = .now) -> ResolvedWeatherLocation {
        let defaultLocation = fallback.isValid ? fallback : .boston
        if let watch, isCurrentDeviceFix(watch, now: now) {
            return ResolvedWeatherLocation(location: watch, source: .watch)
        }
        if let phone, isCurrentDeviceFix(phone, now: now) {
            return ResolvedWeatherLocation(location: phone, source: .phone)
        }
        return ResolvedWeatherLocation(location: defaultLocation, source: .fallback)
    }

    static func isCurrentDeviceFix(_ location: WeatherLocation, now: Date = .now) -> Bool {
        location.isValid && now.timeIntervalSince(location.updatedAt) < deviceFixLifetime
    }
}
