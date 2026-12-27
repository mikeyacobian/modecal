import Foundation

enum CalendarSet: String, Codable, CaseIterable, Identifiable, Sendable {
    case work, family
    var id: String { rawValue }
    var title: String { self == .work ? "Work" : "Family" }
}

enum DayMode: String, Sendable {
    case work, family, blended
    var title: String { self == .work ? "Work hours" : self == .family ? "Family" : "Work + Family" }
}

/// Foundation-only selection policy, shared by the app, widget and host tests.
enum CalendarGroup: String, Codable, CaseIterable, Identifiable, Sendable {
    case automatic, work, family, everything
    var id: String { rawValue }
    static var modes: [Self] { [.work, .family, .everything] }
    var title: String {
        switch self {
        case .automatic: "Automatic"
        case .work: "Work"
        case .family: "Family"
        case .everything: "Everything"
        }
    }

}

enum FocusPreview: String, Codable, CaseIterable, Identifiable, Sendable {
    case off, work, home
    var id: String { rawValue }
    var title: String { self == .off ? "Off" : self == .work ? "Work" : "Personal / Home" }
    var group: CalendarGroup? { self == .off ? nil : self == .work ? .work : .family }
}

struct DisplaySettings: Codable, Equatable, Sendable {
    var group: CalendarGroup = .automatic
    var focusPreview: FocusPreview = .off
}

struct GroupResolution: Equatable, Sendable {
    enum Source: String, Sendable { case widget, selection, preview, focus, schedule }
    let group: CalendarGroup
    let source: Source
    var mode: DayMode { group == .work ? .work : group == .family ? .family : .blended }
    // Preserve the original privacy count only when Automatic hides Family.
    var countsHiddenFamily: Bool { group == .work && ![.widget, .selection].contains(source) }
}

enum GroupResolver {
    static func resolve(at date: Date, widget: CalendarGroup = .automatic,
                        selected: CalendarGroup = .automatic, preview: FocusPreview = .off,
                        focus: CalendarGroup? = nil, schedule: ScheduleRule = .default,
                        calendar: Calendar = .current) -> GroupResolution {
        if widget != .automatic { return GroupResolution(group: widget, source: .widget) }
        if selected != .automatic { return GroupResolution(group: selected, source: .selection) }
        if let group = preview.group { return GroupResolution(group: group, source: .preview) }
        if let focus, focus != .automatic { return GroupResolution(group: focus, source: .focus) }
        return GroupResolution(group: ModeSchedule.group(at: date, schedule: schedule, calendar: calendar),
                               source: .schedule)
    }
}

/// Real and sample memberships remain separate in the existing per-mode mapping.
struct CalendarSelection: Codable, Equatable, Sendable {
    var workIDs: Set<String> = []
    var familyIDs: Set<String> = []
    var demoEnabled = false
    var everythingIDs: Set<String>? = nil
    var demoWorkIDs: Set<String>? = nil
    var demoFamilyIDs: Set<String>? = nil
    var demoEverythingIDs: Set<String>? = nil

    // Optional fields preserve decoding of existing selections. Only runtime copies carry Focus.
    var defaultRouting: Bool? = nil
    var appliedFocus: FocusCalendarSet? = nil
    var activeLabel: String { appliedFocus?.mode?.title ?? "" }
    /// Runtime Focus and Watch overrides are already reconciled by SharedSettings.
    /// Automatic means the union, including when Focus is absent or unsupported.
    var runtimeGroup: CalendarGroup? { defaultRouting == true ? (appliedFocus?.mode ?? .automatic) : nil }

    /// The original three mode memberships; nil never opts real calendars in.
    func membershipIDs(in group: CalendarGroup, available: [CalendarDescriptor] = []) -> Set<String> {
        switch group {
        case .work:
            return demoEnabled ? (demoWorkIDs ?? Set(DemoData.calendars.filter { $0.demoSet == .work }.map(\.id))) : workIDs
        case .family:
            return demoEnabled ? (demoFamilyIDs ?? Set(DemoData.calendars.filter { $0.demoSet == .family }.map(\.id))) : familyIDs
        case .everything:
            return demoEnabled ? (demoEverythingIDs ?? Set(DemoData.calendars.map(\.id))) : (everythingIDs ?? [])
        case .automatic:
            return unionCalendarIDs
        }
    }

    var unionCalendarIDs: Set<String> {
        CalendarGroup.modes.reduce(into: Set<String>()) { $0.formUnion(membershipIDs(in: $1)) }
    }

    /// Selector dots show the same membership as the editors, independent of the
    /// current Focus/Watch display override. Keep the catalog's real colors/order.
    func memberCalendars(in group: CalendarGroup, available: [CalendarDescriptor]) -> [CalendarDescriptor] {
        let ids = membershipIDs(in: group)
        return available.filter { ids.contains($0.id) }
    }

    func calendarIDs(in group: CalendarGroup, available: [CalendarDescriptor] = []) -> Set<String> {
        membershipIDs(in: runtimeGroup ?? group, available: available)
    }

    func contains(_ id: String, in group: CalendarGroup, available: [CalendarDescriptor] = []) -> Bool {
        calendarIDs(in: group, available: available).contains(id)
    }

