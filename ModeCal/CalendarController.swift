import EventKit
import Observation
import SwiftUI
import WidgetKit

@MainActor @Observable
final class CalendarController {
    private let reader = CalendarReader()
    var selection = SharedSettings.runtimeSelection()
    var display = SharedSettings.loadDisplay()
    var focus = SharedSettings.focusGroup
    var schedule = SharedSettings.schedule
    var weather = DemoWeather.forecast(at: .now)
    var weatherOrigin: WeatherOrigin = .sample
    var weatherProvider: WeatherProvider = .sample
    var weatherAttribution: WeatherAttributionInfo? = nil
    var weatherPlace = WeatherLocationResolver.resolve(watch: nil, phone: nil, fallback: .boston)
    var calendars: [CalendarDescriptor] = []
    var events: [CalendarEvent] = []
    var hasAccess = false
    var isDemo = false
    var isRequesting = false
    var errorMessage: String?

    func refresh() {
        selection = SharedSettings.runtimeSelection()
        display = SharedSettings.loadDisplay()
        focus = SharedSettings.focusGroup
        schedule = SharedSettings.schedule
        hasAccess = reader.hasFullAccess
        calendars = reader.calendars(selection: selection)
        if let filter = selection.appliedFocus {
            calendars += filter.calendars.filter { item in !calendars.contains { $0.id == item.id } }
        }
        let snapshot = reader.snapshot(at: SimulationClock.now, selection: selection)
        events = snapshot.events
        isDemo = snapshot.isDemo
        WidgetCenter.shared.reloadAllTimelines()
    }

    func requestAccess() async {
        isRequesting = true
        defer { isRequesting = false }
        do {
            let granted = try await reader.store.requestFullAccessToEvents()
            errorMessage = granted ? nil : "ModeCal only reads calendars already on this device. Allow Full Access in Settings → Privacy & Security → Calendars."
        } catch {
            errorMessage = "Calendar access is unavailable. Allow Full Access in Settings → Privacy & Security → Calendars."
        }
        refresh()
    }

    func update(_ id: String, in set: CalendarGroup, enabled: Bool) {
        selection.set(id, in: set, enabled: enabled, available: calendars)
        save()
    }



    func setGroup(_ group: CalendarGroup) {
        SharedSettings.watchOverride = group
        refresh()
    }

    func setFocusPreview(_ preview: FocusPreview) {
        display.focusPreview = preview
        saveDisplay()
    }

    func refreshServices() async {
        focus = SharedSettings.focusGroup
        if let date = SimulationClock.injectedDate {
            weather = DemoWeather.forecast(at: date)
            weatherOrigin = .sample
            weatherProvider = .sample
            weatherAttribution = nil
            weatherPlace = SharedSettings.resolvedPlace()
            WidgetCenter.shared.reloadAllTimelines()
            return
        }
        let result = await WeatherRepository.shared.refresh(at: SimulationClock.now)
        weather = result.forecast
        weatherOrigin = result.origin
        weatherProvider = result.provider
        weatherAttribution = result.attribution
        weatherPlace = result.place
        WidgetCenter.shared.reloadAllTimelines()
    }

    private func saveDisplay() {
        SharedSettings.saveDisplay(display)
        refresh()
    }

    private func save() {
        var payload = SelectionSyncPayload(selection: selection, calendars: calendars)
        if let previous = SharedSettings.loadSelectionPayload(), previous.updatedAt >= payload.updatedAt {
            payload.updatedAt = previous.updatedAt.addingTimeInterval(0.001)
        }
        SharedSettings.applySelectionPayload(payload)
        WatchFocusSync.shared.flush()
        refresh()
    }
}
