import Foundation
#if canImport(WidgetKit)
import WidgetKit
#endif

enum SharedSettings {
    static let appGroup = "group.com.mikeyacobian.modecal.codex"
    static let widgetKind = "ModeCalTimeline"
    static let configurableWidgetKind = "ModeCalTimeline.configured"
    private static let key = "calendarSelection.v1"

    static func load(defaults: UserDefaults? = UserDefaults(suiteName: appGroup)) -> CalendarSelection {
        let selection = defaults?.data(forKey: key).flatMap {
            try? JSONDecoder().decode(CalendarSelection.self, from: $0)
        } ?? CalendarSelection()
        return migrateLegacyFilter(into: selection, defaults: defaults)
    }

    /// App and widget share the mode filter, temporary Watch override, and union fallback.
    static func runtimeSelection(arguments: [String] = ProcessInfo.processInfo.arguments) -> CalendarSelection {
        var value = load()
        value.defaultRouting = true
        value.appliedFocus = focusPayload?.selection
        if let watchOverride {
            value.appliedFocus = watchOverride == .automatic ? nil : FocusCalendarSet(mode: watchOverride)
        }
        value.demoEnabled = false
        #if DEBUG && targetEnvironment(simulator)
        value.demoEnabled = DemoLaunchPolicy.enabled(arguments: arguments, debugSimulator: true) ||
            (Bundle.main.bundleURL.pathExtension == "appex" &&
             UserDefaults(suiteName: appGroup)?.bool(forKey: "debug.demo.session") == true)
        if value.demoEnabled {
            let defaults = UserDefaults(suiteName: appGroup)
            let fromArgument = arguments.firstIndex(of: "--debug-default-ids").flatMap { index in
                arguments.indices.contains(index + 1) ? arguments[index + 1].components(separatedBy: ",") : nil
            }
            let ids = fromArgument ?? (Bundle.main.bundleURL.pathExtension == "appex" ? defaults?.stringArray(forKey: "debug.default.ids") : nil)
            if let ids { value.demoEverythingIDs = ids.contains("*") ? nil : Set(ids) }
        }
        #endif
        return value
    }

    /// Keep the former default IDs in Everything and fold a leftover calendar-list
    /// filter into an existing membership once. Never enroll newly discovered calendars.
    private static func migrateLegacyFilter(into selection: CalendarSelection, defaults: UserDefaults?) -> CalendarSelection {
        guard defaults?.bool(forKey: "legacyFilterMembershipMigrated.v1") != true,
              let data = defaults?.data(forKey: FocusSyncPayload.contextKey),
              let filter = (try? JSONDecoder().decode(FocusSyncPayload.self, from: data))?.selection,
              filter.mode == nil, !filter.calendars.isEmpty else { return selection }
        var migrated = selection
        let group = CalendarGroup.modes.first {
            $0.title.caseInsensitiveCompare(filter.label ?? "") == .orderedSame || $0.rawValue == filter.label?.lowercased()
        } ?? .everything
        switch group {
        case .work: migrated.workIDs.formUnion(filter.calendarIDs)
        case .family: migrated.familyIDs.formUnion(filter.calendarIDs)
        case .everything: migrated.everythingIDs = (migrated.everythingIDs ?? []).union(filter.calendarIDs)
        case .automatic: break
        }
        if let encoded = try? JSONEncoder().encode(migrated) { defaults?.set(encoded, forKey: key) }
        defaults?.set(true, forKey: "legacyFilterMembershipMigrated.v1")
        return migrated
    }

    static func save(_ selection: CalendarSelection, defaults: UserDefaults? = UserDefaults(suiteName: appGroup)) {
        let saved = selection.persisted()
        guard let data = try? JSONEncoder().encode(saved) else { return }
        defaults?.set(data, forKey: key)
        reloadWidgets()
    }
}


extension SharedSettings {
    static var schedule: ScheduleRule { loadSchedulePayload()?.schedule ?? .default }

    static func loadSchedulePayload(defaults: UserDefaults? = UserDefaults(suiteName: appGroup)) -> ScheduleSyncPayload? {
        guard let data = defaults?.data(forKey: ScheduleSyncPayload.contextKey) else { return nil }
        return try? JSONDecoder().decode(ScheduleSyncPayload.self, from: data)
    }