    mutating func set(_ id: String, in group: CalendarGroup, enabled: Bool,
                      available: [CalendarDescriptor] = []) {
        let isSample = id.hasPrefix("modecal.demo.calendar.")
        guard group != .automatic, demoEnabled == isSample else { return }
        var ids = membershipIDs(in: group, available: available)
        if enabled { ids.insert(id) } else { ids.remove(id) }
        switch (demoEnabled, group) {
        case (true, .work): demoWorkIDs = ids
        case (true, .family): demoFamilyIDs = ids
        case (true, .everything): demoEverythingIDs = ids
        case (false, .work): workIDs = ids
        case (false, .family): familyIDs = ids
        case (false, .everything): everythingIDs = ids
        default: break
        }
    }

    func includes(_ event: CalendarEvent, in group: CalendarGroup) -> Bool {
        guard let id = event.calendarID else { return false }
        return contains(id, in: group)
    }

    /// Returns a copy safe to persist or sync across devices, stripping transient
    /// runtime routing, Focus state, and session-only demo flags.
    func persisted() -> CalendarSelection {
        var copy = self
        copy.demoEnabled = false
        copy.defaultRouting = nil
        copy.appliedFocus = nil
        return copy
    }
}

/// The resolved calendar set used by timeline, agenda, landing and event deep links.
/// Runtime routing follows the existing Watch override / Focus payload / union policy;
/// legacy preview and configured-widget callers retain their original precedence.
struct CalendarResolution: Equatable, Sendable {
    let groupResolution: GroupResolution
    let calendarIDs: Set<String>
    let displayName: String
    let hiddenFamilyCalendarIDs: Set<String>

    func includes(_ event: CalendarEvent) -> Bool {
        event.calendarID.map(calendarIDs.contains) ?? false
    }

    static func resolve(at date: Date, widget: CalendarGroup = .automatic,
                        settings: DisplaySettings = DisplaySettings(),
                        focus: CalendarGroup? = nil, schedule: ScheduleRule = .default,
                        selection: CalendarSelection = CalendarSelection(demoEnabled: true),
                        calendar: Calendar = .current) -> Self {
        let resolution: GroupResolution
        if let group = selection.runtimeGroup {
            resolution = GroupResolution(group: group, source: group == .automatic ? .selection : .focus)
        } else {
            resolution = GroupResolver.resolve(at: date, widget: widget, selected: settings.group,
                preview: settings.focusPreview, focus: focus, schedule: schedule, calendar: calendar)
        }
        let ids = selection.membershipIDs(in: resolution.group)
        return Self(groupResolution: resolution, calendarIDs: ids,
                    displayName: selection.runtimeGroup == nil ? resolution.group.title : selection.activeLabel,
                    hiddenFamilyCalendarIDs: selection.runtimeGroup == nil && resolution.countsHiddenFamily
                        ? selection.membershipIDs(in: .family).subtracting(ids) : [])
    }
}

struct CalendarColor: Codable, Equatable, Sendable {
    var red: Double
    var green: Double
    var blue: Double
    static let teal = CalendarColor(red: 0.05, green: 0.65, blue: 0.68)
}

struct CalendarDescriptor: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let title: String
    let source: String
    var demoSet: CalendarSet? = nil
    var color: CalendarColor = .teal

    /// Keep phone canonical IDs, while honoring metadata changes in local Watch EventKit.
    static func refreshingColors(in catalog: [CalendarDescriptor], from local: [CalendarDescriptor]) -> [CalendarDescriptor] {
        var colors: [String: CalendarColor] = [:]
        for item in local {
            if let id = canonicalID(for: item, catalog: catalog) { colors[id] = item.color }
        }
        return catalog.map { item in
            var updated = item
            updated.color = colors[item.id] ?? item.color
            return updated
        }
    }

    /// Refuse ambiguous title/source matches rather than choosing the wrong account.
    static func canonicalID(for local: CalendarDescriptor, catalog: [CalendarDescriptor]) -> String? {
        if catalog.contains(where: { $0.id == local.id }) { return local.id }
        let matches = catalog.filter { $0.title == local.title && $0.source == local.source }
        return matches.count == 1 ? matches[0].id : nil
    }
}

struct CalendarEvent: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let start: Date
    let end: Date
    let set: CalendarSet
    var isAllDay = false
    var calendarID: String? = nil
    var calendarName: String? = nil
    var calendarColor: CalendarColor? = nil
    var location: String? = nil
    var notes: String? = nil
    var url: URL? = nil
    var attendees: [String]? = nil

    private enum CodingKeys: String, CodingKey {
        case id, title, start, end, set, isAllDay, calendarID
        case calendarName, calendarColor, location, notes, url, attendees
    }
}

extension CalendarEvent: Codable {
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        title = try values.decode(String.self, forKey: .title)
        start = try values.decode(Date.self, forKey: .start)
        end = try values.decode(Date.self, forKey: .end)
        set = try values.decode(CalendarSet.self, forKey: .set)
        isAllDay = try values.decodeIfPresent(Bool.self, forKey: .isAllDay) ?? false
        calendarID = try values.decodeIfPresent(String.self, forKey: .calendarID)
        calendarName = try values.decodeIfPresent(String.self, forKey: .calendarName)
        calendarColor = try values.decodeIfPresent(CalendarColor.self, forKey: .calendarColor)
        location = try values.decodeIfPresent(String.self, forKey: .location)
        notes = try values.decodeIfPresent(String.self, forKey: .notes)
        url = try values.decodeIfPresent(URL.self, forKey: .url)
        attendees = try values.decodeIfPresent([String].self, forKey: .attendees)
    }

    func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(title, forKey: .title)
        try values.encode(start, forKey: .start)
        try values.encode(end, forKey: .end)
        try values.encode(set, forKey: .set)
        try values.encode(isAllDay, forKey: .isAllDay)
        try values.encodeIfPresent(calendarID, forKey: .calendarID)
        try values.encodeIfPresent(calendarName, forKey: .calendarName)
        try values.encodeIfPresent(calendarColor, forKey: .calendarColor)
        try values.encodeIfPresent(location, forKey: .location)
        try values.encodeIfPresent(notes, forKey: .notes)
        try values.encodeIfPresent(url, forKey: .url)
        try values.encodeIfPresent(attendees, forKey: .attendees)
    }
}

