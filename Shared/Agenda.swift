import Foundation

/// Watch agenda: upcoming events from now through a short horizon, grouped by day.
enum Agenda {
    static let horizonDays = 7

    struct Section: Equatable, Identifiable, Sendable {
        var id: Date { day }
        let day: Date
        let title: String
        let events: [CalendarEvent]
    }

    /// Happening-now and later events from the active mode's calendars, ordered for the agenda.
    static func events(at date: Date, in events: [CalendarEvent],
                       widget: CalendarGroup = .automatic,
                       settings: DisplaySettings = DisplaySettings(),
                       focus: CalendarGroup? = nil,
                       schedule: ScheduleRule = .default,
                       selection: CalendarSelection = CalendarSelection(demoEnabled: true),
                       calendar: Calendar = .current) -> [CalendarEvent] {
        let resolution = CalendarResolution.resolve(at: date, widget: widget, settings: settings,
            focus: focus, schedule: schedule, selection: selection, calendar: calendar)
        let horizonEnd = calendar.date(byAdding: .day, value: horizonDays, to: calendar.startOfDay(for: date))!
        return events.filter { event in
            event.end > date && event.start < horizonEnd && resolution.includes(event)
        }.sorted(by: order)
    }

    /// Earlier start first so overlapping events sit next to each other; then earlier end, then id.
    static func order(_ left: CalendarEvent, _ right: CalendarEvent) -> Bool {
        if left.start != right.start { return left.start < right.start }
        if left.end != right.end { return left.end < right.end }
        return left.id < right.id
    }

    /// The event happening now (earliest start if several overlap), otherwise the next upcoming event.
    static func landing(at date: Date, in events: [CalendarEvent],
                        widget: CalendarGroup = .automatic,
                        settings: DisplaySettings = DisplaySettings(),
                        focus: CalendarGroup? = nil,
                        schedule: ScheduleRule = .default,
                        selection: CalendarSelection = CalendarSelection(demoEnabled: true),
                        calendar: Calendar = .current) -> CalendarEvent? {
        landing(in: Self.events(at: date, in: events, widget: widget, settings: settings, focus: focus,
                                schedule: schedule, selection: selection, calendar: calendar), at: date)
    }

    static func landing(in visible: [CalendarEvent], at date: Date) -> CalendarEvent? {
        let happening = visible.filter { $0.start <= date && $0.end > date }
        if let current = happening.first { return current }
        return visible.first { $0.start > date } ?? visible.first
    }

    /// An explicit deep-link ID only wins while that event is still present in
    /// the visible agenda; once ended or filtered out, fall back to live landing.
    static func resolvedLandingID(requested: String?, in visible: [CalendarEvent], at date: Date) -> String? {
        if let requested, visible.contains(where: { $0.id == requested }) {
            return requested
        }
        return landing(in: visible, at: date)?.id
    }

    /// One section per remaining day. An event that started earlier still appears under Today.
    static func sections(at date: Date, in events: [CalendarEvent],
                         calendar: Calendar = .current) -> [Section] {
        let today = calendar.startOfDay(for: date)
        let grouped = Dictionary(grouping: events) { event -> Date in
            max(calendar.startOfDay(for: event.start), today)
        }
        return grouped.keys.sorted().map { day in
            Section(day: day, title: dayTitle(for: day, now: date, calendar: calendar),
                    events: (grouped[day] ?? []).sorted(by: order))
        }
    }

    static func dayTitle(for day: Date, now: Date, calendar: Calendar = .current) -> String {
        let today = calendar.startOfDay(for: now)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today)!
        let start = calendar.startOfDay(for: day)
        if start == today { return "Today" }
        if start == tomorrow { return "Tomorrow" }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = calendar.locale ?? Locale.current
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "E MMM d"
        return formatter.string(from: start)
    }

    static func timeRangeText(for event: CalendarEvent, calendar: Calendar = .current) -> String {
        if event.isAllDay { return "All day" }
        let startPeriod = calendar.component(.hour, from: event.start) < 12
        let endPeriod = calendar.component(.hour, from: event.end) < 12
        let samePeriod = startPeriod == endPeriod
        let start = clock(event.start, calendar: calendar, period: !samePeriod)
        let end = clock(event.end, calendar: calendar, period: true)
        return "\(start)–\(end)"
    }

    static func dayAndTimeText(for event: CalendarEvent, calendar: Calendar = .current) -> String {
        let day = DateFormatter()
        day.calendar = calendar
        day.locale = calendar.locale ?? Locale(identifier: "en_US_POSIX")
        day.timeZone = calendar.timeZone
        day.dateFormat = "E MMM d"
        if event.isAllDay {
            return "\(day.string(from: event.start)) · All day"
        }
        return "\(day.string(from: event.start)) · \(timeRangeText(for: event, calendar: calendar))"
    }

    private static func clock(_ date: Date, calendar: Calendar, period: Bool) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = calendar.locale ?? Locale.current
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = period ? "h:mm a" : "h:mm"
        return formatter.string(from: date)
    }
}

/// Decides when the Watch agenda should programmatically scroll to a target row.
/// Scrolls once on initial load and on explicit navigation requests (such as widget
/// deep links), never yanking scroll position on back-navigation or minute rollovers.
struct AgendaScrollPolicy: Equatable, Sendable {
    private(set) var hasPerformedInitialScroll = false
    private(set) var lastHandledRequest: Int = 0

    mutating func targetToScroll(targetID: String?, requestID: Int) -> String? {
        guard let targetID else { return nil }
        if requestID != lastHandledRequest {
            lastHandledRequest = requestID
            hasPerformedInitialScroll = true
            return targetID
        }
        if !hasPerformedInitialScroll {
            hasPerformedInitialScroll = true
            return targetID
        }
        return nil
    }
}