    @discardableResult
    static func applySchedulePayload(_ payload: ScheduleSyncPayload,
                                     defaults: UserDefaults? = UserDefaults(suiteName: appGroup)) -> Bool {
        guard payload.schedule.isValid,
              loadSchedulePayload(defaults: defaults).map({ $0.updatedAt < payload.updatedAt }) ?? true,
              let data = try? JSONEncoder().encode(payload) else { return false }
        defaults?.set(data, forKey: ScheduleSyncPayload.contextKey)
        return true
    }

    /// Persist the last sent/received context independently on each device.
    static var focusPayload: FocusSyncPayload? {
        get {
            guard let data = UserDefaults(suiteName: appGroup)?.data(forKey: FocusSyncPayload.contextKey)
            else { return nil }
            return try? JSONDecoder().decode(FocusSyncPayload.self, from: data)
        }
        set {
            let defaults = UserDefaults(suiteName: appGroup)
            if let newValue, let data = try? JSONEncoder().encode(newValue) {
                defaults?.set(data, forKey: FocusSyncPayload.contextKey)
            } else {
                defaults?.removeObject(forKey: FocusSyncPayload.contextKey)
            }
        }
    }

    /// nil follows Focus; .automatic is the Watch's All choice, with no mode label.
    static var watchOverride: CalendarGroup? {
        get {
            UserDefaults(suiteName: appGroup)?.string(forKey: "watchModeOverride.v1").flatMap(CalendarGroup.init(rawValue:))
        }
        set {
            UserDefaults(suiteName: appGroup)?.set(newValue?.rawValue, forKey: "watchModeOverride.v1")
            reloadWidgets()
        }
    }

    @discardableResult
    static func applyFocusPayload(_ payload: FocusSyncPayload) -> Bool {
        if let previous = focusPayload, previous.updatedAt >= payload.updatedAt { return false }
        _ = load() // Preserve a stored calendar-list filter before a new activation replaces it.
        watchOverride = nil
        focusPayload = payload
        _ = load()
        reloadWidgets()
        return true
    }

    static func loadDisplay() -> DisplaySettings {
        guard let data = UserDefaults(suiteName: appGroup)?.data(forKey: "displaySettings.v1"),
              var settings = try? JSONDecoder().decode(DisplaySettings.self, from: data)
        else { return DisplaySettings() }
        #if !targetEnvironment(simulator)
        settings.focusPreview = .off
        #endif
        return settings
    }

    static func saveDisplay(_ settings: DisplaySettings) {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        UserDefaults(suiteName: appGroup)?.set(data, forKey: "displaySettings.v1")
    }

    static var focusGroup: CalendarGroup? {
        get {
            guard let raw = UserDefaults(suiteName: appGroup)?.string(forKey: "focusGroup.v1"),
                  let group = CalendarGroup(rawValue: raw), group != .automatic else { return nil }
            return group
        }
        set { UserDefaults(suiteName: appGroup)?.set(newValue?.rawValue, forKey: "focusGroup.v1") }
    }
}

/// A frozen clock shared with the widget for simulator-only, one-shot face checks.
/// WidgetKit entry dates remain real dates; only the projected calendar date is injected.
enum SimulationClock {
    static var injectedDate: Date? {
        #if DEBUG && targetEnvironment(simulator)
        return UserDefaults(suiteName: SharedSettings.appGroup)?.object(forKey: "debug.clock.v1") as? Date
        #else
        return nil
        #endif
    }
    static var now: Date { injectedDate ?? .now }

    static var injectedEvents: [CalendarEvent]? {
        #if DEBUG && targetEnvironment(simulator)
        guard let data = UserDefaults(suiteName: SharedSettings.appGroup)?.data(forKey: "debug.events.v1") else { return nil }
        return try? JSONDecoder().decode([CalendarEvent].self, from: data)
        #else
        return nil
        #endif
    }