/// A fresh catalog wins over a cached event color; legacy snapshots use a neutral fallback.
/// The renderer never infers a real calendar's color from its old Work/Family membership.
enum EventColors {
    static func resolve(_ event: CalendarEvent, calendars: [CalendarDescriptor] = []) -> CalendarColor {
        calendars.first { $0.id == event.calendarID }?.color ?? event.calendarColor ?? .teal
    }

    static func applying(_ calendars: [CalendarDescriptor], to events: [CalendarEvent]) -> [CalendarEvent] {
        events.map { event in
            var updated = event
            updated.calendarColor = resolve(event, calendars: calendars)
            return updated
        }
    }
}

/// One same-day window in the device's local time. Calendar weekdays: Sunday = 1.
struct ScheduleRule: Codable, Equatable, Sendable {
    var startMinute: Int = 9 * 60
    var endMinute: Int = 17 * 60
    var weekdays: Set<Int> = [2, 3, 4, 5, 6]
    var group: CalendarGroup = .work
    static let `default` = ScheduleRule()

    var isValid: Bool {
        (0..<1440).contains(startMinute) && (0..<1440).contains(endMinute) && startMinute < endMinute &&
        weekdays.isSubset(of: Set(1...7)) && group != .automatic
    }

    private enum CodingKeys: String, CodingKey { case startMinute, endMinute, weekdays, group }
    init(startMinute: Int = 540, endMinute: Int = 1020, weekdays: Set<Int> = [2, 3, 4, 5, 6],
         group: CalendarGroup = .work) {
        self.startMinute = startMinute
        self.endMinute = endMinute
        self.weekdays = weekdays
        self.group = group
    }
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        startMinute = try values.decode(Int.self, forKey: .startMinute)
        endMinute = try values.decode(Int.self, forKey: .endMinute)
        weekdays = try values.decode(Set<Int>.self, forKey: .weekdays)
        group = try values.decode(CalendarGroup.self, forKey: .group)
        guard isValid else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Invalid same-day schedule"))
        }
    }

    var summary: String {
        let names = Calendar.current.shortWeekdaySymbols
        let days = [2, 3, 4, 5, 6, 7, 1].filter { weekdays.contains($0) }.map { names[$0 - 1] }.joined(separator: ", ")
        func clock(_ minute: Int) -> String { String(format: "%02d:%02d", minute / 60, minute % 60) }
        return "\(days.isEmpty ? "No days" : days) · \(clock(startMinute))–\(clock(endMinute)) · \(group.title)"
    }
}

enum ModeSchedule {
    static let windowDuration: TimeInterval = 4 * 3600
    static let entryHorizon: TimeInterval = 24 * 3600

    /// Resolve boundaries as local wall times, including skipped/repeated DST times.
    static func boundaries(on date: Date, schedule: ScheduleRule = .default,
                           calendar: Calendar = .current) -> [Date] {
        guard schedule.isValid, schedule.weekdays.contains(calendar.component(.weekday, from: date)) else { return [] }
        return [schedule.startMinute, schedule.endMinute].map { minute in
            calendar.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: date,
                          matchingPolicy: .nextTime, repeatedTimePolicy: .first, direction: .forward)!
        }
    }

    static func group(at date: Date, schedule: ScheduleRule = .default,
                      calendar: Calendar = .current) -> CalendarGroup {
        let times = boundaries(on: date, schedule: schedule, calendar: calendar)
        return times.count == 2 && date >= times[0] && date < times[1] ? schedule.group : .everything
    }

    static func mode(at date: Date, schedule: ScheduleRule = .default, calendar: Calendar = .current) -> DayMode {
        let group = group(at: date, schedule: schedule, calendar: calendar)
        return group == .work ? .work : group == .family ? .family : .blended
    }

    static func time(_ hour: Int, minute: Int = 0, on date: Date,
                     calendar: Calendar = .current) -> Date {
        calendar.date(bySettingHour: hour, minute: minute, second: 0, of: date)!
    }

    static func window(at date: Date, calendar: Calendar = .current) -> DateInterval {
        let start = calendar.dateInterval(of: .hour, for: date)!.start
        return DateInterval(start: start, duration: windowDuration)
    }

    /// Deliver a full day ahead even late at night. Every local midnight and schedule
    /// flip is exact; five-minute entries keep the now marker moving between them.
    static func entryDates(from now: Date, events: [CalendarEvent], schedule: ScheduleRule = .default,
                           calendar: Calendar = .current) -> [Date] {
        let day = calendar.startOfDay(for: now)
        let end = now.addingTimeInterval(entryHorizon)
        var dates: Set<Date> = [now, end]
        var currentDay = day
        while currentDay <= end {
            if currentDay > now { dates.insert(currentDay) }
            for boundary in boundaries(on: currentDay, schedule: schedule, calendar: calendar)
                where boundary > now && boundary <= end {
                dates.insert(boundary)
            }
            currentDay = calendar.date(byAdding: .day, value: 1, to: currentDay)!
        }
        for event in events {
            for boundary in [event.start, event.end] where boundary > now && boundary <= end {
                dates.insert(boundary)
            }
        }
        // Five-minute cadence is sufficient for this tiny marker; exact event boundaries
        // and mode boundaries above remain exact, regardless of this cadence.
        var tick = calendar.dateInterval(of: .minute, for: now)!.end
        while tick < end {
            if calendar.component(.minute, from: tick).isMultiple(of: 5) { dates.insert(tick) }
            tick = tick.addingTimeInterval(60)
        }
        return dates.sorted()
    }
}

