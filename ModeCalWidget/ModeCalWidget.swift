import SwiftUI
import WidgetKit

struct ModeCalEntry: TimelineEntry {
    let date: Date
    let events: [CalendarEvent]
    let isDemo: Bool
    var widgetGroup: CalendarGroup = .automatic
    var settings = DisplaySettings()
    var focus: CalendarGroup? = nil
    var schedule: ScheduleRule = .default
    var selection = CalendarSelection(demoEnabled: true)
    var projectedDate: Date? = nil
    var weather: WeatherForecast? = nil
    var weatherProvider: WeatherProvider = .sample
    var weatherAttribution: WeatherAttributionInfo? = nil
    var projection: TimelineProjection {
        TimelineProjection(date: projectedDate ?? date, events: events, widget: widgetGroup,
                           settings: settings, focus: focus, schedule: schedule, selection: selection)
    }
    static func demo(at date: Date, group: CalendarGroup = .automatic) -> ModeCalEntry {
        var selection = CalendarSelection(demoEnabled: true)
        selection.defaultRouting = true
        return ModeCalEntry(date: date, events: DemoData.events(on: date), isDemo: true,
                     widgetGroup: group, selection: selection, weather: DemoWeather.forecast(at: date))
    }
}

struct ModeCalProvider: AppIntentTimelineProvider {
    // watchOS 26+ offers its own configuration UI. Older systems get named presets.
    func recommendations() -> [AppIntentRecommendation<CalendarGroupIntent>] {
        if #available(watchOS 26, *) { return [] }
        return [AppIntentRecommendation(intent: CalendarGroupIntent(), description: "Calendars")]
    }

    func placeholder(in context: Context) -> ModeCalEntry {
        .demo(at: DemoData.date(hour: 13, minute: 10))
    }

    func snapshot(for configuration: CalendarGroupIntent, in context: Context) async -> ModeCalEntry {
        return await snapshot(group: configuration.group, preview: context.isPreview)
    }

    func snapshot(group: CalendarGroup, preview: Bool) async -> ModeCalEntry {
        if preview { return .demo(at: DemoData.date(hour: 13, minute: 10), group: group) }
        let now = SimulationClock.now
        let snapshot = CalendarReader().snapshot(at: now, selection: SharedSettings.runtimeSelection())
        let weather = await WeatherRepository.shared.available(at: now)
        return ModeCalEntry(date: SimulationClock.injectedDate == nil ? now : .now, events: snapshot.events, isDemo: snapshot.isDemo,
            widgetGroup: group, settings: SharedSettings.loadDisplay(),
            focus: SharedSettings.focusGroup, schedule: SharedSettings.schedule, selection: SharedSettings.runtimeSelection(),
            projectedDate: SimulationClock.injectedDate, weather: weather.forecast,
            weatherProvider: weather.provider, weatherAttribution: weather.attribution)
    }

    func timeline(for configuration: CalendarGroupIntent, in context: Context) async -> Timeline<ModeCalEntry> {
        return await timeline(group: configuration.group, preview: context.isPreview)
    }

    func timeline(group: CalendarGroup, preview: Bool) async -> Timeline<ModeCalEntry> {
        if preview {
            return Timeline(entries: [.demo(at: DemoData.date(hour: 13, minute: 10), group: group)], policy: .never)
        }
        let now = SimulationClock.now
        let calendar = Calendar.current
        let reader = CalendarReader()
        let selection = SharedSettings.runtimeSelection()
        let settings = SharedSettings.loadDisplay()
        let focus = SharedSettings.focusGroup
        let schedule = SharedSettings.schedule
        let snapshot = reader.snapshot(at: now, selection: selection, calendar: calendar)
        if SimulationClock.injectedDate != nil {
            // A real entry date makes WidgetKit select the injected one-shot immediately.
            let entry = ModeCalEntry(date: .now, events: snapshot.events, isDemo: snapshot.isDemo,
                widgetGroup: group, settings: settings, focus: focus, schedule: schedule, selection: selection,
                projectedDate: now, weather: DemoWeather.forecast(at: now))
            return Timeline(entries: [entry], policy: .never)
        }
        let weather = await WeatherRepository.shared.refresh(at: now)
        let entries = ModeSchedule.entryDates(from: now, events: snapshot.events, schedule: schedule, calendar: calendar).map { date in
            // The reader already includes the next seven days. Keep that same data
            // before and after midnight so crossing events and tomorrow's events agree.
            return ModeCalEntry(date: date, events: snapshot.events, isDemo: snapshot.isDemo,
                widgetGroup: group, settings: settings, focus: focus, schedule: schedule, selection: selection, weather: weather.forecast,
                    weatherProvider: weather.provider, weatherAttribution: weather.attribution)
        }
        return Timeline(entries: entries, policy: .after(now.addingTimeInterval(30 * 60)))
    }
}

struct ModeCalWidgetView: View {
    let entry: ModeCalEntry
    var body: some View {
        CalendarTimelineView(projection: entry.projection, isDemo: entry.isDemo, compact: true, weather: entry.weather,
                       weatherProvider: entry.weatherProvider, weatherAttribution: entry.weatherAttribution)
            .modifier(AlwaysOnContent())
            .containerBackground(for: .widget) { Color.black }
            .widgetURL(AgendaLink.url(at: entry.projectedDate ?? entry.date, events: entry.events,
                                      widget: entry.widgetGroup, settings: entry.settings, focus: entry.focus,
                                      schedule: entry.schedule, selection: entry.selection))
    }
}

struct ModeCalWidget: Widget {
    let kind = SharedSettings.configurableWidgetKind
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: kind, intent: CalendarGroupIntent.self, provider: ModeCalProvider()) { entry in
            ModeCalWidgetView(entry: entry)
        }
        .configurationDisplayName("Calendars")
        .description("Selected calendars and hourly weather.")
        .supportedFamilies([.accessoryRectangular])
    }
}

/// Keep existing static complications working after upgrading to configurable widgets.
/// WidgetKit cannot migrate a static instance with no intent to AppIntentConfiguration.
struct ExistingFaceProvider: TimelineProvider {
    func placeholder(in context: Context) -> ModeCalEntry { ModeCalProvider().placeholder(in: context) }
    func getSnapshot(in context: Context, completion: @escaping @Sendable (ModeCalEntry) -> Void) {
        let preview = context.isPreview
        Task {
            completion(await ModeCalProvider().snapshot(group: .automatic, preview: preview))
        }
    }
    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<ModeCalEntry>) -> Void) {
        let preview = context.isPreview
        Task {
            completion(await ModeCalProvider().timeline(group: .automatic, preview: preview))
        }
    }
}

struct ExistingFaceWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: SharedSettings.widgetKind, provider: ExistingFaceProvider()) { entry in
            ModeCalWidgetView(entry: entry)
        }
        .configurationDisplayName("Calendars")
        .description("Follows the active mode, or all calendars selected in Modes.")
        .supportedFamilies([.accessoryRectangular])
    }
}

@main
struct ModeCalWidgets: WidgetBundle {
    var body: some Widget {
        ModeCalWidget()
        ExistingFaceWidget()
    }
}

#Preview("Work hours", as: .accessoryRectangular) { ModeCalWidget() } timeline: {
    ModeCalEntry.demo(at: DemoData.date(hour: 13, minute: 10))
}
#Preview("Evening", as: .accessoryRectangular) { ModeCalWidget() } timeline: {
    ModeCalEntry.demo(at: DemoData.date(hour: 17, minute: 40))
}