    static func configure(arguments: [String]) {
        #if DEBUG && targetEnvironment(simulator)
        let defaults = UserDefaults(suiteName: SharedSettings.appGroup)
        defaults?.set(DemoLaunchPolicy.enabled(arguments: arguments, debugSimulator: true), forKey: "debug.demo.session")
        defaults?.removeObject(forKey: "debug.default.ids")
        if let index = arguments.firstIndex(of: "--debug-default-ids"), arguments.indices.contains(index + 1) {
            defaults?.set(arguments[index + 1].components(separatedBy: ","), forKey: "debug.default.ids")
        }
        // A test hook exercises the same payload consumed by Watch/widget projection.
        if arguments.contains("--debug-focus-clear") { SharedSettings.applyFocusPayload(FocusSyncPayload(selection: nil)) }
        if let index = arguments.firstIndex(of: "--debug-focus-payload"), arguments.indices.contains(index + 1),
           let data = arguments[index + 1].data(using: .utf8),
           let payload = try? JSONDecoder().decode(FocusSyncPayload.self, from: data) {
            SharedSettings.applyFocusPayload(payload)
        }
        if let index = arguments.firstIndex(of: "--debug-selection-payload"), arguments.indices.contains(index + 1),
           let data = arguments[index + 1].data(using: .utf8),
           let payload = try? JSONDecoder().decode(SelectionSyncPayload.self, from: data) {
            SharedSettings.applySelectionPayload(payload)
        }
        if let index = arguments.firstIndex(of: "--debug-watch-override"), arguments.indices.contains(index + 1),
           let group = CalendarGroup(rawValue: arguments[index + 1]) {
            SharedSettings.watchOverride = group
        }
        if arguments.contains("--debug-clock-off") {
            defaults?.removeObject(forKey: "debug.clock.v1")
            defaults?.removeObject(forKey: "debug.events.v1")
        }
        if let index = arguments.firstIndex(of: "--debug-date"), arguments.indices.contains(index + 1),
           let date = ISO8601DateFormatter().date(from: arguments[index + 1]) {
            defaults?.set(date, forKey: "debug.clock.v1")
        }
        if let index = arguments.firstIndex(of: "--debug-lane-fixture"), arguments.indices.contains(index + 1),
           let name = LaneFixtures.Name(rawValue: arguments[index + 1]) {
            let day = injectedDate ?? Calendar.current.startOfDay(for: Date())
            let clock = LaneFixtures.clock(for: name, on: day)
            defaults?.set(clock, forKey: "debug.clock.v1")
            if let data = try? JSONEncoder().encode(LaneFixtures.events(name, on: day)) {
                defaults?.set(data, forKey: "debug.events.v1")
            }
        }
        if !arguments.contains("--debug-date") && !arguments.contains("--debug-lane-fixture") {
            defaults?.removeObject(forKey: "debug.clock.v1")
            defaults?.removeObject(forKey: "debug.events.v1")
        }
        if arguments.contains("--debug-notes") {
            let day = injectedDate ?? Date()
            let event = CalendarEvent(id: "modecal.fixture.notes", title: "Data boards", start: ModeSchedule.time(18, on: day),
                end: ModeSchedule.time(19, on: day), set: .work, calendarID: DemoData.work.id,
                calendarName: "Work", calendarColor: DemoData.work.color, notes: WatchNotes.kanbanFixture)
            if let data = try? JSONEncoder().encode([event]) { defaults?.set(data, forKey: "debug.events.v1") }
        }
        if arguments.contains("--debug-haircut") {
            let day = injectedDate ?? Date()
            let events = [CalendarEvent(id: "modecal.fixture.haircut", title: "Haircut appointment - Main Street Barber…",
                start: ModeSchedule.time(18, on: day), end: ModeSchedule.time(19, on: day),
                set: .family, calendarID: DemoData.personal.id, calendarName: "Personal", calendarColor: DemoData.personal.color,
                location: "Barber shop", notes: "Sample appointment for Watch layout checks.")]
            if let data = try? JSONEncoder().encode(events) { defaults?.set(data, forKey: "debug.events.v1") }
        }
        // Headless screenshot fixtures use the production snapshot/projection path.
        if let index = arguments.firstIndex(of: "--debug-events-payload"), arguments.indices.contains(index + 1),
           let data = arguments[index + 1].data(using: .utf8),
           let events = try? JSONDecoder().decode([CalendarEvent].self, from: data),
           let encoded = try? JSONEncoder().encode(events) {
            defaults?.set(encoded, forKey: "debug.events.v1")
        }
        #endif
    }
}