/// One axis for the shared renderer and logic checks, including the next day's ticks.
enum TimelineAxis {
    struct Tick: Identifiable, Sendable {
        let date: Date
        let fraction: Double
        let isHour: Bool
        var id: Date { date }
    }

    static func ticks(in window: DateInterval, calendar: Calendar = .current) -> [Tick] {
        guard window.duration > 0 else { return [] }
        var ticks: [Tick] = []
        var date = window.start
        while date <= window.end {
            ticks.append(Tick(date: date,
                fraction: date.timeIntervalSince(window.start) / window.duration,
                isHour: calendar.component(.minute, from: date) == 0))
            date = date.addingTimeInterval(30 * 60)
        }
        return ticks
    }

    static func hourLabel(at date: Date, calendar: Calendar = .current) -> String {
        let hour = calendar.component(.hour, from: date) % 12
        return String(hour == 0 ? 12 : hour)
    }
}

struct PlacedEvent: Identifiable, Sendable {
    let event: CalendarEvent
    let lane: Int
    let startFraction: Double
    let endFraction: Double
    var id: String { event.id }
}

struct EventBarLabelPlacement: Equatable, Sendable {
    let x: Double
    let width: Double
}

/// Foundation-only policy for the monospaced, single-line text inside an event bar.
/// Width is the usable text area after padding and the current-time hand are excluded.
enum EventBarLabel {
    static func text(for title: String, width: Double, fontSize: Double, hidden: Bool = false) -> String {
        guard !hidden, width.isFinite, fontSize.isFinite, width > 0, fontSize > 0 else { return "" }
        let words = title.split(whereSeparator: \.isWhitespace)
        let title = words.joined(separator: " ")
        guard !title.isEmpty else { return "" }
        // A conservative cell width leaves breathing room in SF Mono, including bold initials.
        let capacity = Int(min(1_000, floor(width / (fontSize * 0.65))))
        guard capacity >= 2 else { return "" }
        if title.count <= capacity { return title }
        if capacity >= 5 { return String(title.prefix(capacity - 1)).trimmingCharacters(in: .whitespaces) + "…" }
        let initials = words.compactMap(\.first).prefix(min(3, capacity))
        return words.count > 1 ? String(initials).uppercased() : String(title.prefix(min(3, capacity))).uppercased()
    }

    /// Compute the visible label origin and available width for a bar spanning
    /// `barLeft...barRight`, clamped to `visibleLeft...visibleRight` so long or
    /// all-day events that started off-screen still draw their title inside the
    /// visible viewport, while avoiding the optional current-time marker.
    static func placement(barLeft: Double, barRight: Double,
                          visibleLeft: Double, visibleRight: Double,
                          markerX: Double?) -> EventBarLabelPlacement? {
        guard barLeft.isFinite, barRight.isFinite, visibleLeft.isFinite, visibleRight.isFinite else { return nil }
        let clampedLeft = max(barLeft, visibleLeft)
        let clampedRight = min(barRight, visibleRight)
        let visibleWidth = clampedRight - clampedLeft
        guard visibleWidth.isFinite, visibleWidth > 2 else { return nil }
        if let markerX, markerX.isFinite, markerX > clampedLeft && markerX < clampedRight {
            let before = max(0, min(visibleWidth, markerX - 3 - clampedLeft))
            let afterStart = max(0, min(visibleWidth, markerX + 4 - clampedLeft))
            let after = max(0, visibleWidth - afterStart)
            if before >= after {
                let width = max(0, before - 2)
                guard width > 0 else { return nil }
                return EventBarLabelPlacement(x: clampedLeft + 1, width: width)
            } else {
                let width = max(0, after - 2)
                guard width > 0 else { return nil }
                return EventBarLabelPlacement(x: clampedLeft + afterStart + 1, width: width)
            }
        }
        let width = max(0, visibleWidth - 2)
        guard width > 0 else { return nil }
        return EventBarLabelPlacement(x: clampedLeft + 1, width: width)
    }
}

/// Position observation only. Native ScrollView owns touch motion, deceleration and bounce.
/// A nil start follows the live window. Overscroll is never written back to the scroll view.
struct TimelineScrollWindow: Equatable {
    static let duration = ModeSchedule.windowDuration
    var start: Date? = nil

    var isFollowingNow: Bool { start == nil }

    static func bounds(now: Date, calendar: Calendar = .current) -> ClosedRange<Date> {
        let lower = calendar.startOfDay(for: now)
        return lower...max(lower, now.addingTimeInterval(48 * 3600 - duration))
    }

    func window(now: Date, calendar: Calendar = .current) -> DateInterval {
        guard let start else { return ModeSchedule.window(at: now, calendar: calendar) }
        let limits = Self.bounds(now: now, calendar: calendar)
        return DateInterval(start: min(limits.upperBound, max(limits.lowerBound, start)), duration: Self.duration)
    }

    mutating func observe(offset: Double, width: Double, now: Date, calendar: Calendar = .current) {
        guard width.isFinite, width > 0, offset.isFinite else { return }
        start = Self.bounds(now: now, calendar: calendar).lowerBound.addingTimeInterval(offset / width * Self.duration)
    }

