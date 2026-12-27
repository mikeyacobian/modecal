import Foundation

struct ScheduleSyncPayload: Codable, Equatable, Sendable {
    static let contextKey = "modecal.schedule.v1"
    let schedule: ScheduleRule
    var updatedAt: Date = .now
}

/// A Focus filter picks an existing ModeCal mode. Legacy calendar fields decode only
/// to preserve memberships when upgrading the earlier calendar-list filter.
struct FocusCalendarSet: Codable, Equatable, Sendable {
    var mode: CalendarGroup? = nil
    let calendars: [CalendarDescriptor]
    let label: String?
    var calendarIDs: Set<String> { Set(calendars.map(\.id)) }
    var displayName: String { mode?.title ?? "" }

    init(mode: CalendarGroup) {
        self.mode = mode == .automatic ? nil : mode
        calendars = []
        label = nil
    }

    init(calendars: [CalendarDescriptor], label: String? = nil) {
        var seen = Set<String>()
        self.calendars = calendars.filter { seen.insert($0.id).inserted }
        let clean = label?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.label = clean.flatMap { $0.isEmpty ? nil : String($0.prefix(60)) }
    }

    private enum CodingKeys: String, CodingKey { case mode, calendars, label }
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let raw = try values.decodeIfPresent(String.self, forKey: .mode)
        mode = raw.flatMap(CalendarGroup.init(rawValue:)).flatMap { $0 == .automatic ? nil : $0 }
        calendars = try values.decodeIfPresent([CalendarDescriptor].self, forKey: .calendars) ?? []
        label = try values.decodeIfPresent(String.self, forKey: .label)
    }
}

enum SyncClock {
    /// Ensure a locally authored update strictly advances past any previously
    /// accepted timestamp, even when the paired device's clock is ahead.
    static func nextTimestamp(after previous: Date?, now: Date = .now) -> Date {
        guard let previous, previous >= now else { return now }
        return previous.addingTimeInterval(0.001)
    }
}

struct FocusSyncPayload: Codable, Equatable, Sendable {
    static let contextKey = "modecal.focus.v2"
    let selection: FocusCalendarSet?
    let updatedAt: Date
    init(selection: FocusCalendarSet?, updatedAt: Date = .now) {
        self.selection = selection
        self.updatedAt = updatedAt
    }

    /// Only mint and broadcast a new Focus payload when no payload has been
    /// recorded yet or the resolved Focus selection actually changed.
    /// Re-minting `nil` on every foreground would advance `updatedAt` and
    /// wipe a manual Watch mode override.
    static func shouldApplyReconciliation(current: FocusSyncPayload?, incoming: FocusCalendarSet?) -> Bool {
        guard let current else { return true }
        return current.selection != incoming
    }

    private enum CodingKeys: String, CodingKey { case selection, updatedAt }
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        selection = try values.decode(FocusCalendarSet?.self, forKey: .selection)
        updatedAt = try values.decode(Date.self, forKey: .updatedAt)
    }
    func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(selection, forKey: .selection)
        try values.encode(updatedAt, forKey: .updatedAt)
    }
}

/// One complete phone-owned mapping plus the canonical calendar catalog.
struct SelectionSyncPayload: Codable, Equatable, Sendable {
    static let contextKey = "modecal.selection.v1"
    let selection: CalendarSelection
    let calendars: [CalendarDescriptor]
    var updatedAt: Date = .now

    init(selection: CalendarSelection, calendars: [CalendarDescriptor], updatedAt: Date = .now) {
        self.selection = selection.persisted()
        self.calendars = calendars
        self.updatedAt = updatedAt
    }

    func normalized() -> SelectionSyncPayload {
        SelectionSyncPayload(selection: selection.persisted(), calendars: calendars, updatedAt: updatedAt)
    }
}

/// A bounded local WatchConnectivity fallback, valid only for this day and data mode.
struct EventSnapshotPayload: Codable, Equatable, Sendable {
    static let contextKey = "modecal.events.v1"
    let start: Date
    let end: Date
    let isDemo: Bool
    var events: [CalendarEvent]
    var truncated = false
    var updatedAt: Date = .now

    static func compact(at date: Date, events: [CalendarEvent], isDemo: Bool,
                        calendar: Calendar = .current) -> Self {
        let start = calendar.startOfDay(for: date)
        let end = calendar.date(byAdding: .day, value: Agenda.horizonDays, to: start)!
        var result = Self(start: start, end: end, isDemo: isDemo, events: [])
        // Reserve room in applicationContext for the mapping, Focus and schedule.
        let windowed = events.filter { $0.end > start && $0.start < end }.sorted(by: { $0.start < $1.start })
        for var event in windowed {
            event = CalendarEvent(id: String(event.id.prefix(200)), title: String(event.title.prefix(120)),
                start: event.start, end: event.end, set: event.set, isAllDay: event.isAllDay, calendarID: event.calendarID,
                calendarName: event.calendarName.map { String($0.prefix(80)) }, calendarColor: event.calendarColor,
                location: event.location.map { String($0.prefix(80)) },
                notes: event.notes.map { WatchNotes.sanitize($0) },
                url: event.url,
                attendees: event.attendees.map { Array($0.prefix(8).map { String($0.prefix(40)) }) })
            result.events.append(event)
            if (try? JSONEncoder().encode(result).count) ?? Int.max > 28_000 {
                result.events.removeLast()
                result.truncated = true
                break
            }
        }
        return result
    }

    func isValid(at date: Date, demoEnabled: Bool) -> Bool {
        isDemo == demoEnabled && date >= start && date < end && date.timeIntervalSince(updatedAt) < 24 * 3600
    }
}