extension SharedSettings {
    static func reloadWidgets() {
        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadAllTimelines()
        #endif
    }

    static func loadSelectionPayload(defaults: UserDefaults? = UserDefaults(suiteName: appGroup)) -> SelectionSyncPayload? {
        guard let data = defaults?.data(forKey: SelectionSyncPayload.contextKey),
              let payload = try? JSONDecoder().decode(SelectionSyncPayload.self, from: data) else { return nil }
        return payload.normalized()
    }

    @discardableResult
    static func applySelectionPayload(_ payload: SelectionSyncPayload,
                                      defaults: UserDefaults? = UserDefaults(suiteName: appGroup)) -> Bool {
        let sanitized = payload.normalized()
        guard loadSelectionPayload(defaults: defaults).map({ $0.updatedAt < sanitized.updatedAt }) ?? true,
              let data = try? JSONEncoder().encode(sanitized) else { return false }
        defaults?.set(data, forKey: SelectionSyncPayload.contextKey)
        save(sanitized.selection, defaults: defaults)
        return true
    }

    static var eventSnapshot: EventSnapshotPayload? {
        get {
            guard let data = UserDefaults(suiteName: appGroup)?.data(forKey: EventSnapshotPayload.contextKey) else { return nil }
            return try? JSONDecoder().decode(EventSnapshotPayload.self, from: data)
        }
        set {
            let defaults = UserDefaults(suiteName: appGroup)
            if let newValue, let data = try? JSONEncoder().encode(newValue) {
                defaults?.set(data, forKey: EventSnapshotPayload.contextKey)
            } else { defaults?.removeObject(forKey: EventSnapshotPayload.contextKey) }
        }
    }

    static func resolvedPlace(defaults: UserDefaults? = UserDefaults(suiteName: appGroup),
                              now: Date = .now) -> ResolvedWeatherLocation {
        WeatherLocationResolver.resolve(
            watch: loadWatchLocation(defaults: defaults),
            phone: loadPhoneLocation(defaults: defaults),
            fallback: loadDefaultLocation(defaults: defaults),
            now: now)
    }

        static func loadDefaultLocation(defaults: UserDefaults? = UserDefaults(suiteName: appGroup)) -> WeatherLocation {
        if let data = defaults?.data(forKey: WeatherLocation.defaultContextKey),
           let location = try? JSONDecoder().decode(WeatherLocation.self, from: data), location.isValid {
            return location
        }
        return .boston
    }

    @discardableResult
    static func applyDefaultLocation(_ location: WeatherLocation,
                                     defaults: UserDefaults? = UserDefaults(suiteName: appGroup),
                                     isRemote: Bool = false) -> Bool {
        guard location.isValid,
              loadDefaultLocation(defaults: defaults).updatedAt < location.updatedAt ||
              loadStoredDefault(defaults: defaults) == nil,
              let data = try? JSONEncoder().encode(location) else { return false }
        defaults?.set(data, forKey: WeatherLocation.defaultContextKey)
        NotificationCenter.default.post(name: WeatherLocation.didChange, object: nil,
                                        userInfo: [WeatherLocation.isRemoteKey: isRemote])
        return true
    }

    private static func loadStoredDefault(defaults: UserDefaults?) -> WeatherLocation? {
        guard let data = defaults?.data(forKey: WeatherLocation.defaultContextKey) else { return nil }
        return try? JSONDecoder().decode(WeatherLocation.self, from: data)
    }

    static func loadPhoneLocation(defaults: UserDefaults? = UserDefaults(suiteName: appGroup)) -> WeatherLocation? {
        loadDeviceLocation(key: WeatherLocation.phoneContextKey, defaults: defaults)
    }

    static func loadWatchLocation(defaults: UserDefaults? = UserDefaults(suiteName: appGroup)) -> WeatherLocation? {
        loadDeviceLocation(key: WeatherLocation.watchContextKey, defaults: defaults)
    }

    @discardableResult
    static func applyPhoneLocation(_ location: WeatherLocation,
                                   defaults: UserDefaults? = UserDefaults(suiteName: appGroup),
                                   isRemote: Bool = false) -> Bool {
        applyDeviceLocation(location, key: WeatherLocation.phoneContextKey, defaults: defaults, isRemote: isRemote)
    }