    mutating func returnToNow() { start = nil }
}

/// Coordinates programmatic `ScrollViewProxy.scrollTo` positioning with live
/// offset observation so subpixel rounding, edge clamping, or deceleration
/// races never permanently lock scroll observation or falsely exit live mode.
struct TimelineScrollSyncState: Equatable, Sendable {
    static let settleTolerancePoints: Double = 3
    static let driftThresholdPoints: Double = 2
    static let maxAnchorOffsetPoints: Double = 12
    static let maxSettleWindow: TimeInterval = 0.6

    private(set) var token: UInt64 = 0
    private(set) var pendingTarget: Date?
    private(set) var pendingDeadline: TimeInterval?
    private(set) var liveAnchorStart: Date?
    private(set) var activeScrollPhaseToken: UInt64?

    mutating func beginProgrammaticScroll(to target: Date, now: Date,
                                          uptime: TimeInterval,
                                          calendar: Calendar = .current) -> UInt64 {
        let limits = TimelineScrollWindow.bounds(now: now, calendar: calendar)
        token &+= 1
        pendingTarget = min(limits.upperBound, max(limits.lowerBound, target))
        pendingDeadline = uptime + Self.maxSettleWindow
        liveAnchorStart = nil
        activeScrollPhaseToken = nil
        return token
    }

    mutating func userInteractionBegan() {
        pendingTarget = nil
        pendingDeadline = nil
        activeScrollPhaseToken = nil
    }

    mutating func clearLiveAnchor() {
        liveAnchorStart = nil
    }

    func isNearTarget(observedStart: Date, width: Double) -> Bool {
        guard let target = pendingTarget, width.isFinite, width > 0 else { return false }
        let maxAnchor = Self.maxAnchorOffsetPoints * TimelineScrollWindow.duration / width
        return abs(observedStart.timeIntervalSince(target)) <= maxAnchor
    }

    /// Record that the scroll view entered an active programmatic phase (such as
    /// `.animating`) while this token owns `pendingTarget`.
    mutating func recordProgrammaticScrollPhaseActive(for expectedToken: UInt64? = nil) {
        guard pendingTarget != nil else { return }
        if let expectedToken, expectedToken != token { return }
        activeScrollPhaseToken = token
    }

    /// Handle a scroll-view `.idle` phase callback. Only finishes `pendingTarget`
    /// when this token owns the active scroll phase (preventing a late idle from
    /// an earlier scroll from clearing a newer target) and the offset is near target.
    @discardableResult
    mutating func handleScrollIdle(expectedToken: UInt64? = nil,
                                   observedStart: Date?,
                                   liveStart: Date,
                                   width: Double,
                                   isFollowingNow: Bool) -> Bool {
        guard pendingTarget != nil, width.isFinite, width > 0 else { return false }
        if let expectedToken, expectedToken != token { return false }
        guard activeScrollPhaseToken == token,
              let observedStart,
              isNearTarget(observedStart: observedStart, width: width) else { return false }
        finishProgrammaticScroll(expectedToken: token,
                                 observedStart: observedStart,
                                 liveStart: liveStart,
                                 width: width,
                                 isFollowingNow: isFollowingNow)
        return true
    }

    /// A still offset only counts as settled once the scroll has reached near the
    /// target or the settle deadline has elapsed. An unstarted/delayed programmatic
    /// scroll sitting at its old offset must not settle early.
    func shouldSettleStableOffset(expectedToken: UInt64,
                                  observedStart: Date?,
                                  width: Double,
                                  uptime: TimeInterval) -> Bool {
        guard expectedToken == token, pendingTarget != nil else { return false }
        if let deadline = pendingDeadline, uptime >= deadline { return true }
        if let observedStart, isNearTarget(observedStart: observedStart, width: width) { return true }
        return false
    }

    /// Finish a programmatic scroll once the scroll view settles or times out.
    /// If the scroll view settled close to `liveStart` while following live time,
    /// record that settled start as the live anchor so minor inset/rounding
    /// offsets do not immediately kick the timeline out of live mode.
    mutating func finishProgrammaticScroll(expectedToken: UInt64? = nil,
                                           observedStart: Date? = nil,
                                           liveStart: Date? = nil,
                                           width: Double = 0,
                                           isFollowingNow: Bool = false) {
        if let expectedToken, expectedToken != token { return }
        pendingTarget = nil
        pendingDeadline = nil
        activeScrollPhaseToken = nil
        if isFollowingNow, let observedStart, let liveStart, width.isFinite, width > 0 {
            let maxAnchor = Self.maxAnchorOffsetPoints * TimelineScrollWindow.duration / width
            if abs(observedStart.timeIntervalSince(liveStart)) <= maxAnchor {
                liveAnchorStart = observedStart
            }
        }
    }

    /// Returns `true` if `observedStart` should be applied to browsing state, or
    /// `false` if it is a transient pre-settle offset from an in-flight programmatic scroll.
    mutating func shouldAccept(observedStart: Date, liveStart: Date, width: Double,
                               uptime: TimeInterval, isFollowingNow: Bool) -> Bool {
        guard width.isFinite, width > 0 else { return false }
        guard let target = pendingTarget else { return true }
        let tolerance = Self.settleTolerancePoints * TimelineScrollWindow.duration / width
        if abs(observedStart.timeIntervalSince(target)) <= tolerance {
            finishProgrammaticScroll(observedStart: observedStart, liveStart: liveStart,
                                     width: width, isFollowingNow: isFollowingNow)
            return true
        }
        if let deadline = pendingDeadline, uptime >= deadline {
            finishProgrammaticScroll(observedStart: observedStart, liveStart: liveStart,
                                     width: width, isFollowingNow: isFollowingNow)
            return true
        }
        return false
    }