enum AgendaLink {
    static func url(at date: Date, events: [CalendarEvent],
                    widget: CalendarGroup = .automatic,
                    settings: DisplaySettings = DisplaySettings(),
                    focus: CalendarGroup? = nil,
                    schedule: ScheduleRule = .default,
                    selection: CalendarSelection = CalendarSelection(demoEnabled: true),
                    calendar: Calendar = .current) -> URL {
        var components = URLComponents()
        components.scheme = "modecal"
        components.host = "agenda"
        if let event = Agenda.landing(at: date, in: events, widget: widget, settings: settings, focus: focus,
                                      schedule: schedule, selection: selection, calendar: calendar) {
            components.queryItems = [URLQueryItem(name: "event", value: event.id)]
        }
        return components.url ?? URL(string: "modecal://agenda")!
    }

    static func eventID(from url: URL) -> String? {
        guard let host = url.host, ["agenda", "today", "event"].contains(host) else { return nil }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        if let value = items?.first(where: { $0.name == "event" })?.value, !value.isEmpty {
            return value
        }
        let path = url.path.split(separator: "/").map(String.init)
        return path.first
    }

    static func isAgenda(_ url: URL) -> Bool {
        url.scheme == "modecal" && ["agenda", "today", "event"].contains(url.host ?? "")
    }
}

/// Plain, bounded text for Watch notes; no HTML renderer or network access.
enum WatchNotes {
    static let characterLimit = 600
    static let kanbanFixture = "Kanban Board: <a href=\"https://example.atlassian.net/jira/software/c/projects/DATA/boards/570\">https://example.atlassian.net/jira/software/c/projects/DATA/boards/570</a><br>Bug Board: <a href=\"https://example.atlassian.net/jira/software/c/projects/DATA/boards/571\">https://example.atlassian.net/jira/software/c/projects/DATA/boards/571</a>"

    static func sanitize(_ html: String, limit: Int = characterLimit) -> String {
        func replace(_ text: String, _ pattern: String, _ value: String) -> String {
            text.replacingOccurrences(of: pattern, with: value, options: .regularExpression)
        }
        var text = replace(html, "(?is)<(script|style)\\b[^>]*>.*?</\\1\\s*>", "")
        text = replace(text, "(?i)<br\\s*/?>|</?p\\b[^>]*>|</div\\s*>", "\n")
        text = replace(text, "<[^>]*>", "")
        let entities = ["amp":"&", "lt":"<", "gt":">", "quot":"\"", "apos":"'", "nbsp":" ",
                        "ndash":"–", "mdash":"—", "hellip":"…", "lsquo":"‘", "rsquo":"’",
                        "ldquo":"“", "rdquo":"”", "bull":"•", "copy":"©", "reg":"®", "trade":"™",
                        "eacute":"é", "aacute":"á", "ouml":"ö", "uuml":"ü", "deg":"°"]
        let entityPattern = try! NSRegularExpression(pattern: "&(#x[0-9a-fA-F]+|#[0-9]+|[a-zA-Z]+);")
        for match in entityPattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let range = Range(match.range, in: text), let keyRange = Range(match.range(at: 1), in: text) else { continue }
            let key = String(text[keyRange])
            var value = entities[key]
            if key.hasPrefix("#") {
                let hex = key.lowercased().hasPrefix("#x")
                if let code = UInt32(key.dropFirst(hex ? 2 : 1), radix: hex ? 16 : 10), let scalar = UnicodeScalar(code) {
                    value = String(scalar)
                }
            }
            if let value { text.replaceSubrange(range, with: value) }
        }
        let urlPattern = try! NSRegularExpression(pattern: "https?://[^\\s<>]+")
        for match in urlPattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let range = Range(match.range, in: text) else { continue }
            text.replaceSubrange(range, with: shortenedURL(String(text[range])))
        }
        let noise = "(?i)^(join (with |via )?(zoom|google meet|meeting)|zoom meeting|meeting id:|passcode:|password:|one tap mobile|dial (by|in)|find your local number|[-_]{3,}|(?:https?://)?(?:[\\w-]+\\.)?zoom\\.us/|(?:https?://)?meet\\.google\\.com/|(?:https?://)?teams\\.microsoft\\.com/)"
        let lines = text.components(separatedBy: .newlines).map {
            replace($0, "[\\t ]+", " ").trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty && $0.range(of: noise, options: .regularExpression) == nil }
        text = lines.joined(separator: "\n")
        guard limit > 0 else { return "" }
        return text.count > limit ? String(text.prefix(max(0, limit - 1))).trimmingCharacters(in: .whitespacesAndNewlines) + "…" : text
    }

    static func shortenedURL(_ text: String) -> String {
        guard let url = URL(string: text), let host = url.host else { return text }
        return text.count > 48 && (url.path.count > 12 || url.query != nil) ? host + "/…" : text
    }
}

/// One clock-safe date strip shared by rendering and geometry tests.
enum StickyDayLayout {
    static let height: Double = 22
    static let leading: Double = 20
    static let clockWidth: Double = 94
    // The smaller face places its native clock 6pt higher than the Ultra.
    static func textTop(_ screenWidth: Double) -> Double { screenWidth < 200 ? 13 : 19 }
    static func availableWidth(_ screenWidth: Double) -> Double { max(0, screenWidth - leading - clockWidth) }
    static func text(day: Date, screenWidth: Double, longWidth: Double, calendar: Calendar = .current) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar; formatter.timeZone = calendar.timeZone
        formatter.locale = calendar.locale ?? .current
        formatter.dateFormat = longWidth <= availableWidth(screenWidth) ? "EEE MMM d" : "EEE d"
        return formatter.string(from: day)
    }
}