    @discardableResult
    static func applyWatchLocation(_ location: WeatherLocation,
                                   defaults: UserDefaults? = UserDefaults(suiteName: appGroup),
                                   isRemote: Bool = false) -> Bool {
        applyDeviceLocation(location, key: WeatherLocation.watchContextKey, defaults: defaults, isRemote: isRemote)
    }

    static func clearPhoneLocation(defaults: UserDefaults? = UserDefaults(suiteName: appGroup)) {
        guard defaults?.object(forKey: WeatherLocation.phoneContextKey) != nil else { return }
        defaults?.removeObject(forKey: WeatherLocation.phoneContextKey)
        NotificationCenter.default.post(name: WeatherLocation.didChange, object: nil,
                                        userInfo: [WeatherLocation.isRemoteKey: false])
    }

    static func clearWatchLocation(defaults: UserDefaults? = UserDefaults(suiteName: appGroup)) {
        guard defaults?.object(forKey: WeatherLocation.watchContextKey) != nil else { return }
        defaults?.removeObject(forKey: WeatherLocation.watchContextKey)
        NotificationCenter.default.post(name: WeatherLocation.didChange, object: nil,
                                        userInfo: [WeatherLocation.isRemoteKey: false])
    }

    private static func loadDeviceLocation(key: String, defaults: UserDefaults?) -> WeatherLocation? {
        guard let data = defaults?.data(forKey: key),
              let location = try? JSONDecoder().decode(WeatherLocation.self, from: data), location.isValid else {
            return nil
        }
        return location
    }

    @discardableResult
    private static func applyDeviceLocation(_ location: WeatherLocation, key: String,
                                            defaults: UserDefaults?, isRemote: Bool) -> Bool {
        guard location.isValid,
              loadDeviceLocation(key: key, defaults: defaults).map({ $0.updatedAt < location.updatedAt }) ?? true,
              let data = try? JSONEncoder().encode(location) else { return false }
        defaults?.set(data, forKey: key)
        NotificationCenter.default.post(name: WeatherLocation.didChange, object: nil,
                                        userInfo: [WeatherLocation.isRemoteKey: isRemote])
        return true
    }

    static func encodeWeatherLocations(into context: inout [String: Any]) throws {
        context[WeatherLocation.defaultContextKey] = try JSONEncoder().encode(loadDefaultLocation())
        if let phone = loadPhoneLocation() {
            context[WeatherLocation.phoneContextKey] = try JSONEncoder().encode(phone)
        }
        if let watch = loadWatchLocation() {
            context[WeatherLocation.watchContextKey] = try JSONEncoder().encode(watch)
        }
    }

    @discardableResult
    static func applyWeatherLocations(defaultData: Data?, phoneData: Data?, watchData: Data?,
                                      defaults: UserDefaults? = UserDefaults(suiteName: appGroup)) -> Bool {
        var changed = false
        if let defaultData, let location = try? JSONDecoder().decode(WeatherLocation.self, from: defaultData),
           applyDefaultLocation(location, defaults: defaults, isRemote: true) { changed = true }
        if let phoneData, let location = try? JSONDecoder().decode(WeatherLocation.self, from: phoneData),
           applyPhoneLocation(location, defaults: defaults, isRemote: true) { changed = true }
        if let watchData, let location = try? JSONDecoder().decode(WeatherLocation.self, from: watchData),
           applyWatchLocation(location, defaults: defaults, isRemote: true) { changed = true }
        return changed
    }
}

/// Observes local weather-location updates (GPS fixes or user default changes)
/// while ignoring updates applied from remote WatchConnectivity payloads.
final class WeatherLocationChangeObservation: @unchecked Sendable {
    private let token: NSObjectProtocol
    init(onLocalChange: @escaping @Sendable () -> Void) {
        token = NotificationCenter.default.addObserver(forName: WeatherLocation.didChange, object: nil, queue: nil) { notification in
            if (notification.userInfo?[WeatherLocation.isRemoteKey] as? Bool) == true { return }
            onLocalChange()
        }
    }
    deinit { NotificationCenter.default.removeObserver(token) }
}