    func hasDriftedFromLive(observedStart: Date, liveStart: Date, width: Double) -> Bool {
        guard width.isFinite, width > 0 else { return false }
        let anchor = liveAnchorStart ?? liveStart
        let threshold = Self.driftThresholdPoints * TimelineScrollWindow.duration / width
        return abs(observedStart.timeIntervalSince(anchor)) > threshold
    }
}

/// Precompute lane assignments only when calendar inputs change. Membership changes
/// at event.start - 4 hours and event.end, not at every display frame. Each cached
/// window gets its own compact lane allocation, so offscreen overlaps add no rows.
struct TimelineLayoutCache {
    let generation = UUID()
    let range: DateInterval
    let live: TimelineProjection
    private let starts: [Date]
    private let layouts: [TimelineProjection]

    init(date: Date, events: [CalendarEvent], calendar: Calendar = .current,
         widget: CalendarGroup = .automatic, settings: DisplaySettings = DisplaySettings(),
         focus: CalendarGroup? = nil, schedule: ScheduleRule = .default,
         selection: CalendarSelection = CalendarSelection(demoEnabled: true)) {
        let bounds = TimelineScrollWindow.bounds(now: date, calendar: calendar)
        range = DateInterval(start: bounds.lowerBound,
                             end: bounds.upperBound.addingTimeInterval(TimelineScrollWindow.duration))
        live = TimelineProjection(date: date, events: events, calendar: calendar, widget: widget,
                                  settings: settings, focus: focus, schedule: schedule, selection: selection)
        var boundaries: Set<Date> = [bounds.lowerBound, bounds.upperBound]
        for event in events {
            // Entry is strict (start < window.end); exit is inclusive (end <= window.start).
            let entry = Date(timeIntervalSinceReferenceDate:
                (event.start.timeIntervalSinceReferenceDate - TimelineScrollWindow.duration).nextUp)
            for boundary in [entry, event.end] where bounds.contains(boundary) { boundaries.insert(boundary) }
        }
        starts = boundaries.sorted()
        layouts = starts.map { start in
            TimelineProjection(date: date, events: events, calendar: calendar, widget: widget,
                               settings: settings, focus: focus, schedule: schedule, selection: selection,
                               window: DateInterval(start: start, duration: TimelineScrollWindow.duration))
        }
    }

    func index(at start: Date) -> Int {
        var lower = 0, upper = starts.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if starts[middle] <= start { lower = middle + 1 } else { upper = middle }
        }
        return max(0, lower - 1)
    }

    func layout(at start: Date) -> TimelineProjection { layouts[index(at: start)] }
}

struct TimelineProjection: Sendable {
    /// Readable cap for 45mm and 49mm faces. Beyond this, leftover events become +N.
    static let maxLanes = 5

    let date: Date
    let mode: DayMode
    let resolution: GroupResolution
    let calendarIDs: Set<String>
    let displayName: String
    let window: DateInterval
    let bars: [PlacedEvent]
    /// Global row count for this window, already capped at `maxLanes`.
    let laneCount: Int
    /// Extra events at the busiest instant, after the cap.
    let overflow: Int
    /// Horizontal position of that busiest instant, when overflow is visible.
    let overflowFraction: Double?
    let hiddenFamilyCount: Int
    let visibleEvents: [CalendarEvent]

    init(date: Date, events: [CalendarEvent], calendar: Calendar = .current,
         widget: CalendarGroup = .automatic, settings: DisplaySettings = DisplaySettings(),
         focus: CalendarGroup? = nil, schedule: ScheduleRule = .default,
         selection: CalendarSelection = CalendarSelection(demoEnabled: true),
         window browsingWindow: DateInterval? = nil) {
        self.date = date
        let calendars = CalendarResolution.resolve(at: date, widget: widget, settings: settings,
            focus: focus, schedule: schedule, selection: selection, calendar: calendar)
        let resolution = calendars.groupResolution
        let mode = resolution.mode
        self.resolution = resolution
        calendarIDs = calendars.calendarIDs
        displayName = calendars.displayName
        let window = browsingWindow ?? ModeSchedule.window(at: date, calendar: calendar)
        self.mode = mode
        self.window = window
        let upcoming = events.filter {
            (browsingWindow != nil || $0.end > date) && $0.start < window.end && $0.end > window.start
        }
        hiddenFamilyCount = upcoming.filter {
            $0.calendarID.map(calendars.hiddenFamilyCalendarIDs.contains) ?? false
        }.count
        visibleEvents = upcoming.filter(calendars.includes).sorted {
            if $0.start != $1.start { return $0.start < $1.start }
            if $0.end != $1.end { return $0.end > $1.end }
            return $0.id < $1.id
        }
        let peak = Self.peakOverlap(in: visibleEvents, window: window)
        let laneCount = max(1, min(Self.maxLanes, peak.count))
        self.laneCount = laneCount
        overflow = max(0, peak.count - Self.maxLanes)
        overflowFraction = overflow > 0 ? peak.at.map { time in
            min(1, max(0, time.timeIntervalSince(window.start) / window.duration))
        } : nil
        var laneEnds = [Date](repeating: .distantPast, count: laneCount)
        var placed: [PlacedEvent] = []
        for event in visibleEvents {
            let start = max(event.start, window.start)
            let end = min(event.end, window.end)
            guard start < end else { continue }
            if let lane = laneEnds.firstIndex(where: { $0 <= start }) {
                laneEnds[lane] = end
                placed.append(PlacedEvent(event: event, lane: lane,
                    startFraction: start.timeIntervalSince(window.start) / window.duration,
                    endFraction: end.timeIntervalSince(window.start) / window.duration))
            }
        }
        bars = placed
    }

