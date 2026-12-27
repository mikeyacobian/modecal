import EventKit
import Foundation
import CoreGraphics

struct CalendarSnapshot: Sendable {
    let events: [CalendarEvent]
    let isDemo: Bool
}

/// Read-only EventKit adapter. No calendar/event construction or mutation APIs are used.
final class CalendarReader {
    lazy var store = EKEventStore()
    var accessState: CalendarAccessState {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: .authorized
        case .notDetermined: .notDetermined
        default: .denied
        }
    }
    var hasFullAccess: Bool { accessState == .authorized }

    static func descriptor(_ calendar: EKCalendar) -> CalendarDescriptor {
        let rgb = calendar.cgColor?.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil)?.components
        let color = rgb.map { CalendarColor(red: Double($0[0]), green: Double($0[1]), blue: Double($0[2])) } ?? .teal
        return CalendarDescriptor(id: calendar.calendarIdentifier, title: calendar.title, source: calendar.source?.title ?? "Calendar", color: color)
    }

    /// The production mapping is also exercised with unsaved EventKit fixtures in host tests.
    static func event(_ event: EKEvent, calendarID: String, set: CalendarSet) -> CalendarEvent? {
        guard let start = event.startDate, let end = event.endDate, end > start,
              event.status != .canceled, let source = event.calendar else { return nil }
        var names = (event.attendees ?? []).compactMap { $0.name ?? $0.url.absoluteString }
        if let organizer = event.organizer {
            let name = organizer.name ?? organizer.url.absoluteString
            if !names.contains(name) { names.insert(name, at: 0) }
        }
        return CalendarEvent(id: "\(calendarID)|\(event.eventIdentifier ?? "event")|\(start.timeIntervalSince1970)",
            title: event.title ?? "Untitled event", start: start, end: end, set: set,
            isAllDay: event.isAllDay, calendarID: calendarID, calendarName: source.title,
            calendarColor: descriptor(source).color, location: event.location, notes: event.notes,
            url: event.url, attendees: names.isEmpty ? nil : names)
    }

    func calendars(selection: CalendarSelection) -> [CalendarDescriptor] {
        if selection.demoEnabled { return DemoData.calendars }
        #if os(watchOS)
        if let payload = SharedSettings.loadSelectionPayload(), !payload.selection.demoEnabled {
            let local = hasFullAccess ? store.calendars(for: .event).map(Self.descriptor) : []
            return CalendarDescriptor.refreshingColors(in: payload.calendars, from: local)
        }
        #endif
        guard hasFullAccess else { return [] }
        return store.calendars(for: .event).map(Self.descriptor).sorted {
            ($0.source, $0.title) < ($1.source, $1.title)
        }
    }

    func snapshot(at date: Date, selection: CalendarSelection,
                  calendar: Calendar = .current) -> CalendarSnapshot {
        #if DEBUG && targetEnvironment(simulator)
        if let events = SimulationClock.injectedEvents {
            return CalendarSnapshot(events: events, isDemo: true)
        }
        #endif
        if selection.demoEnabled {
            return CalendarSnapshot(events: DemoData.events(on: date, calendar: calendar), isDemo: true)
        }
        var events: [CalendarEvent] = []
        if hasFullAccess {
            let catalog = calendars(selection: selection)
            let local = store.calendars(for: .event)
            let ids = Dictionary(uniqueKeysWithValues: local.compactMap { item -> (String, String)? in
                guard let canonical = CalendarDescriptor.canonicalID(for: Self.descriptor(item), catalog: catalog) else { return nil }
                return (item.calendarIdentifier, canonical)
            })
            // Keep the whole agenda horizon, including tomorrow's calendars, for rolling windows.
            // Per-mode membership is applied later in projection.
            let selected = local.filter { ids[$0.calendarIdentifier] != nil }
            if !selected.isEmpty {
                let start = calendar.startOfDay(for: date)
                let end = calendar.date(byAdding: .day, value: Agenda.horizonDays, to: start)!
                let predicate = store.predicateForEvents(withStart: start, end: end, calendars: selected)
                events = store.events(matching: predicate).compactMap { event -> CalendarEvent? in
                    guard let source = event.calendar, let canonical = ids[source.calendarIdentifier] else { return nil }
                    let role: CalendarSet = selection.contains(canonical, in: .work) ? .work : .family
                    return Self.event(event, calendarID: canonical, set: role)
                }
            }
        }
        #if os(watchOS)
        if let fallback = SharedSettings.eventSnapshot, fallback.isValid(at: date, demoEnabled: false) {
            // Fill calendars that have no local events (including missing Watch accounts).
            let locallyPresent = Set(events.compactMap(\.calendarID))
            events += fallback.events.filter { !locallyPresent.contains($0.calendarID ?? "") }
        }
        #endif
        return CalendarSnapshot(events: EventColors.applying(calendars(selection: selection), to: events), isDemo: false)
    }
}

/// Shared notification subscription used even when the phone's calendar picker is closed.
/// EventKit posts for event edits and calendar metadata/color changes alike.
final class CalendarChangeObservation: @unchecked Sendable {
    private let token: NSObjectProtocol
    init(reload: @escaping @Sendable () -> Void) {
        token = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: nil, queue: nil) { _ in
            reload()
        }
    }
    deinit { NotificationCenter.default.removeObserver(token) }
}