    var nowFraction: Double {
        min(1, max(0, date.timeIntervalSince(window.start) / window.duration))
    }

    var showsNowMarker: Bool { date >= window.start && date < window.end }

    /// Sweep-line overlap. Touching end/start instants do not count as simultaneous.
    private static func peakOverlap(in events: [CalendarEvent], window: DateInterval) -> (count: Int, at: Date?) {
        var points: [(Date, Int)] = []
        for event in events {
            let start = max(event.start, window.start)
            let end = min(event.end, window.end)
            guard start < end else { continue }
            points.append((start, 1))
            points.append((end, -1))
        }
        points.sort { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1 < $1.1 }
        var current = 0, best = 0, at: Date?
        for (time, delta) in points {
            current += delta
            if current > best {
                best = current
                at = time
            }
        }
        return (best, at)
    }
}

/// Simulator-only fixtures for dynamic lane screenshots and tests.
enum LaneFixtures {
    enum Name: String, CaseIterable {
        case empty, one, two, three, four, overflow
    }

    static func events(_ name: Name, on day: Date, calendar: Calendar = .current) -> [CalendarEvent] {
        func event(_ id: String, _ title: String, _ start: Int, _ startMinute: Int,
                   _ end: Int, _ endMinute: Int, _ set: CalendarSet) -> CalendarEvent {
            CalendarEvent(id: "modecal.fixture.\(id)", title: title,
                start: ModeSchedule.time(start, minute: startMinute, on: day, calendar: calendar),
                end: ModeSchedule.time(end, minute: endMinute, on: day, calendar: calendar),
                set: set, calendarID: set == .work ? "modecal.demo.calendar.work" : "modecal.demo.calendar.family",
                calendarColor: set == .work ? DemoData.work.color : DemoData.family.color)
        }
        switch name {
        case .empty:
            return []
        case .one:
            return [event("solo", "Deep work", 14, 0, 16, 0, .work)]
        case .two:
            return [
                event("review", "Design review", 14, 0, 16, 0, .work),
                event("call", "Client call", 14, 30, 15, 30, .family)
            ]
        case .three:
            // 2:00, 3:00, and three overlapping at 4:00 (14:00–16:00 local).
            return [
                event("focus", "Focus block", 14, 0, 14, 50, .work),
                event("walk", "Afternoon walk", 15, 0, 15, 50, .family),
                event("review", "Design review", 16, 0, 17, 0, .work),
                event("call", "Client call", 16, 0, 17, 0, .family),
                event("sync", "Team sync", 16, 0, 17, 0, .work)
            ]
        case .four:
            // Four overlapping events at 4:00 for rectangular-face readability checks.
            return (0..<4).map { index in
                event("four-\(index)", "Event \(index + 1)", 16, 0, 17, 0, index.isMultiple(of: 2) ? .work : .family)
            }
        case .overflow:
            return (0..<7).map { index in
                event("stack-\(index)", "Event \(index + 1)", 16, 0, 17, 0, index.isMultiple(of: 2) ? .work : .family)
            }
        }
    }

    static func clock(for name: Name, on day: Date, calendar: Calendar = .current) -> Date {
        ModeSchedule.time(14, on: day, calendar: calendar)
    }
}

enum DemoData {
    static let work = CalendarDescriptor(id: "modecal.demo.calendar.work", title: "Work", source: "Sample · Work", demoSet: .work, color: CalendarColor(red: 0.05, green: 0.65, blue: 0.68))
    static let meetings = CalendarDescriptor(id: "modecal.demo.calendar.meetings", title: "Team Meetings", source: "Sample · Work", demoSet: .work, color: CalendarColor(red: 0.30, green: 0.45, blue: 0.92))
    static let shared = CalendarDescriptor(id: "modecal.demo.calendar.shared", title: "Shared", source: "Sample · Shared", demoSet: .family, color: CalendarColor(red: 0.80, green: 0.35, blue: 0.70))
    static let family = CalendarDescriptor(id: "modecal.demo.calendar.family", title: "Kids & Family", source: "Sample · Family", demoSet: .family, color: CalendarColor(red: 0.95, green: 0.57, blue: 0.15))
    static let personal = CalendarDescriptor(id: "modecal.demo.calendar.personal", title: "Personal", source: "Sample · Personal", demoSet: .family, color: CalendarColor(red: 0.35, green: 0.70, blue: 0.30))
    static let calendars = [work, meetings, shared, family, personal]

    static func date(hour: Int, minute: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let day = calendar.date(from: DateComponents(year: 2026, month: 11, day: 23))!
        return ModeSchedule.time(hour, minute: minute, on: day, calendar: calendar)
    }

    static func events(on date: Date, calendar: Calendar = .current) -> [CalendarEvent] {
        func event(_ id: String, _ title: String, _ start: Int, _ startMinute: Int,
                   _ end: Int, _ endMinute: Int, _ source: CalendarDescriptor,
                   dayOffset: Int = 0, isAllDay: Bool = false,
                   location: String? = nil, notes: String? = nil, url: URL? = nil,
                   attendees: [String]? = nil) -> CalendarEvent {
            let day = calendar.date(byAdding: .day, value: dayOffset, to: calendar.startOfDay(for: date))!
            let startDate = isAllDay ? calendar.startOfDay(for: day)
                : ModeSchedule.time(start, minute: startMinute, on: day, calendar: calendar)
            let endDate = isAllDay ? calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: day))!
                : ModeSchedule.time(end, minute: endMinute, on: day, calendar: calendar)
            return CalendarEvent(id: "modecal.demo.event.\(id)", title: title,
                start: startDate, end: endDate, set: source.demoSet!, isAllDay: isAllDay,
                calendarID: source.id, calendarName: source.title, calendarColor: source.color, location: location,
                notes: notes, url: url, attendees: attendees)
        }
        return [
            event("breakfast", "Breakfast with kids", 7, 0, 7, 30, family),
            event("morning-walk", "Morning walk", 7, 0, 7, 25, personal),
            event("coffee", "Coffee together", 7, 15, 7, 45, shared),
            event("dropoff", "School drop-off", 7, 30, 8, 0, family),
            event("standup", "Team standup", 8, 30, 9, 0, meetings,
                  location: "Office · 4th floor", attendees: ["Alex Kim", "Alex Chen"]),
            event("focus", "Build focus time", 9, 0, 10, 30, work),
            event("one-on-one", "1:1 with Alex", 10, 30, 11, 0, meetings, location: "Zoom",
                  attendees: ["Alex Kim"]),
            event("roadmap", "Roadmap review", 11, 15, 12, 0, work),
            event("lunch", "Lunch & a walk", 12, 0, 12, 30, personal),
            event("design", "Design review", 13, 0, 14, 15, meetings,
                  location: "Office · 4th floor",
                  notes: "Walk through the Watch agenda and event detail. Capture what works and what still feels cramped on the 49mm face.",
                  url: URL(string: "https://example.com/"),
                  attendees: ["Alex Kim", "Alex Chen", "Sam Rivera"]),
            event("planning", "Sprint planning", 14, 0, 15, 0, work,
                  location: "Office · 4th floor", attendees: ["Alex Chen", "Sam Rivera"]),
            event("pickup", "School pickup", 14, 30, 15, 0, family, location: "Lincoln Elementary"),
            event("groceries", "Grocery run", 15, 0, 16, 0, shared, location: "Whole Foods"),
            event("piano", "Piano lesson", 16, 0, 16, 30, family, location: "Home studio"),
            event("handoff", "Project handoff", 17, 0, 18, 0, meetings),
            event("homework", "Homework together", 17, 30, 18, 15, family),
            event("run", "Evening run", 18, 0, 18, 30, personal),
            event("cooking", "Cook dinner", 18, 15, 19, 0, shared),
            event("launch-review", "Launch review", 19, 0, 20, 15, work),
            event("dinner", "Dinner together", 19, 0, 20, 0, shared),
            event("walk", "Evening walk", 19, 30, 20, 15, personal),
            event("bedtime", "Kids bedtime", 20, 0, 20, 45, family),
            event("apac-sync", "APAC team sync", 20, 15, 21, 0, meetings),
            event("launch-prep", "Launch prep", 20, 45, 22, 15, work),
            event("reading", "Read & recharge", 21, 0, 22, 0, personal),
            event("apac-planning", "APAC planning", 21, 30, 22, 45, meetings),
            event("tomorrow", "Plan tomorrow", 22, 0, 22, 30, shared),
            event("holiday", "School holiday", 0, 0, 0, 0, family, dayOffset: 1, isAllDay: true,
                  notes: "No drop-off or pickup tomorrow."),
            event("offsite", "Team offsite", 9, 0, 17, 0, work, dayOffset: 1,
                  location: "Boston · Seaport", notes: "Bring the hardware watch and a charger."),
            event("dentist", "Dentist", 10, 30, 11, 0, personal, dayOffset: 1, location: "Main Street Dental"),
            event("board-prep", "Board prep", 9, 0, 10, 0, meetings, dayOffset: 2,
                  location: "Office · 4th floor"),
            event("soccer", "Soccer practice", 16, 0, 17, 0, family, dayOffset: 2,
                  location: "Lincoln High School"),
            event("launch-day", "Launch day", 10, 0, 12, 0, work, dayOffset: 3,
                  location: "Office · 4th floor"),
        ]
    }
}

/// Launch-only fixture policy; saved demo flags never select the production data path.
enum DemoLaunchPolicy {
    static func enabled(arguments: [String], debugSimulator: Bool) -> Bool {
        debugSimulator && arguments.contains("--demo-data")
    }
}

enum CalendarAccessState: Equatable, Sendable {
    case authorized
    case notDetermined
    case denied
}

/// Resolves what the Watch agenda empty state should explain when no events are shown.
enum WatchCalendarEmptyState: Equatable, Sendable {
    case needsAccess
    case accessDenied
    case noCalendars
    case noSelectedCalendars
    case noUpcomingEvents

    static func resolve(isDemo: Bool, access: CalendarAccessState,
                        hasCalendars: Bool, hasSelectedCalendars: Bool) -> Self {
        if !isDemo {
            switch access {
            case .notDetermined:
                return .needsAccess
            case .denied:
                return .accessDenied
            case .authorized:
                if !hasCalendars { return .noCalendars }
                if !hasSelectedCalendars { return .noSelectedCalendars }
            }
        }
        return .noUpcomingEvents
    }
}
