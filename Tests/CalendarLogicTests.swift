import Foundation
import EventKit
import CoreGraphics
import Synchronization

actor FailingWeatherSource: WeatherSource {
    var error: Error = URLError(.notConnectedToInternet)
    private(set) var attempts = 0
    func forecast(at date: Date, location: WeatherLocation) async throws -> WeatherSourcePayload {
        attempts += 1
        throw error
    }
}

actor RecordingWeatherSource: WeatherSource {
    var provider: WeatherProvider
    private(set) var locations: [WeatherLocation] = []
    init(provider: WeatherProvider = .openMeteo) {
        self.provider = provider
    }
    func forecast(at date: Date, location: WeatherLocation) async throws -> WeatherSourcePayload {
        locations.append(location)
        return WeatherSourcePayload(forecast: DemoWeather.forecast(at: date), provider: provider)
    }
}

struct AuthorizedFailingSource: WeatherSource {
    func forecast(at date: Date, location: WeatherLocation) async throws -> WeatherSourcePayload {
        throw NSError(domain: "WeatherKit", code: 401,
                      userInfo: [NSLocalizedDescriptionKey: "Request not authorized"])
    }
}

struct FixtureWeatherSource: WeatherSource {
    let forecast: WeatherForecast
    func forecast(at date: Date, location: WeatherLocation) async throws -> WeatherSourcePayload {
        WeatherSourcePayload(forecast: forecast, provider: .openMeteo)
    }
}

struct CancellingWeatherSource: WeatherSource {
    func forecast(at date: Date, location: WeatherLocation) async throws -> WeatherSourcePayload {
        throw CancellationError()
    }
}

struct URLCancellingWeatherSource: WeatherSource {
    func forecast(at date: Date, location: WeatherLocation) async throws -> WeatherSourcePayload {
        throw URLError(.cancelled)
    }
}

@main
struct CalendarLogicTests {
    static func main() async {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let day = calendar.date(from: DateComponents(year: 2026, month: 11, day: 23))!
        func date(_ hour: Int, _ minute: Int = 0) -> Date {
            ModeSchedule.time(hour, minute: minute, on: day, calendar: calendar)
        }
        var count = 0
        func check(_ condition: @autoclosure () -> Bool, _ message: String) {
            precondition(condition(), message)
            count += 1
            print("PASS: \(message)")
        }
        check(ModeSchedule.mode(at: date(8, 59), calendar: calendar) == .blended, "Before 09:00 blends")
        check(ModeSchedule.mode(at: date(9), calendar: calendar) == .work, "09:00 starts Work")
        check(ModeSchedule.mode(at: date(16, 59), calendar: calendar) == .work, "16:59 stays Work")
        check(ModeSchedule.mode(at: date(17), calendar: calendar) == .blended, "17:00 starts blend")
        // Exercise the real EventKit adapter without saving or requesting access.
        let ekStore = EKEventStore()
        let ekA = EKCalendar(for: .event, eventStore: ekStore)
        ekA.title = "Purple calendar"
        ekA.cgColor = CGColor(srgbRed: 0.72, green: 0.18, blue: 0.83, alpha: 1)
        let ekB = EKCalendar(for: .event, eventStore: ekStore)
        ekB.title = "Blue calendar"
        ekB.cgColor = CGColor(srgbRed: 0.12, green: 0.32, blue: 0.91, alpha: 1)
        let descriptorA = CalendarReader.descriptor(ekA)
        let descriptorB = CalendarReader.descriptor(ekB)
        func near(_ a: CalendarColor, _ b: CalendarColor) -> Bool {
            abs(a.red-b.red) < 0.00001 && abs(a.green-b.green) < 0.00001 && abs(a.blue-b.blue) < 0.00001
        }
        check(near(descriptorA.color, CalendarColor(red: 0.72, green: 0.18, blue: 0.83)), "EKCalendar.cgColor maps to its sRGB descriptor")
        let gray = EKCalendar(for: .event, eventStore: ekStore)
        gray.cgColor = CGColor(gray: 0.4, alpha: 1)
        let grayRGB = CalendarReader.descriptor(gray).color
        check(abs(grayRGB.red-grayRGB.green) < 0.001 && abs(grayRGB.red-grayRGB.blue) < 0.001 && grayRGB.red > 0 && grayRGB.red < 1, "Grayscale calendar colors convert safely to three equal sRGB components")
        let ekEvent = EKEvent(eventStore: ekStore)
        ekEvent.title = "Real adapter fixture"
        ekEvent.startDate = date(13); ekEvent.endDate = date(14); ekEvent.calendar = ekA
        let realA = CalendarReader.event(ekEvent, calendarID: "real-a", set: .work)!
        ekEvent.calendar = ekB
        let realB = CalendarReader.event(ekEvent, calendarID: "real-b", set: .work)!
        check(near(EventColors.resolve(realA), descriptorA.color), "Real-path event and renderer use its Apple calendar RGB")
        check(EventColors.resolve(realA) != EventColors.resolve(realB), "Two real calendars in the same old group yield different bar colors")
        var realSelection = CalendarSelection(workIDs: ["real-a", "real-b"])
        realSelection.defaultRouting = true
        let realProjection = TimelineProjection(date: date(13), events: [realA, realB], calendar: calendar, selection: realSelection)
        check(Set(realProjection.bars.map { EventColors.resolve($0.event).blue }).count == 2, "Timeline placement preserves both real calendar colors")
        let coloredSnapshot = EventSnapshotPayload.compact(at: date(13), events: [realA, realB], isDemo: false, calendar: calendar)
        let decodedColors = try! JSONDecoder().decode(EventSnapshotPayload.self, from: JSONEncoder().encode(coloredSnapshot))
        check(decodedColors.events.map(\.calendarColor) == [realA.calendarColor, realB.calendarColor], "Bounded Watch event payload round-trip preserves per-event RGB")
        let colorCatalog = [CalendarDescriptor(id: "real-a", title: "A", source: "Account", color: descriptorA.color),
                            CalendarDescriptor(id: "real-b", title: "B", source: "Account", color: descriptorB.color)]
        let colorSelection = SelectionSyncPayload(selection: realSelection, calendars: colorCatalog)
        check(try! JSONDecoder().decode(SelectionSyncPayload.self, from: JSONEncoder().encode(colorSelection)) == colorSelection, "Watch selection/catalog payload round-trip preserves Apple colors")
        let colorFocus = FocusSyncPayload(selection: FocusCalendarSet(mode: .work))
        check(try! JSONDecoder().decode(FocusSyncPayload.self, from: JSONEncoder().encode(colorFocus)) == colorFocus, "Focus mode payload round-trips independently of the synced Apple color catalog")
        var colorlessEvent = realA; colorlessEvent.calendarColor = nil
        let legacyDecoded = try! JSONDecoder().decode(CalendarEvent.self, from: JSONEncoder().encode(colorlessEvent))
        check(legacyDecoded.calendarColor == nil && EventColors.resolve(legacyDecoded, calendars: colorCatalog) == descriptorA.color, "Older colorless event snapshots decode and resolve through the synced catalog")
        var changedDescriptor = colorCatalog[0]
        changedDescriptor.color = CalendarColor(red: 0.91, green: 0.23, blue: 0.11)
        check(EventColors.resolve(realA, calendars: [changedDescriptor]) == changedDescriptor.color, "An updated descriptor overrides the cached event RGB in rows/detail")
        let watchLocal = CalendarDescriptor(id: "watch-local-a", title: "A", source: "Account", color: changedDescriptor.color)
        let refreshedCatalog = CalendarDescriptor.refreshingColors(in: colorCatalog, from: [watchLocal])
        check(refreshedCatalog[0].id == "real-a" && refreshedCatalog[0].color == changedDescriptor.color, "Watch EventKit color edits update phone-canonical descriptors without changing IDs")
        check(refreshedCatalog[1] == colorCatalog[1], "Calendars absent from Watch retain their phone-synced Apple colors")
        let changeState = Mutex((catalog: [changedDescriptor], events: [realA], reloads: 0))
        let changeObservation = CalendarChangeObservation {
            changeState.withLock { state in
                state.events = EventColors.applying(state.catalog, to: state.events)
                state.reloads += 1
            }
        }
        NotificationCenter.default.post(name: .EKEventStoreChanged, object: ekStore)
        let changedEvents = changeState.withLock { $0.events }
        check(changeState.withLock { $0.reloads } == 1, "Simulated EKEventStoreChanged invokes the production refresh subscription")
        let changedProjection = TimelineProjection(date: date(13), events: changedEvents, calendar: calendar, selection: realSelection)
        check(changedProjection.bars.first.map { EventColors.resolve($0.event) } == changedDescriptor.color, "Store-changed refresh updates the color consumed by the timeline renderer")
        withExtendedLifetime(changeObservation) {}
        let phoneSyncSource = try! String(contentsOfFile: "ModeCalPhone/PhoneFocusSync.swift", encoding: .utf8)
        check(phoneSyncSource.contains("CalendarChangeObservation") && phoneSyncSource.contains("self?.refreshCalendarData()") && phoneSyncSource.contains("events: reader.snapshot"), "Phone observes store changes outside picker lifetime and republishes calendar/event snapshots")
        let samples = DemoData.events(on: day, calendar: calendar)
        check(samples.allSatisfy { event in event.calendarColor == DemoData.calendars.first { $0.id == event.calendarID }?.color }, "Demo events retain their explicit sample calendar palette")
        var browsing = TimelineScrollWindow()
        let browseNow = date(18, 15)
        check(browsing.isFollowingNow && browsing.window(now: browseNow, calendar: calendar) == ModeSchedule.window(at: browseNow, calendar: calendar),
              "Timeline starts on the widget's live window")
        let browseBounds = TimelineScrollWindow.bounds(now: browseNow, calendar: calendar)
        check(browseBounds.lowerBound == calendar.startOfDay(for: browseNow),
              "The native scroll content begins at today's local midnight")
        check(browseBounds.upperBound.addingTimeInterval(TimelineScrollWindow.duration) <= browseNow.addingTimeInterval(48 * 3600)
              && browseBounds.upperBound.addingTimeInterval(TimelineScrollWindow.duration) > browseNow.addingTimeInterval(47.5 * 3600),
              "The native scroll content ends at the existing roughly 48-hour horizon")
        check(browseBounds.upperBound == browseNow.addingTimeInterval(48 * 3600 - TimelineScrollWindow.duration),
              "The range horizon is continuous rather than rounded to a half-hour grid")
        let nativeViewportWidth = 200.0
        let unsnappedOffset = date(18, 25).addingTimeInterval(12.375).timeIntervalSince(browseBounds.lowerBound)
            / TimelineScrollWindow.duration * nativeViewportWidth
        browsing.observe(offset: unsnappedOffset, width: nativeViewportWidth, now: browseNow, calendar: calendar)
        check(browsing.start.map { abs($0.timeIntervalSince(date(18, 25).addingTimeInterval(12.375))) < 0.000001 } == true,
              "Native offset observation maps continuous point offsets to continuous browsing time")
        browsing.observe(offset: -15, width: nativeViewportWidth, now: browseNow, calendar: calendar)
        check(browsing.start.map { $0 < browseBounds.lowerBound } == true,
              "Leading-edge overscroll is observed without hard-clamping the native gesture")
        let lastOffset = browseBounds.upperBound.timeIntervalSince(browseBounds.lowerBound)
            / TimelineScrollWindow.duration * nativeViewportWidth
        browsing.observe(offset: lastOffset + 15, width: nativeViewportWidth, now: browseNow, calendar: calendar)
        check(browsing.start.map { $0 > browseBounds.upperBound } == true,
              "Trailing-edge overscroll is observed without hard-clamping the native gesture")
        let stableBrowse = browsing
        browsing.observe(offset: 20, width: 0, now: browseNow, calendar: calendar)
        browsing.observe(offset: .nan, width: nativeViewportWidth, now: browseNow, calendar: calendar)
        browsing.observe(offset: 20, width: .infinity, now: browseNow, calendar: calendar)
        check(browsing == stableBrowse, "Invalid native geometry cannot corrupt the browsing window")
        let unsnappedStart = date(18, 25).addingTimeInterval(12.375)
        browsing.start = unsnappedStart
        check(!browsing.isFollowingNow && browsing.window(now: browseNow, calendar: calendar).start == unsnappedStart,
              "Observed native offsets retain subsecond time without interval snapping")
        browsing.start = browseBounds.lowerBound.addingTimeInterval(-3600)
        check(browsing.window(now: browseNow, calendar: calendar).start == browseBounds.lowerBound,
              "Visible-window queries stay at the first date during native leading-edge rubber banding")
        browsing.start = browseBounds.upperBound.addingTimeInterval(3600)
        check(browsing.window(now: browseNow, calendar: calendar).start == browseBounds.upperBound,
              "Visible-window queries stay at the last date during native trailing-edge rubber banding")
        browsing.returnToNow()
        check(browsing.isFollowingNow && browsing.window(now: browseNow, calendar: calendar).start == date(18),
              "Now restores live tracking rather than freezing a dated window")
        check(browsing.window(now: date(19, 10), calendar: calendar).start == date(19),
              "After Now the preview advances with the live clock")
        let appTimelineSource = try! String(contentsOfFile: "ModeCal/AgendaView.swift", encoding: .utf8)
        let nativeTimelineSource = try! FileManager.default.contentsOfDirectory(atPath: "ModeCal")
            .filter { $0.hasSuffix(".swift") }.sorted().map {
                try String(contentsOfFile: "ModeCal/\($0)", encoding: .utf8)
            }.joined(separator: "\n")
        check(nativeTimelineSource.contains("ScrollView(.horizontal") && !appTimelineSource.contains("DragGesture("),
              "The embedded chart uses a native horizontal ScrollView with no DragGesture time scrub")
        check(!nativeTimelineSource.contains(".scrollTargetBehavior(.paging)")
              && !nativeTimelineSource.contains(".scrollTargetBehavior(.viewAligned")
              && !nativeTimelineSource.contains("browsing.snap("),
              "Finger release has no paging, view alignment, or interval-snap action")
        check(nativeTimelineSource.contains(".scrollBounceBehavior(.always, axes: .horizontal)"),
              "The horizontal timeline explicitly enables system rubber-band bounce at both content edges")
        check(!appTimelineSource.contains(".digitalCrownRotation(") && appTimelineSource.contains(".focusable(false)"),
              "The embedded horizontal chart cannot take Crown focus from the vertical agenda")
        let pastWindow = DateInterval(start: date(13), duration: TimelineScrollWindow.duration)
        let pastPreview = TimelineProjection(date: browseNow, events: samples, calendar: calendar,
                                             settings: DisplaySettings(group: .everything), window: pastWindow)
        check(!pastPreview.visibleEvents.isEmpty && pastPreview.visibleEvents.allSatisfy { $0.end > pastWindow.start && $0.start < pastWindow.end },
              "Browsing earlier today restores events that have already ended")
        check(!pastPreview.showsNowMarker && pastPreview.date == browseNow, "Browsing keeps the real clock and hides an out-of-window now line")
        let laterWindow = DateInterval(start: date(23), duration: TimelineScrollWindow.duration)
        check(laterWindow.end > calendar.date(byAdding: .day, value: 1, to: day)!, "Browsing windows cross midnight without truncation")
        let livePreview = TimelineProjection(date: browseNow, events: samples, calendar: calendar)
        check(livePreview.showsNowMarker, "The live preview retains its real now line")
        let workPreview = TimelineProjection(date: browseNow, events: samples, calendar: calendar,
                                             settings: DisplaySettings(group: .work), window: pastWindow)
        check(workPreview.visibleEvents.allSatisfy { $0.set == .work }, "Browsing respects the selected mode's calendar membership")
        let halfHourWeather = WeatherAxis.columns(in: DateInterval(start: date(18, 30), duration: 4 * 3600),
                                                 forecast: DemoWeather.forecast(at: day, calendar: calendar), calendar: calendar)
        check(halfHourWeather.first?.weather.date == date(18) && halfHourWeather.count == 4,
              "Half-hour browsing uses the matching forecast hour")
        let work = TimelineProjection(date: date(13, 10), events: samples, calendar: calendar)
        check(work.hiddenFamilyCount == 3, "Hidden Family count covers the upcoming window")
        check(work.bars.allSatisfy { $0.event.set == .work }, "Family never enters Work bars")
        check(work.visibleEvents.allSatisfy { $0.set == .work }, "Family titles excluded in Work")
        let evening = TimelineProjection(date: date(17, 40), events: samples, calendar: calendar)
        check(evening.hiddenFamilyCount == 0, "Evening has no hidden count")
        check(evening.bars.contains { $0.event.set == .family }, "Evening includes Family bars")
        let overlapping = (0..<6).map { index in
            CalendarEvent(id: "overlap-\(index)", title: "Event \(index)",
                          start: date(13), end: date(15), set: .work, calendarID: DemoData.work.id)
        }
        let packed = TimelineProjection(date: date(13), events: overlapping, calendar: calendar)
        check(packed.laneCount == TimelineProjection.maxLanes && packed.bars.count == TimelineProjection.maxLanes
              && packed.overflow == overlapping.count - TimelineProjection.maxLanes,
              "Overlaps beyond the readable cap fill every lane and report leftover as overflow")
        check(packed.bars.allSatisfy { (0..<TimelineProjection.maxLanes).contains($0.lane) }, "No lane beyond the cap")
        check(packed.overflowFraction != nil, "Overflow is anchored at the busiest instant")
        // 2:00, 3:00, and three overlapping at 4:00: the whole window uses 3 rows.
        let example = LaneFixtures.events(.three, on: day, calendar: calendar)
        let exampleProjection = TimelineProjection(date: date(14), events: example, calendar: calendar,
                                                settings: DisplaySettings(group: .everything))
        check(exampleProjection.laneCount == 3 && exampleProjection.overflow == 0 && exampleProjection.bars.count == 5,
              "A 2:00, 3:00, and 4:00 triple overlap uses three rows for the whole window")
        let twoPM = example.first { $0.id.hasSuffix("focus") }
        let threePM = example.first { $0.id.hasSuffix("walk") }
        let fourPM = example.filter { $0.start == date(16) }
        check(twoPM != nil && threePM != nil && fourPM.count == 3, "The example has the expected 2:00, 3:00 and 4:00 events")
        let twoLane = exampleProjection.bars.first { $0.event.id == twoPM?.id }?.lane
        let threeLane = exampleProjection.bars.first { $0.event.id == threePM?.id }?.lane
        check(twoLane == 0 && threeLane == 0, "Solo 2:00 and 3:00 events keep a single lane across their span")
        check(Set(exampleProjection.bars.filter { fourPM.map(\.id).contains($0.event.id) }.map(\.lane)) == [0, 1, 2],
              "The three 4:00 events occupy lanes 0-2")
        let single = TimelineProjection(date: date(14), events: LaneFixtures.events(.one, on: day, calendar: calendar),
                                        calendar: calendar, settings: DisplaySettings(group: .everything))
        check(single.laneCount == 1 && single.overflow == 0 && single.bars.map(\.lane) == [0],
              "One event occupies one full-height row")
        let pair = TimelineProjection(date: date(14), events: LaneFixtures.events(.two, on: day, calendar: calendar),
                                      calendar: calendar, settings: DisplaySettings(group: .everything))
        check(pair.laneCount == 2 && pair.overflow == 0 && Set(pair.bars.map(\.lane)) == [0, 1],
              "Two overlapping events create two evenly split rows")
        let four = TimelineProjection(date: date(14), events: LaneFixtures.events(.four, on: day, calendar: calendar),
                                      calendar: calendar, settings: DisplaySettings(group: .everything))
        check(four.laneCount == 4 && four.overflow == 0 && Set(four.bars.map(\.lane)) == [0, 1, 2, 3],
              "Four overlapping events use four evenly split rows")
        // The same event cache must grow and shrink rows as its visible four-hour
        // viewport crosses a busy region; a day-wide max would fail the quiet cases.
        let browseOverlapEvents = [
            CalendarEvent(id: "scroll-quiet", title: "Morning solo", start: date(8), end: date(9),
                          set: .work, calendarID: DemoData.work.id)
        ] + (0..<4).map { index in
            CalendarEvent(id: "scroll-four-\(index)", title: "Overlap \(index)",
                          start: date(16), end: date(17), set: .work, calendarID: DemoData.work.id)
        }
        func browsedProjection(_ start: Date) -> TimelineProjection {
            TimelineProjection(date: browseNow, events: browseOverlapEvents, calendar: calendar,
                               settings: DisplaySettings(group: .everything),
                               window: DateInterval(start: start, duration: TimelineScrollWindow.duration))
        }
        let quietBrowse = browsedProjection(date(8))
        let beforeOverlap = browsedProjection(date(12))
        let enteringOverlap = browsedProjection(date(12).addingTimeInterval(1))
        let fourBrowse = browsedProjection(date(14))
        let afterOverlap = browsedProjection(date(17))
        check(quietBrowse.laneCount == 1 && beforeOverlap.laneCount == 1,
              "Quiet browsing retains one row even when the same day has a later four-event overlap")
        check(enteringOverlap.laneCount == 4 && fourBrowse.laneCount == 4
              && Set(fourBrowse.bars.map(\.lane)) == [0, 1, 2, 3],
              "Rows grow to four as soon as a four-event overlap enters the visible browsing window")
        check(afterOverlap.laneCount == 1 && afterOverlap.visibleEvents.isEmpty,
              "Rows shrink again when the four-event overlap leaves the visible browsing window")
        let browseCache = TimelineLayoutCache(date: browseNow, events: browseOverlapEvents, calendar: calendar,
                                               settings: DisplaySettings(group: .everything))
        for start in [date(8), date(12), date(12).addingTimeInterval(1), date(14), date(17)] {
            let cached = browseCache.layout(at: start)
            let fresh = browsedProjection(start)
            check(cached.laneCount == fresh.laneCount
                  && Dictionary(uniqueKeysWithValues: cached.bars.map { ($0.event.id, $0.lane) })
                    == Dictionary(uniqueKeysWithValues: fresh.bars.map { ($0.event.id, $0.lane) }),
                  "Cached browsing lanes match the visible-window layout at \(start)")
        }
        let staggeredTailEvents = [
            CalendarEvent(id: "tail-long", title: "Long", start: date(8), end: date(16),
                          set: .work, calendarID: DemoData.work.id),
            CalendarEvent(id: "tail-short", title: "Short", start: date(8, 30), end: date(8, 40),
                          set: .work, calendarID: DemoData.work.id),
            CalendarEvent(id: "tail-survivor", title: "Survivor", start: date(8, 35), end: date(18),
                          set: .work, calendarID: DemoData.work.id)
        ]
        let tailCache = TimelineLayoutCache(date: browseNow, events: staggeredTailEvents, calendar: calendar,
                                           settings: DisplaySettings(group: .everything))
        let tailLayout = tailCache.layout(at: date(16))
        check(tailLayout.laneCount == 1 && tailLayout.bars.map(\.lane) == [0]
              && tailLayout.bars.first?.event.id == "tail-survivor",
              "Cached browsing compacts a surviving event into row zero after earlier competitors leave")
        let overflowCache = TimelineLayoutCache(date: browseNow,
            events: LaneFixtures.events(.overflow, on: day, calendar: calendar), calendar: calendar,
            settings: DisplaySettings(group: .everything))
        let cachedOverflow = overflowCache.layout(at: date(14))
        check(cachedOverflow.laneCount == TimelineProjection.maxLanes && cachedOverflow.overflow == 2
              && cachedOverflow.bars.count == TimelineProjection.maxLanes,
              "Cached native browsing retains the five-row cap and overflow count")
        // Differential check across the full range, including midnight and exact
        // membership boundaries. Cached fractions are intentionally representative;
        // visible membership, row count, overflow and lane assignment must match.
        let mixedBrowseEvents = browseOverlapEvents + staggeredTailEvents
            + LaneFixtures.events(.overflow, on: day, calendar: calendar)
            + [CalendarEvent(id: "scroll-next-day", title: "Next-day overlap", start: date(23),
                             end: date(23).addingTimeInterval(3 * 3600), set: .family,
                             calendarID: DemoData.family.id)]
        let mixedBrowseCache = TimelineLayoutCache(date: browseNow, events: mixedBrowseEvents, calendar: calendar,
                                                  settings: DisplaySettings(group: .everything))
        var cacheBoundaryStarts = stride(from: 0.0,
            through: browseBounds.upperBound.timeIntervalSince(browseBounds.lowerBound), by: 7 * 60).map {
                browseBounds.lowerBound.addingTimeInterval($0)
            }
        for event in mixedBrowseEvents {
            for boundary in [event.start.addingTimeInterval(-TimelineScrollWindow.duration), event.end] {
                cacheBoundaryStarts += [-0.001, 0, 0.001].map { boundary.addingTimeInterval($0) }
                    .filter { browseBounds.contains($0) }
            }
        }
        check(cacheBoundaryStarts.allSatisfy { start in
            let cached = mixedBrowseCache.layout(at: start)
            let fresh = TimelineProjection(date: browseNow, events: mixedBrowseEvents, calendar: calendar,
                settings: DisplaySettings(group: .everything),
                window: DateInterval(start: start, duration: TimelineScrollWindow.duration))
            return cached.laneCount == fresh.laneCount && cached.overflow == fresh.overflow
                && cached.visibleEvents.map(\.id) == fresh.visibleEvents.map(\.id)
                && Dictionary(uniqueKeysWithValues: cached.bars.map { ($0.event.id, $0.lane) })
                    == Dictionary(uniqueKeysWithValues: fresh.bars.map { ($0.event.id, $0.lane) })
        }, "Cached layout matches fresh visible membership, rows and overflow across the full browse range and exact boundaries")
        let overflowed = TimelineProjection(date: date(14), events: LaneFixtures.events(.overflow, on: day, calendar: calendar),
                                            calendar: calendar, settings: DisplaySettings(group: .everything))
        check(overflowed.laneCount == TimelineProjection.maxLanes && overflowed.overflow == 2
              && overflowed.bars.count == TimelineProjection.maxLanes && overflowed.overflowFraction != nil,
              "Seven overlapping events cap at five lanes and show +2 at the busiest point")
        let adjoining = [
            CalendarEvent(id: "a", title: "A", start: date(13), end: date(14), set: .work, calendarID: DemoData.work.id),
            CalendarEvent(id: "b", title: "B", start: date(14), end: date(15), set: .work, calendarID: DemoData.work.id)
        ]
        let reused = TimelineProjection(date: date(13), events: adjoining, calendar: calendar)
        check(reused.bars.map(\.lane) == [0, 0], "Touching boundaries reuse a lane")
        let dates = ModeSchedule.entryDates(from: date(7), events: samples, calendar: calendar)
        check(dates.contains(date(9)) && dates.contains(date(17)), "Precomputed schedule flips")
        let sameDaySamples = samples.filter { calendar.isDate($0.start, inSameDayAs: day) && calendar.isDate($0.end, inSameDayAs: day) }
        check(!sameDaySamples.isEmpty && sameDaySamples.allSatisfy { dates.contains($0.start) && dates.contains($0.end) },
              "All event starts and ends precomputed")
        check(Set(dates).count == dates.count && dates == dates.sorted(), "Timeline dates sorted and unique")
        let midnight = calendar.date(byAdding: .day, value: 1, to: day)!
        check(ModeSchedule.window(at: date(23, 50), calendar: calendar).end == midnight.addingTimeInterval(3 * 3600),
              "The live four-hour window rolls through local midnight")
        func tomorrow(_ hour: Int, _ minute: Int = 0) -> Date {
            ModeSchedule.time(hour, minute: minute, on: midnight, calendar: calendar)
        }
        let overnightEvent = CalendarEvent(id: "tomorrow-calendar-event", title: "Next-day event",
            start: tomorrow(2, 15), end: tomorrow(2, 45), set: .family,
            calendarID: "next-day-calendar")
        let overnightSelection = CalendarSelection(everythingIDs: ["next-day-calendar"])
        let overnightHours = [date(23)] + (0...5).map { tomorrow($0) }
        let overnightJSON = try! JSONSerialization.data(withJSONObject: ["hourly": [
            "time": overnightHours.map(\.timeIntervalSince1970),
            "temperature_2m": Array(61...67),
            "weather_code": Array(repeating: 0, count: overnightHours.count),
            "is_day": Array(repeating: 0, count: overnightHours.count)
        ]])
        let overnightForecast = try! OpenMeteoSource.decode(overnightJSON, at: date(23, 27))
        let overnightCases: [(String, Date, Date, Date, [String])] = [
            ("23:30", date(23, 30), date(23), tomorrow(3), ["11", "12", "1", "2"]),
            ("23:59", date(23, 59), date(23), tomorrow(3), ["11", "12", "1", "2"]),
            ("00:00", midnight, midnight, tomorrow(4), ["12", "1", "2", "3"]),
            ("01:00", tomorrow(1), tomorrow(1), tomorrow(5), ["1", "2", "3", "4"])
        ]
        for (name, clock, expectedStart, expectedEnd, expectedLabels) in overnightCases {
            let rolling = ModeSchedule.window(at: clock, calendar: calendar)
            check(rolling.start == expectedStart && rolling.end == expectedEnd && rolling.duration == 4 * 3600,
                  "\(name) keeps the full rolling start/end and four-hour duration")
            let ticks = TimelineAxis.ticks(in: rolling, calendar: calendar)
            check(ticks.count == 9 && ticks.filter(\.isHour).count == 5
                  && ticks.contains { $0.date == expectedStart.addingTimeInterval(30 * 60) }
                  && ticks.last?.date == expectedEnd && ticks.last?.fraction == 1,
                  "\(name) includes hour and half-hour gridlines beyond midnight")
            let nextDayProjection = TimelineProjection(date: clock, events: [overnightEvent], calendar: calendar,
                settings: DisplaySettings(group: .everything), selection: overnightSelection)
            check(nextDayProjection.visibleEvents == [overnightEvent]
                  && nextDayProjection.bars.count == 1 && nextDayProjection.bars[0].startFraction > 0,
                  "\(name) includes events from a next-day calendar inside the window")
            let weather = WeatherAxis.columns(in: rolling, forecast: overnightForecast, calendar: calendar)
            check(weather.map { TimelineAxis.hourLabel(at: $0.date, calendar: calendar) } == expectedLabels,
                  "\(name) keeps hour labels running as 11, 12, 1 and onward")
            check(weather.count == 4 && weather.allSatisfy {
                $0.weather.date == $0.date && $0.weather.fahrenheit >= 61
            } && weather.contains { $0.date >= midnight && $0.weather.fahrenheit >= 62 },
                  "\(name) preserves actual decoded next-day hourly temperatures")
            check(overnightForecast.covers(rolling, calendar: calendar),
                  "\(name) validates forecast coverage for all visible next-day hours")
            let entries = ModeSchedule.entryDates(from: clock, events: [overnightEvent], calendar: calendar)
            let firstReload = max(clock, midnight)
            check(entries.contains(firstReload) && entries.contains(firstReload.addingTimeInterval(5 * 60))
                  && entries.contains(firstReload.addingTimeInterval(60 * 60))
                  && entries.last == clock.addingTimeInterval(24 * 3600),
                  "\(name) schedules midnight or the first post-midnight reload plus later entries")
            check(entries.contains(overnightEvent.start) && entries.contains(overnightEvent.end),
                  "\(name) schedules exact next-day event starts and ends")
            check(entries.contains(tomorrow(9)) && entries.contains(tomorrow(17)),
                  "\(name) precomputes tomorrow's schedule boundaries")
        }
        let truncatedForecast = WeatherForecast(fetchedAt: date(23, 27), hours: [overnightForecast.hours[0]])
        check(!truncatedForecast.covers(ModeSchedule.window(at: date(23, 30), calendar: calendar), calendar: calendar),
              "A forecast with only today's last hour does not cover the midnight window")
        var selection = CalendarSelection()
        selection.set("existing-calendar", in: .work, enabled: true)
        selection.set("existing-calendar", in: .family, enabled: true)
        check(selection.workIDs == ["existing-calendar"] && selection.familyIDs == ["existing-calendar"], "Calendar membership may overlap")
        // Round 11: per-mode IDs, separate data namespaces and versioned persistence.
        let catalog = [CalendarDescriptor(id: "ek-work", title: "Office", source: "Exchange"),
                       CalendarDescriptor(id: "ek-family", title: "Home", source: "iCloud"),
                       CalendarDescriptor(id: "ek-other", title: "Other", source: "Local")]
        var mapping = CalendarSelection(workIDs: ["ek-work"], familyIDs: ["ek-family"])
        check(mapping.calendarIDs(in: .everything, available: catalog).isEmpty, "Unconfigured Everything never opts calendars into a mode")
        let added = catalog + [CalendarDescriptor(id: "ek-new", title: "New", source: "Local")]
        check(!mapping.calendarIDs(in: .everything, available: added).contains("ek-new"), "Newly available calendars stay hidden until selected in a mode")
        mapping.set("ek-work", in: .everything, enabled: true, available: catalog)
        mapping.set("ek-family", in: .everything, enabled: true, available: catalog)
        mapping.set("ek-other", in: .everything, enabled: false, available: catalog)
        check(mapping.everythingIDs == ["ek-work", "ek-family"], "Everything retains only its explicit membership")
        check(!mapping.calendarIDs(in: .everything, available: added).contains("ek-new"), "Customized Everything does not auto-add later calendars")
        mapping.set("ek-work", in: .family, enabled: true)
        check(mapping.workIDs.contains("ek-work") && mapping.familyIDs.contains("ek-work"), "Adding Family membership preserves Work")
        let realEvents = catalog.map { CalendarEvent(id: $0.id, title: $0.title, start: date(13), end: date(14), set: .family, calendarID: $0.id) }
        for (group, expected) in [(CalendarGroup.work, Set(["ek-work"])), (.family, Set(["ek-work", "ek-family"])), (.everything, Set(["ek-work", "ek-family"]))] {
            let projected = TimelineProjection(date: date(13), events: realEvents, calendar: calendar,
                settings: DisplaySettings(group: group), selection: mapping)
            check(Set(projected.visibleEvents.map(\.id)) == expected, "\(group.title) filters EventKit-style IDs regardless of legacy event role")
        }
        mapping.set("ek-work", in: .everything, enabled: false, available: catalog)
        mapping.set("ek-family", in: .everything, enabled: false, available: catalog)
        check(mapping.everythingIDs == [] && !mapping.contains("ek-new", in: .everything), "An explicit empty Everything remains empty")
        var sampleMapping = CalendarSelection(demoEnabled: true)
        check(sampleMapping.calendarIDs(in: .work) == [DemoData.work.id, DemoData.meetings.id], "Fresh demo seeds the original Work catalog")
        check(sampleMapping.calendarIDs(in: .everything, available: DemoData.calendars).count == 5, "Fresh demo Everything contains five calendars")
        sampleMapping.set(DemoData.meetings.id, in: .work, enabled: false, available: DemoData.calendars)
        sampleMapping.set(DemoData.work.id, in: .family, enabled: true)
        check(sampleMapping.calendarIDs(in: .work) == [DemoData.work.id] && sampleMapping.contains(DemoData.work.id, in: .family), "Demo edits override seeds and allow overlapping membership")
        sampleMapping.set("ek-real", in: .work, enabled: true)
        check(!sampleMapping.calendarIDs(in: .work).contains("ek-real"), "Real IDs cannot enter the demo namespace")
        let filteredDemo = TimelineProjection(date: date(13), events: samples, calendar: calendar,
            settings: DisplaySettings(group: .work), selection: sampleMapping)
        check(!filteredDemo.visibleEvents.contains { $0.calendarID == DemoData.meetings.id } && filteredDemo.visibleEvents.contains { $0.calendarID == DemoData.work.id }, "Removing demo Meetings hides its events while retaining Work events")
        sampleMapping.demoEnabled = false
        for group in [CalendarGroup.work, .family, .everything] {
            sampleMapping.set(DemoData.personal.id, in: group, enabled: true, available: DemoData.calendars)
        }
        check(sampleMapping.workIDs.isEmpty && sampleMapping.familyIDs.isEmpty && sampleMapping.everythingIDs == nil, "Demo IDs are never written to real modes")
        let selectionSuite = "ModeCalSelectionTests.\(UUID().uuidString)"
        let selectionDefaults = UserDefaults(suiteName: selectionSuite)!
        defer { selectionDefaults.removePersistentDomain(forName: selectionSuite) }
        let selectionPayload = SelectionSyncPayload(selection: sampleMapping, calendars: DemoData.calendars, updatedAt: day)
        let encodedSelection = try! JSONEncoder().encode(selectionPayload)
        check(try! JSONDecoder().decode(SelectionSyncPayload.self, from: encodedSelection) == selectionPayload, "Selection payload round-trips memberships, colors, catalog and timestamp")
        check(SharedSettings.applySelectionPayload(selectionPayload, defaults: selectionDefaults), "New selection payload applies to App Group storage")
        let reopenedSelection = UserDefaults(suiteName: selectionSuite)!
        check(SharedSettings.load(defaults: reopenedSelection) == sampleMapping && SharedSettings.loadSelectionPayload(defaults: reopenedSelection) == selectionPayload, "Selection and payload survive reopening App Group preferences")
        check(!SharedSettings.applySelectionPayload(selectionPayload, defaults: reopenedSelection), "Duplicate selection timestamp is ignored")
        check(!SharedSettings.applySelectionPayload(SelectionSyncPayload(selection: mapping, calendars: catalog, updatedAt: day.addingTimeInterval(-1)), defaults: reopenedSelection), "Older mapping cannot overwrite newer phone state")
        let ekWork = "E1C3A5B7-D901-4F23-8A6C-2B4D6E8F0A12"
        let ekHome = "7F2A9C10-4B55-4E18-9D70-C3A1B8E4F216"
        let phoneCatalog = [
            CalendarDescriptor(id: ekWork, title: "Work", source: "Work (Exchange)"),
            CalendarDescriptor(id: ekHome, title: "Home", source: "iCloud")
        ]
        var watchSelection = CalendarSelection(workIDs: [ekWork], familyIDs: [ekHome], demoEnabled: false)
        watchSelection.set(ekWork, in: .work, enabled: false, available: phoneCatalog)
        check(!watchSelection.contains(ekWork, in: .work, available: phoneCatalog) && watchSelection.familyIDs.contains(ekHome),
              "Watch checkbox toggle removes a real EventKit ID from Work only")
        watchSelection.set(ekWork, in: .work, enabled: true, available: phoneCatalog)
        check(watchSelection.contains(ekWork, in: .work, available: phoneCatalog),
              "Watch checkbox toggle can restore a real EventKit ID")
        let phoneFirst = SelectionSyncPayload(selection: CalendarSelection(workIDs: [ekWork], familyIDs: [ekHome], demoEnabled: false),
                                              calendars: phoneCatalog, updatedAt: day)
        let staleWatch = SelectionSyncPayload(selection: CalendarSelection(workIDs: [], familyIDs: [ekHome], demoEnabled: false),
                                              calendars: phoneCatalog, updatedAt: day.addingTimeInterval(-2))
        let laterWatch = SelectionSyncPayload(selection: watchSelection, calendars: phoneCatalog,
                                              updatedAt: day.addingTimeInterval(5))
        let syncSuite = "ModeCalWatchSelection.\(UUID().uuidString)"
        let syncDefaults = UserDefaults(suiteName: syncSuite)!
        defer { syncDefaults.removePersistentDomain(forName: syncSuite) }
        check(SharedSettings.applySelectionPayload(phoneFirst, defaults: syncDefaults), "Phone membership is stored first")
        check(!SharedSettings.applySelectionPayload(staleWatch, defaults: syncDefaults), "Stale watch write loses to newer phone state")
        check(SharedSettings.load(defaults: syncDefaults).workIDs.contains(ekWork), "Phone membership is unchanged after a stale watch write")
        check(SharedSettings.applySelectionPayload(laterWatch, defaults: syncDefaults), "Later watch write wins last-write-wins")
        check(SharedSettings.load(defaults: syncDefaults) == watchSelection &&
              SharedSettings.loadSelectionPayload(defaults: syncDefaults) == laterWatch,
              "Phone App Group reflects the newer watch membership")
        let legacy = Data("{\"workIDs\":[\"old-work\"],\"familyIDs\":[\"old-family\"],\"demoEnabled\":true}".utf8)
        let migrated = try! JSONDecoder().decode(CalendarSelection.self, from: legacy)
        check(migrated.workIDs == ["old-work"] && migrated.demoWorkIDs == nil && migrated.calendarIDs(in: .work).count == 2 && migrated.everythingIDs == nil, "Legacy selection migrates without losing real IDs and seeds demo only once")
        let localAlias = CalendarDescriptor(id: "watch-id", title: "Office", source: "Exchange")
        check(CalendarDescriptor.canonicalID(for: localAlias, catalog: catalog) == "ek-work", "Watch matches differing IDs by unique title and source")
        check(CalendarDescriptor.canonicalID(for: catalog[0], catalog: catalog) == "ek-work", "Exact identifier match takes priority")
        check(CalendarDescriptor.canonicalID(for: localAlias, catalog: catalog + [CalendarDescriptor(id: "duplicate", title: "Office", source: "Exchange")]) == nil, "Ambiguous title/source aliases are rejected")
        let huge = (0..<1000).map { CalendarEvent(id: "snapshot-\($0)", title: String(repeating: "Long event ", count: 30), start: date(13), end: date(14), set: .work, calendarID: "ek-work") }
        let compact = EventSnapshotPayload.compact(at: date(13), events: huge, isDemo: false, calendar: calendar)
        check(compact.truncated && compact.events.count < huge.count && (try! JSONEncoder().encode(compact)).count <= 28_000, "Event fallback stays bounded and records truncation")
        let compactRoundTrip = try! JSONDecoder().decode(EventSnapshotPayload.self, from: JSONEncoder().encode(compact))
        check(compactRoundTrip == compact && compact.isValid(at: date(13), demoEnabled: false), "Day snapshot round-trips and is valid for its day")
        let horizonEnd = calendar.date(byAdding: .day, value: Agenda.horizonDays, to: day)!
        check(compact.end == horizonEnd && compact.isValid(at: midnight, demoEnabled: false),
              "Event fallback covers the agenda horizon and stays valid the next morning")
        check(!compact.isValid(at: horizonEnd, demoEnabled: false) && !compact.isValid(at: date(13), demoEnabled: true),
              "Expired or wrong-mode snapshots are not used")
        let allDay = CalendarEvent(id: "all-day", title: "Holiday", start: day, end: midnight, set: .family, isAllDay: true, calendarID: DemoData.family.id)
        let privateDay = TimelineProjection(date: date(13), events: [allDay], calendar: calendar)
        check(privateDay.bars.isEmpty && privateDay.hiddenFamilyCount == 1, "All-day Family also stays private")
        for components in [DateComponents(year: 2026, month: 3, day: 8), DateComponents(year: 2026, month: 11, day: 1)] {
            let dstDay = calendar.date(from: components)!
            let morning = ModeSchedule.time(9, on: dstDay, calendar: calendar)
            let night = ModeSchedule.time(17, on: dstDay, calendar: calendar)
            let entries = ModeSchedule.entryDates(from: dstDay, events: [], schedule: ScheduleRule(weekdays: Set(1...7)), calendar: calendar)
            check(entries.contains(morning) && entries.contains(night), "DST day preserves 09:00 and 17:00 local boundaries")
        }
        func resolve(_ hour: Int, widget: CalendarGroup = .automatic, selected: CalendarGroup = .automatic,
                     preview: FocusPreview = .off, focus: CalendarGroup? = nil) -> GroupResolution {
            GroupResolver.resolve(at: date(hour), widget: widget, selected: selected, preview: preview, focus: focus, calendar: calendar)
        }
        check(resolve(9).group == .work && resolve(17).group == .everything, "Automatic respects 09:00 and 17:00 boundaries")
        check(resolve(13, selected: .family).group == .family, "Manual Family overrides working hours")
        check(resolve(20, selected: .work).group == .work, "Manual Work overrides evening")
        check(resolve(13, selected: .everything).group == .everything, "Everything includes both groups during Work hours")
        check(resolve(13, focus: .family).group == .family, "Real Focus filter overrides Work fallback")
        check(resolve(20, focus: .work).source == .focus, "Real Work Focus overrides evening fallback")
        check(resolve(13, focus: .automatic).source == .schedule, "Default Focus parameter restores fallback")
        check(resolve(20, preview: .work).group == .work, "Simulated Work overrides evening")
        check(resolve(13, preview: .home).group == .family, "Simulated Home shows Family during Work hours")
        check(resolve(13, preview: .home, focus: .work).source == .preview, "Simulator preview overrides real filter")
        check(resolve(13, preview: .off, focus: .family).source == .focus, "Preview Off preserves an actual Focus filter")
        check(resolve(20, preview: .off).source == .schedule, "Preview Off without a filter restores time rule")
        check(resolve(13, selected: .everything, preview: .work, focus: .family).source == .selection, "Manual app group wins over Focus")
        check(resolve(13, widget: .family, selected: .work, preview: .work).source == .widget, "Complication configuration has highest priority")
        check(resolve(20, widget: .automatic, selected: .family).group == .family, "Automatic complication follows app group")

        // One editable rule, shared by the resolver, persistence and timeline provider.
        let saturday = calendar.date(from: DateComponents(year: 2026, month: 11, day: 28, hour: 10))!
        let sunday = calendar.date(byAdding: .day, value: 1, to: saturday)!
        for weekend in [saturday, sunday] {
            check(GroupResolver.resolve(at: weekend, calendar: calendar).group == .everything,
                  "Default weekend is Everything")
            check(ModeSchedule.boundaries(on: weekend, calendar: calendar).isEmpty,
                  "Unselected weekend has no scheduled boundaries")
        }
        let edited = ScheduleRule(startMinute: 602, endMinute: 1083, weekdays: [2, 7], group: .family)
        for (hour, minute, expected) in [(10, 1, CalendarGroup.everything), (10, 2, .family),
                                        (18, 2, .family), (18, 3, .everything)] {
            check(GroupResolver.resolve(at: date(hour, minute), schedule: edited, calendar: calendar).group == expected,
                  "Edited Family window resolves at \(hour):\(minute)")
        }
        let tuesday = calendar.date(byAdding: .day, value: 1, to: date(12))!
        check(ModeSchedule.group(at: tuesday, schedule: edited, calendar: calendar) == .everything,
              "Edited rule excludes unselected weekdays")
        check(ModeSchedule.group(at: calendar.date(byAdding: .minute, value: 30, to: saturday)!, schedule: edited, calendar: calendar) == .family,
              "Edited rule can include Saturday")
        let editedDates = ModeSchedule.entryDates(from: date(8), events: samples, schedule: edited, calendar: calendar)
        check(editedDates.contains(date(10, 2)) && editedDates.contains(date(18, 3)),
              "Timeline includes exact edited boundaries beyond five-minute ticks")
        check(ModeSchedule.entryDates(from: date(10, 2), events: [], schedule: edited, calendar: calendar).contains(date(10, 2)),
              "Timeline requested exactly at a boundary includes that instant")
        for group in [CalendarGroup.work, .family, .everything] {
            for hour in [8, 10, 18] {
                let manual = GroupResolver.resolve(at: date(hour), selected: group, preview: .home,
                                                  focus: .work, schedule: edited, calendar: calendar)
                check(manual.group == group && manual.source == .selection,
                      "Manual \(group.title) overrides preview, Focus and edited schedule at \(hour)")
                let focused = GroupResolver.resolve(at: date(hour), focus: group, schedule: edited, calendar: calendar)
                check(focused.group == group && focused.source == .focus,
                      "Focus \(group.title) overrides edited schedule at \(hour)")
            }
        }
        let configured = GroupResolver.resolve(at: date(10), widget: .family, selected: .work,
                                               preview: .work, focus: .everything, schedule: edited, calendar: calendar)
        check(configured.group == .family && configured.source == .widget, "Configured widget wins over every lower priority")
        let scheduleSuite = "ModeCalScheduleTests.\(UUID().uuidString)"
        let scheduleDefaults = UserDefaults(suiteName: scheduleSuite)!
        defer { scheduleDefaults.removePersistentDomain(forName: scheduleSuite) }
        check(SharedSettings.loadSchedulePayload(defaults: scheduleDefaults) == nil, "Missing schedule uses the built-in default")
        let schedulePayload = ScheduleSyncPayload(schedule: edited, updatedAt: day)
        let scheduleData = try! JSONEncoder().encode(schedulePayload)
        check(try! JSONDecoder().decode(ScheduleSyncPayload.self, from: scheduleData) == schedulePayload,
              "Schedule payload round-trips times, weekdays, group and timestamp")
        check(SharedSettings.applySchedulePayload(schedulePayload, defaults: scheduleDefaults), "Received schedule is applied")
        let reopenedDefaults = UserDefaults(suiteName: scheduleSuite)!
        check(SharedSettings.loadSchedulePayload(defaults: reopenedDefaults) == schedulePayload,
              "Schedule survives reopening persisted preferences")
        check(!SharedSettings.applySchedulePayload(ScheduleSyncPayload(schedule: .default, updatedAt: day.addingTimeInterval(-1)), defaults: reopenedDefaults),
              "Older schedule context cannot overwrite a newer edit")
        check(!SharedSettings.applySchedulePayload(schedulePayload, defaults: reopenedDefaults), "Duplicate schedule context is ignored")
        for invalid in [ScheduleRule(startMinute: -1), ScheduleRule(endMinute: 1440),
                        ScheduleRule(startMinute: 1020, endMinute: 540), ScheduleRule(weekdays: [0, 8]),
                        ScheduleRule(group: .automatic)] {
            let data = try! JSONEncoder().encode(invalid)
            check((try? JSONDecoder().decode(ScheduleRule.self, from: data)) == nil,
                  "Invalid schedule payload is rejected")
        }
        check(ModeSchedule.group(at: date(12), schedule: ScheduleRule(weekdays: []), calendar: calendar) == .everything,
              "No selected days disables the single window")
        for components in [DateComponents(year: 2026, month: 3, day: 8), DateComponents(year: 2026, month: 11, day: 1)] {
            let dstDay = calendar.date(from: components)!
            let dstRule = ScheduleRule(startMinute: 542, endMinute: 1023, weekdays: [1])
            let boundaries = ModeSchedule.boundaries(on: dstDay, schedule: dstRule, calendar: calendar)
            let entries = ModeSchedule.entryDates(from: dstDay, events: [], schedule: dstRule, calendar: calendar)
            check(boundaries == [ModeSchedule.time(9, minute: 2, on: dstDay, calendar: calendar),
                                 ModeSchedule.time(17, minute: 3, on: dstDay, calendar: calendar)] && boundaries.allSatisfy(entries.contains),
                  "DST timeline uses edited local boundaries on a selected Sunday")
            check(ModeSchedule.group(at: boundaries[0].addingTimeInterval(-1), schedule: dstRule, calendar: calendar) == .everything &&
                  ModeSchedule.group(at: boundaries[0], schedule: dstRule, calendar: calendar) == .work &&
                  ModeSchedule.group(at: boundaries[1], schedule: dstRule, calendar: calendar) == .everything,
                  "DST boundaries keep inclusive start and exclusive end")
        }

        // Focus selects an existing ModeCal mode; calendars remain in its shared membership.
        for mode in [CalendarGroup.work, .family] {
            let chosen = FocusCalendarSet(mode: mode)
            let payload = FocusSyncPayload(selection: chosen, updatedAt: day)
            check(payload.selection?.mode == mode && payload.selection?.calendars.isEmpty == true,
                  "\(mode.title) Focus carries a mode rather than calendar entities")
            let decoded = try! JSONDecoder().decode(FocusSyncPayload.self, from: JSONEncoder().encode(payload))
            check(decoded == payload, "\(mode.title) mode payload round-trips")
            var selection = CalendarSelection(demoEnabled: true)
            selection.defaultRouting = true; selection.appliedFocus = decoded.selection
            let projected = TimelineProjection(date: date(13), events: samples, calendar: calendar, selection: selection)
            check(projected.displayName == mode.title && projected.resolution.source == .focus
                  && projected.visibleEvents.allSatisfy { CalendarSelection(demoEnabled: true).includes($0, in: mode) },
                  "\(mode.title) Focus uses the existing membership and its mode name")
        }
        let cleared = FocusSyncPayload(selection: nil, updatedAt: day)
        let clearData = try! JSONEncoder().encode(cleared)
        check(try! JSONDecoder().decode(FocusSyncPayload.self, from: clearData) == cleared, "Focus clear round-trips")
        check(String(decoding: clearData, as: UTF8.self).contains("\"selection\":null"), "Clear is explicit null")
        check((try? JSONDecoder().decode(FocusSyncPayload.self, from: Data("{\"updatedAt\":0}".utf8))) == nil,
              "Damaged payload cannot silently clear Focus")
        let legacyFocusData = try! JSONEncoder().encode(FocusCalendarSet(calendars: [DemoData.work], label: " Work "))
        let legacyFocus = try! JSONDecoder().decode(FocusCalendarSet.self, from: legacyFocusData)
        check(legacyFocus.calendarIDs == [DemoData.work.id] && legacyFocus.label == "Work",
              "Legacy filter calendar IDs and trimmed label remain decodable for light migration")
        for label in ["Work", "Old custom Focus"] {
            let migrationSuite = "ModeCalR24CMigration.\(UUID().uuidString)"
            let migrationDefaults = UserDefaults(suiteName: migrationSuite)!
            defer { migrationDefaults.removePersistentDomain(forName: migrationSuite) }
            let oldMapping = CalendarSelection(workIDs: ["existing-work"], familyIDs: ["existing-family"], demoEnabled: label == "Work",
                                              everythingIDs: ["old-default"])
            migrationDefaults.set(try! JSONEncoder().encode(oldMapping), forKey: "calendarSelection.v1")
            let oldFilter = FocusSyncPayload(selection: FocusCalendarSet(calendars: [
                CalendarDescriptor(id: "old-filter", title: "Saved calendar", source: "Account")
            ], label: label), updatedAt: day)
            migrationDefaults.set(try! JSONEncoder().encode(oldFilter), forKey: FocusSyncPayload.contextKey)
            let preserved = SharedSettings.load(defaults: migrationDefaults)
            let target: CalendarGroup = label == "Work" ? .work : .everything
            let preservedRealIDs = target == .work ? preserved.workIDs : (preserved.everythingIDs ?? [])
            check(preserved.workIDs.contains("existing-work") && preserved.familyIDs == ["existing-family"]
                  && preserved.everythingIDs?.contains("old-default") == true
                  && preservedRealIDs.contains("old-filter") && preserved.demoEnabled == oldMapping.demoEnabled,
                  "Legacy \(label) filter merges IDs into an existing mode while preserving every saved membership")
            check(SharedSettings.load(defaults: migrationDefaults) == preserved,
                  "Legacy \(label) filter migration is idempotent")
        }
        for group in [CalendarGroup.work, .family, .everything] {
            let projection = TimelineProjection(date: date(13, 10), events: samples, calendar: calendar,
                                               settings: DisplaySettings(group: group))
            check(!projection.visibleEvents.isEmpty && projection.visibleEvents.allSatisfy { CalendarSelection(demoEnabled: true).includes($0, in: group) }, "Demo events honor \(group.title)")
        }
        let both = TimelineProjection(date: date(13, 10), events: samples, calendar: calendar, settings: DisplaySettings(group: .everything))
        check(Set(both.visibleEvents.map(\.set)) == [.work, .family] && both.hiddenFamilyCount == 0, "Everything is the union with no hidden Family count")
        let familyOnly = TimelineProjection(date: date(13), events: [allDay], calendar: calendar, settings: DisplaySettings(group: .family))
        check(familyOnly.visibleEvents == [allDay] && familyOnly.hiddenFamilyCount == 0, "Family group includes its all-day events")

        // Demo-only paths return before EventKit access or store initialization.
        var demoSelection = CalendarSelection(workIDs: ["real-work"], familyIDs: ["real-family"], demoEnabled: true)
        let reader = CalendarReader()
        let demoCalendars = reader.calendars(selection: demoSelection)
        check(demoCalendars.map(\.id) == DemoData.calendars.map(\.id) && demoCalendars.count == 5,
              "Reader exposes five demo calendars without requesting EventKit access")
        let demoSnapshot = reader.snapshot(at: day, selection: demoSelection, calendar: calendar)
        check(demoSnapshot.isDemo && demoSnapshot.events == samples, "Demo snapshot uses only the sample catalog")
        check(demoSelection.calendarIDs(in: .work).count == 2, "Demo Work group count is two")
        check(demoSelection.calendarIDs(in: .family).count == 3, "Demo Family group count is three")
        check(demoSelection.calendarIDs(in: .work).isDisjoint(with: demoSelection.calendarIDs(in: .family)),
              "Fresh demo defaults preserve the original separate Work and Family seeds")
        check(demoSelection.contains(DemoData.personal.id, in: .family) && !demoSelection.contains(DemoData.personal.id, in: .work),
              "Personal belongs to Family without a third calendar set")
        check(samples.allSatisfy { event in demoCalendars.contains { $0.id == event.calendarID && $0.demoSet == event.set } },
              "Every sample event belongs to a demo calendar in the correct group")
        check(demoCalendars.allSatisfy { source in samples.contains { $0.calendarID == source.id } },
              "Every demo calendar has recognizable sample events")
        check(Set(samples.map(\.id)).count == samples.count && samples.allSatisfy { $0.end > $0.start },
              "Sample event IDs are unique and intervals valid")
        check(samples.contains { $0.set == .family && $0.start >= date(7) && $0.end <= date(9) },
              "Morning Family events exist before Work hours")
        check(samples.contains { $0.set == .work && $0.start >= date(19) && $0.end >= date(22, 30) },
              "Evening Work events extend well past 19:00")
        func eveningProjection(_ group: CalendarGroup) -> TimelineProjection {
            TimelineProjection(date: date(19, 30), events: samples, calendar: calendar,
                               settings: DisplaySettings(group: group))
        }
        let eveningWork = eveningProjection(.work)
        let eveningFamily = eveningProjection(.family)
        let eveningEverything = eveningProjection(.everything)
        check(eveningWork.visibleEvents.count == 4 && eveningWork.visibleEvents.allSatisfy { $0.set == .work },
              "19:30 Work has four Work titles and no Family titles")
        check(!eveningWork.bars.isEmpty && eveningWork.bars.allSatisfy { $0.event.set == .work },
              "19:30 Work bars contain only Work")
        check(eveningFamily.visibleEvents.count == 5 && eveningFamily.visibleEvents.allSatisfy { $0.set == .family },
              "19:30 Family has five Family titles and no Work titles")
        check(!eveningFamily.bars.isEmpty && eveningFamily.bars.allSatisfy { $0.event.set == .family },
              "19:30 Family bars contain only Family")
        let workIDs = Set(eveningWork.visibleEvents.map(\.id))
        let familyIDs = Set(eveningFamily.visibleEvents.map(\.id))
        check(workIDs.isDisjoint(with: familyIDs) && Set(eveningEverything.visibleEvents.map(\.id)) == workIDs.union(familyIDs),
              "Evening Everything is exactly the union of distinct Work and Family events")
        check(eveningEverything.bars.count > eveningWork.bars.count && eveningEverything.bars.count > eveningFamily.bars.count &&
              Set(eveningEverything.bars.map { $0.event.set }) == [.work, .family],
              "Evening Everything has more bars than either group and both colors")
        check(eveningEverything.overflow == 0 && eveningEverything.bars.allSatisfy { (0..<3).contains($0.lane) },
              "Evening catalog fits three readable lanes without overflow")
        demoSelection.set(DemoData.work.id, in: .family, enabled: true)
        check(demoSelection.workIDs == ["real-work"] && demoSelection.familyIDs == ["real-family"],
              "Demo membership changes never modify real selection IDs")
        let restored = try! JSONDecoder().decode(CalendarSelection.self, from: JSONEncoder().encode(demoSelection))
        check(restored.workIDs == ["real-work"] && restored.familyIDs == ["real-family"] && restored.demoEnabled,
              "Persisted demo edits preserve the original separate real memberships")
        demoSelection.demoEnabled = false
        check(demoSelection.calendarIDs(in: .work) == ["real-work"] && demoSelection.calendarIDs(in: .family) == ["real-family"],
              "Turning demo off restores the user's real memberships")
        demoSelection.set(DemoData.personal.id, in: .work, enabled: true)
        check(!demoSelection.workIDs.contains(DemoData.personal.id), "Sample IDs cannot be assigned even with demo off")

        check(EventBarLabel.text(for: "Design review", width: 100, fontSize: 9) == "Design review",
              "Wide bar shows the full event title")
        check(EventBarLabel.text(for: "Design review", width: 36, fontSize: 9) == "Desig…",
              "Medium bar shows a useful prefix and ellipsis")
        check(EventBarLabel.text(for: "Dinner together", width: 18, fontSize: 9) == "DT",
              "Narrow bar falls back to readable initials")
        check(EventBarLabel.text(for: "Reading", width: 12, fontSize: 9) == "RE",
              "Narrow single-word title uses an abbreviation")
        check(EventBarLabel.text(for: "Design review", width: 8, fontSize: 9).isEmpty,
              "Too-short bar remains unlabeled")
        check(EventBarLabel.text(for: "Design review", width: 100, fontSize: 9, hidden: true).isEmpty,
              "Privacy hides a bar label even when it would fit")
        check(EventBarLabel.text(for: "  Kids   bedtime \n", width: 100, fontSize: 9) == "Kids bedtime",
              "Bar labels normalize whitespace onto one line")
        check(EventBarLabel.text(for: "", width: 100, fontSize: 9).isEmpty &&
              EventBarLabel.text(for: "Title", width: .infinity, fontSize: 9).isEmpty &&
              EventBarLabel.text(for: "Title", width: 100, fontSize: 0).isEmpty,
              "Empty titles and invalid label dimensions are safely hidden")
        check(eveningEverything.resolution.group.title == "Everything" && evening.resolution.group.title == "Everything",
              "Manual and Automatic evening headers say Everything")

        let forecast = DemoWeather.forecast(at: day, calendar: calendar)
        let window = ModeSchedule.window(at: date(13, 10), calendar: calendar)
        let columns = WeatherAxis.columns(in: window, forecast: forecast, calendar: calendar)
        check(columns.map(\.date) == [date(13), date(14), date(15), date(16)], "Weather uses the exact four event hours")
        check(columns.map(\.fraction) == [0, 0.25, 0.5, 0.75], "Weather shares the event bar axis fractions")
        let overnightColumns = WeatherAxis.columns(in: ModeSchedule.window(at: date(23, 50), calendar: calendar), forecast: forecast, calendar: calendar)
        check(overnightColumns.map(\.date) == [date(23), midnight, tomorrow(1), tomorrow(2)]
              && overnightColumns.map(\.fraction) == [0, 0.25, 0.5, 0.75],
              "Weather follows all four rolling event hours across local midnight")
        let missing = WeatherAxis.columns(in: window, forecast: nil, calendar: calendar)
        check(missing.map(\.weather) == columns.map(\.weather), "Offline weather is deterministic without network")
        let partial = WeatherForecast(fetchedAt: day, hours: [HourlyWeather(date: date(14), fahrenheit: 62, code: 61, isDay: true)])
        let filled = WeatherAxis.columns(in: window, forecast: partial, calendar: calendar)
        check(filled[1].weather.fahrenheit == 62 && filled[0].weather == missing[0].weather, "Partial forecast fills only missing hours with samples")
        for components in [DateComponents(year: 2026, month: 3, day: 8), DateComponents(year: 2026, month: 11, day: 1)] {
            let dstDay = calendar.date(from: components)!
            let at = ModeSchedule.time(1, minute: 30, on: dstDay, calendar: calendar)
            let dstWindow = ModeSchedule.window(at: at, calendar: calendar)
            let hours = WeatherAxis.columns(in: dstWindow, forecast: DemoWeather.forecast(at: at, calendar: calendar), calendar: calendar)
            check(hours.count == 4 && hours.allSatisfy { $0.date >= dstWindow.start && $0.date < dstWindow.end }, "DST weather remains aligned to absolute event hours")
        }
        let json = Data("{\"hourly\":{\"time\":[0,3600],\"temperature_2m\":[40,41],\"weather_code\":[0,61],\"is_day\":[0,1]}}".utf8)
        let parsed = try! OpenMeteoSource.decode(json, at: day)
        check(parsed.hours[1].date == Date(timeIntervalSince1970: 3600) && parsed.hours[1].symbol == "cloud.rain.fill", "Open-Meteo decoder uses epoch hours and condition codes")
        let sharedTimelineSource = try! String(contentsOfFile: "Shared/TimelineView.swift", encoding: .utf8)
        let weatherRowSource = sharedTimelineSource.components(separatedBy: "struct TimelineWeatherStrip: View")[1]
        check(sharedTimelineSource.contains("TimelineWeatherStrip(window: projection.window")
              && nativeTimelineSource.contains("TimelineWeatherStrip(window: cache.range")
              && weatherRowSource.contains("Image(systemName: column.weather.symbol)")
              && !weatherRowSource.contains("Text(column.weather.conditionText)"),
              "Both shared timeline paths render the forecast SF Symbol instead of a condition word")
        check(weatherRowSource.contains(".renderingMode(.template)")
              && weatherRowSource.contains(".symbolRenderingMode(.monochrome)")
              && weatherRowSource.contains(".foregroundStyle(.primary)")
              && weatherRowSource.contains(".widgetAccentable()")
              && !weatherRowSource.contains(".palette") && !weatherRowSource.contains(".multicolor"),
              "Weather SF Symbols use primary template/monochrome content safe for accented widgets")
        check(weatherRowSource.contains(#"column.weather.conditionText), \(column.weather.temperature) Fahrenheit"#)
              && sharedTimelineSource.contains(#"$0.weather.conditionText), \($0.weather.temperature) Fahrenheit"#),
              "Row and whole-timeline accessibility labels preserve spoken condition plus temperature")
        let dayClear = HourlyWeather(date: date(13), fahrenheit: 54, code: 0, isDay: true)
        let nightClear = HourlyWeather(date: midnight, fahrenheit: 43, code: 0, isDay: false)
        let dayPartly = HourlyWeather(date: date(13), fahrenheit: 54, code: 2, isDay: true)
        let nightPartly = HourlyWeather(date: tomorrow(1), fahrenheit: 42, code: 2, isDay: false)
        check(dayClear.symbol == "sun.max.fill" && nightClear.symbol == "moon.stars.fill",
              "Clear weather resolves to a sun by day and a readable moon glyph at night")
        check(dayPartly.symbol == "cloud.sun.fill" && nightPartly.symbol == "cloud.moon.fill",
              "Partly cloudy weather preserves the day/night SF Symbol variants")
        check(parsed.hours[0].isDay == false && parsed.hours[0].symbol == "moon.stars.fill",
              "Open-Meteo is_day=0 reaches the night symbol path")
        check(overnightColumns.contains { $0.date >= midnight && !$0.weather.isDay && $0.weather.symbol.contains("moon") },
              "Weather columns past midnight retain night glyphs within the rolling window")
        let providerNight = HourlyWeather(date: midnight, fahrenheit: 43, code: 0, isDay: false,
                                         symbolName: "cloud.moon.rain.fill")
        check(providerNight.symbol == "cloud.moon.rain.fill"
              && (try! JSONDecoder().decode(HourlyWeather.self, from: JSONEncoder().encode(providerNight))).symbol == providerNight.symbol,
              "Provider night symbols take priority and survive the forecast cache round trip")
        let blankProviderSymbol = HourlyWeather(date: midnight, fahrenheit: 43, code: 0, isDay: false, symbolName: "")
        check(blankProviderSymbol.symbol == "moon.stars.fill", "Empty provider symbols fall back to the mapped night glyph")
        let conditionSymbols = [(3, "cloud.fill"), (45, "cloud.fog.fill"), (51, "cloud.drizzle.fill"),
                                (61, "cloud.rain.fill"), (71, "cloud.snow.fill"), (95, "cloud.bolt.rain.fill")]
        check(conditionSymbols.allSatisfy { code, symbol in
            HourlyWeather(date: day, fahrenheit: 45, code: code, isDay: false).symbol == symbol
        }, "Cloud, fog, drizzle, rain, snow and storm conditions all keep SF Symbol glyphs")
        let malformed = Data("{\"hourly\":{\"time\":[0],\"temperature_2m\":[],\"weather_code\":[0],\"is_day\":[1]}}".utf8)
        check((try? OpenMeteoSource.decode(malformed, at: day)) == nil, "Malformed weather arrays are rejected safely")
        let overnightSuite = "ModeCalOvernightWeatherTests.\(UUID().uuidString)"
        let overnightDefaults = UserDefaults(suiteName: overnightSuite)!
        defer { overnightDefaults.removePersistentDomain(forName: overnightSuite) }
        // Exercise the supported legacy-cache decoder with a day-truncated cache.
        overnightDefaults.set(try! JSONEncoder().encode(truncatedForecast), forKey: "weather.forecast.v1")
        let overnightRepository = WeatherRepository(suiteName: overnightSuite,
            source: FixtureWeatherSource(forecast: overnightForecast))
        let incompleteCache = await overnightRepository.available(at: date(23, 30), now: date(23, 30))
        check(incompleteCache.origin == .sample,
              "The repository rejects a cached last-hour forecast missing next-day hours")
        let liveOvernight = await overnightRepository.refresh(at: date(23, 30), now: date(23, 30))
        check(liveOvernight.origin == .live && liveOvernight.provider == .openMeteo,
              "The repository fetches and accepts a complete cross-midnight forecast")
        let cachedOvernight = await overnightRepository.available(at: midnight, now: midnight)
        check(cachedOvernight.origin == .cached
              && WeatherAxis.columns(in: ModeSchedule.window(at: midnight, calendar: calendar),
                                     forecast: cachedOvernight.forecast, calendar: calendar)[1].weather.fahrenheit == 63,
              "At midnight the repository retains fetched next-day temperatures in its shared cache")
        let suite = "ModeCalTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let repository = WeatherRepository(suiteName: suite, source: DemoWeatherSource())
        let initial = await repository.available(at: day)
        check(initial.origin == .sample, "Empty cache supplies deterministic sample weather")
        let fetched = await repository.refresh(at: .now)
        let cached = await repository.available(at: .now)
        check(fetched.origin == .live && cached.origin == .cached, "Successful injected source persists forecast in shared cache")
        let throttled = await repository.refresh(at: .now)
        check(throttled.origin == .cached, "Repeated refresh is budgeted to the cache")
        let expired = await repository.available(at: Date.now.addingTimeInterval(25 * 3600))
        check(expired.origin == .sample, "Expired weather falls back to deterministic samples")
        let failing = FailingWeatherSource()
        let cachedFailure = WeatherRepository(suiteName: suite, source: failing)
        let afterFailure = await cachedFailure.refresh(at: Date.now.addingTimeInterval(31 * 60))
        check(afterFailure.origin == .cached, "Failed fetch preserves a usable successful cache")
        let emptySuite = "ModeCalTests.\(UUID().uuidString)"
        let emptyDefaults = UserDefaults(suiteName: emptySuite)!
        defer { emptyDefaults.removePersistentDomain(forName: emptySuite) }
        let emptyFailure = FailingWeatherSource()
        let offline = WeatherRepository(suiteName: emptySuite, source: emptyFailure)
        let fallback = await offline.refresh(at: .now)
        check(fallback.origin == .sample && !fallback.forecast.hours.isEmpty, "Failed fetch without cache supplies sample weather")
        _ = await offline.refresh(at: .now)
        let attempts = await emptyFailure.attempts
        check(attempts == 1, "Failed network attempts are also throttled")
        let now = date(14)
        let nyc = WeatherLocation(latitude: 40.71, longitude: -74.01, name: "New York, NY", updatedAt: now)
        let providence = WeatherLocation(latitude: 41.82, longitude: -71.41, name: "Providence, RI", updatedAt: now)
        let boston = WeatherLocation.boston
        let watchWins = WeatherLocationResolver.resolve(watch: nyc, phone: providence, fallback: boston, now: now)
        check(watchWins.source == .watch && watchWins.location.name == "New York, NY",
              "Watch location wins over phone location and the default")
        let phoneWins = WeatherLocationResolver.resolve(watch: nil, phone: providence, fallback: boston, now: now)
        check(phoneWins.source == .phone && phoneWins.location.name == "Providence, RI",
              "Phone location wins when the Watch has no fix")
        let staleWatchFix = WeatherLocation(latitude: 40.71, longitude: -74.01, name: "New York, NY",
                                            updatedAt: now.addingTimeInterval(-25 * 3600))
        let freshPhone = WeatherLocationResolver.resolve(watch: staleWatchFix, phone: providence, fallback: boston, now: now)
        check(freshPhone.source == .phone && freshPhone.location.name == "Providence, RI",
              "A stale Watch fix is unavailable, so a current phone fix is used")
        let fallbackOnly = WeatherLocationResolver.resolve(watch: nil, phone: nil, fallback: boston, now: now)
        check(fallbackOnly.source == .fallback && fallbackOnly.location == boston,
              "The user default is used when neither device has a location")
        let staleBoth = WeatherLocationResolver.resolve(watch: staleWatchFix,
            phone: WeatherLocation(latitude: 41.82, longitude: -71.41, name: "Providence, RI",
                                   updatedAt: now.addingTimeInterval(-25 * 3600)),
            fallback: boston, now: now)
        check(staleBoth.source == .fallback && staleBoth.location.name == "Boston, MA",
              "Stale Watch and phone fixes fall back to the default setting")
        let customDefault = WeatherLocation(latitude: 34.05, longitude: -118.24, name: "Los Angeles, CA", updatedAt: now)
        let custom = WeatherLocationResolver.resolve(watch: nil, phone: nil, fallback: customDefault, now: now)
        check(custom.source == .fallback && custom.location.name == "Los Angeles, CA",
              "A user-edited default is used when no device location is available")
        let invalid = WeatherLocation(latitude: 999, longitude: 0, name: "Invalid", updatedAt: now)
        let repaired = WeatherLocationResolver.resolve(watch: invalid, phone: invalid, fallback: invalid, now: now)
        check(repaired.source == .fallback && repaired.location == WeatherLocation.boston,
              "An invalid default is replaced by the Boston prefills")
        let url = OpenMeteoSource.url(for: nyc).absoluteString
        check(url.contains("latitude=40.71") && url.contains("longitude=-74.01"),
              "Open-Meteo requests use the resolved coordinates")
        let locationSuite = "ModeCalLocationTests.\(UUID().uuidString)"
        let locationDefaults = UserDefaults(suiteName: locationSuite)!
        defer { locationDefaults.removePersistentDomain(forName: locationSuite) }
        check(SharedSettings.loadDefaultLocation(defaults: locationDefaults) == WeatherLocation.boston,
              "A missing default location setting is prefilled as Boston, MA")
        check(SharedSettings.applyDefaultLocation(customDefault, defaults: locationDefaults),
              "A new default location is saved to the App Group")
        check(SharedSettings.loadDefaultLocation(defaults: locationDefaults) == customDefault,
              "The edited default location survives a reload")
        check(SharedSettings.applyWatchLocation(nyc, defaults: locationDefaults), "A Watch fix is stored")
        check(SharedSettings.applyPhoneLocation(providence, defaults: locationDefaults), "A phone fix is stored")
        let resolved = WeatherLocationResolver.resolve(
            watch: SharedSettings.loadWatchLocation(defaults: locationDefaults),
            phone: SharedSettings.loadPhoneLocation(defaults: locationDefaults),
            fallback: SharedSettings.loadDefaultLocation(defaults: locationDefaults), now: now)
        check(resolved.source == .watch && resolved.location.name == "New York, NY",
              "Persisted locations resolve Watch first, then phone, then the default")
        let recorder = RecordingWeatherSource()
        let located = WeatherRepository(suiteName: locationSuite, source: recorder)
        let live = await located.refresh(at: now, now: now)
        check(live.origin == .live && live.place.source == .watch && live.place.location.name == "New York, NY",
              "The weather repository asks the provider for the resolved Watch coordinates")
        let recorded = await recorder.locations
        check(recorded.count == 1 && recorded[0].name == "New York, NY",
              "The swappable weather source receives the resolved location")
        check(WeatherKitAvailability.wmoCode(conditionName: "clear") == 0
              && WeatherKitAvailability.wmoCode(conditionName: "rain") == 61
              && WeatherKitAvailability.wmoCode(conditionName: "thunderstorms") == 95
              && WeatherKitAvailability.wmoCode(conditionName: "foggy") == 45,
              "WeatherKit conditions map onto the existing symbol codes")
        let midHour = calendar.date(from: DateComponents(year: 2026, month: 11, day: 23, hour: 14, minute: 37))!
        check(WeatherKitAvailability.hourStart(midHour, calendar: calendar)
              == calendar.date(from: DateComponents(year: 2026, month: 11, day: 23, hour: 14))!,
              "WeatherKit hours are snapped to the start of the hour so they cover the timeline")
        let unauthorized = NSError(domain: "WeatherKit", code: 401,
                                   userInfo: [NSLocalizedDescriptionKey: "Request not authorized"])
        check(WeatherKitAvailability.shouldFallback(toOpenMeteo: unauthorized),
              "A WeatherKit 401 falls back to Open-Meteo until the capability is live")
        check(!WeatherKitAvailability.shouldFallback(toOpenMeteo: URLError(.notConnectedToInternet)),
              "A generic network error uses the cache instead of switching providers")
        let fallbackSuite = "group.com.mikeyacobian.modecal.codex.tests.weatherkit-fallback.\(UUID().uuidString)"
        let fallbackDefaults = UserDefaults(suiteName: fallbackSuite)!
        fallbackDefaults.removePersistentDomain(forName: fallbackSuite)
        defer { fallbackDefaults.removePersistentDomain(forName: fallbackSuite) }
        check(SharedSettings.applyWatchLocation(nyc, defaults: fallbackDefaults), "Fallback test stores a Watch fix")
        let fallbackSource = FallbackWeatherSource(primary: AuthorizedFailingSource(), fallback: RecordingWeatherSource(provider: .openMeteo))
        let fallbackRepository = WeatherRepository(suiteName: fallbackSuite, source: fallbackSource)
        let fallbackResult = await fallbackRepository.refresh(at: now, now: now)
        check(fallbackResult.origin == .live && fallbackResult.provider == .openMeteo
              && fallbackResult.place.location.name == "New York, NY",
              "The repository keeps Open-Meteo as a fallback when WeatherKit is not authorized")
        let kitSuite = "group.com.mikeyacobian.modecal.codex.tests.weatherkit-live.\(UUID().uuidString)"
        let kitDefaults = UserDefaults(suiteName: kitSuite)!
        kitDefaults.removePersistentDomain(forName: kitSuite)
        defer { kitDefaults.removePersistentDomain(forName: kitSuite) }
        check(SharedSettings.applyWatchLocation(nyc, defaults: kitDefaults), "WeatherKit cache test stores a Watch fix")
        let kitSource = RecordingWeatherSource(provider: .weatherKit)
        let kitRepository = WeatherRepository(suiteName: kitSuite, source: kitSource)
        let kitLive = await kitRepository.refresh(at: now, now: now)
        check(kitLive.origin == .live && kitLive.provider == .weatherKit,
              "A successful WeatherKit-style source is recorded as Apple Weather")
        let kitCached = await kitRepository.available(at: now, now: now.addingTimeInterval(60))
        check(kitCached.origin == .cached && kitCached.provider == .weatherKit,
              "A cached Apple Weather forecast keeps its provider")
        let symbolHour = HourlyWeather(date: now, fahrenheit: 41, code: 3, isDay: true, symbolName: "cloud.sun.fill")
        check(symbolHour.symbol == "cloud.sun.fill",
              "WeatherKit symbol names are preferred over the mapped condition code")


        // Agenda: landing event, day grouping, and overlap ordering.
        let agendaNow = date(14, 5)
        let agendaEvents = DemoData.events(on: day, calendar: calendar)
        let workSettings = DisplaySettings(group: .work)
        let workAgenda = Agenda.events(at: agendaNow, in: agendaEvents, settings: workSettings, calendar: calendar)
        let workLanding = Agenda.landing(in: workAgenda, at: agendaNow)
        check(workLanding?.title == "Design review", "Work-mode landing is the earliest event happening now")
        let overlapTitles = workAgenda.prefix(3).map(\.title)
        check(overlapTitles == ["Design review", "Sprint planning"] || overlapTitles.starts(with: ["Design review", "Sprint planning"]),
              "Overlapping work events are adjacent and ordered by start")
        check(workAgenda.contains { $0.title == "Sprint planning" } && !workAgenda.contains { $0.title == "School pickup" },
              "Work-mode agenda hides Family events and keeps the overlapping work event")
        let everythingAgenda = Agenda.events(at: agendaNow, in: agendaEvents,
                                             settings: DisplaySettings(group: .everything), calendar: calendar)
        let everythingTitles = everythingAgenda.prefix(3).map(\.title)
        check(everythingTitles == ["Design review", "Sprint planning", "School pickup"],
              "Overlapping events stay adjacent when every calendar is visible")
        check(Agenda.landing(in: everythingAgenda, at: agendaNow)?.title == "Design review",
              "When several events overlap now, land on the earliest-starting one")
        let later = Agenda.landing(at: date(22, 50), in: agendaEvents,
                                   settings: DisplaySettings(group: .everything), calendar: calendar)
        check(later?.title == "School holiday" || later?.isAllDay == true,
              "After the last timed event, landing moves to the next upcoming event")
        // If nothing is happening at 12:45, the next event is Design review at 13:00 (work) / still Design review in everything after lunch.
        let nextUp = Agenda.landing(at: date(12, 45), in: agendaEvents, settings: workSettings, calendar: calendar)
        check(nextUp?.title == "Design review", "When nothing is happening now, landing is the next upcoming event")
        let ended = Agenda.events(at: date(14, 5), in: agendaEvents, settings: workSettings, calendar: calendar)
        check(!ended.contains { $0.title == "Roadmap review" }, "Ended events are omitted from the agenda")
        var english = calendar
        english.locale = Locale(identifier: "en_US_POSIX")
        let grouped = Agenda.sections(at: agendaNow, in: everythingAgenda, calendar: english)
        check(grouped.first?.title == "Today" && grouped.contains { $0.title == "Tomorrow" },
              "Agenda sections use Today and Tomorrow headings")
        let wednesday = calendar.date(byAdding: .day, value: 2, to: day)!
        check(Agenda.dayTitle(for: wednesday, now: agendaNow, calendar: english) == "Wed Nov 25",
              "Later days use an abbreviated weekday month day heading")
        check(grouped.contains { $0.title == "Wed Nov 25" && $0.events.contains { $0.title == "Board prep" } },
              "Wednesday events are grouped under Wed Nov 25")
        let yesterdayStart = calendar.date(byAdding: .day, value: -1, to: day)!
        let spill = CalendarEvent(id: "spill", title: "Overnight travel",
                                  start: ModeSchedule.time(20, on: yesterdayStart, calendar: calendar),
                                  end: date(10), set: .work, calendarID: DemoData.work.id)
        let spillSections = Agenda.sections(at: date(8), in: [spill], calendar: calendar)
        check(spillSections.count == 1 && spillSections[0].title == "Today" && spillSections[0].events[0].id == "spill",
              "An event that started yesterday still appears under Today")
        let holiday = agendaEvents.first { $0.title == "School holiday" }!
        check(Agenda.timeRangeText(for: holiday, calendar: calendar) == "All day", "All-day events use an All day label")
        let tooFar = CalendarEvent(id: "far", title: "Next month",
                                   start: calendar.date(byAdding: .day, value: Agenda.horizonDays + 1, to: day)!,
                                   end: calendar.date(byAdding: .day, value: Agenda.horizonDays + 2, to: day)!,
                                   set: .work, calendarID: DemoData.work.id)
        check(!Agenda.events(at: date(9), in: agendaEvents + [tooFar], settings: workSettings, calendar: calendar)
                .contains { $0.id == "far" },
              "Events past the agenda horizon are omitted")
        let link = AgendaLink.url(at: agendaNow, events: agendaEvents, settings: DisplaySettings(group: .everything), calendar: calendar)
        check(link.host == "agenda" && AgendaLink.eventID(from: link) == "modecal.demo.event.design",
              "Widget deep link lands on the current event")
        check(AgendaLink.isAgenda(URL(string: "modecal://today")!) && AgendaLink.eventID(from: URL(string: "modecal://today")!) == nil,
              "Legacy today links still open the agenda")

        // R24C: fallback is the union of existing mode memberships, with no label row.
        var routed = CalendarSelection(workIDs: ["r24c-work", "r24c-shared"],
            familyIDs: ["r24c-family", "r24c-shared"], everythingIDs: ["r24c-extra"])
        routed.defaultRouting = true
        let routedIDs: Set<String> = ["r24c-work", "r24c-family", "r24c-shared", "r24c-extra"]
        let routedEvents = (routedIDs.union(["r24c-unassigned"])).sorted().map { id in
            CalendarEvent(id: id, title: id, start: date(13), end: date(14), set: .work, calendarID: id)
        }
        // R25: resolve membership once for every calendar presentation. Deliberately
        // conflicting legacy display/Focus inputs must not displace runtime routing.
        func checkCalendarAgreement(_ selection: CalendarSelection, expected: Set<String>, context: String) {
            let staleSettings = DisplaySettings(group: .family, focusPreview: .home)
            let resolution = CalendarResolution.resolve(at: date(13), widget: .everything,
                settings: staleSettings, focus: .work, selection: selection, calendar: calendar)
            let timeline = TimelineProjection(date: date(13), events: routedEvents, calendar: calendar,
                widget: .everything, settings: staleSettings, focus: .work, selection: selection)
            let agenda = Agenda.events(at: date(13), in: routedEvents, widget: .everything,
                settings: staleSettings, focus: .work, selection: selection, calendar: calendar)
            check(resolution.calendarIDs == expected && timeline.calendarIDs == expected,
                  "\(context): timeline and shared resolver use the exact same calendar IDs")
            check(Set(timeline.visibleEvents.map(\.id)) == expected && Set(agenda.map(\.id)) == expected,
                  "\(context): timeline and vertical agenda show identical event IDs over their overlapping horizon")
            let landing = Agenda.landing(at: date(13), in: routedEvents, widget: .everything,
                settings: staleSettings, focus: .work, selection: selection, calendar: calendar)
            let link = AgendaLink.url(at: date(13), events: routedEvents, widget: .everything,
                settings: staleSettings, focus: .work, selection: selection, calendar: calendar)
            check(landing?.id == agenda.first?.id && AgendaLink.eventID(from: link) == landing?.id,
                  "\(context): landing and widget deep link target the same filtered agenda")
            check(Set(routedEvents.filter(resolution.includes).map(\.id)) == expected
                  && !resolution.calendarIDs.contains("r24c-unassigned"),
                  "\(context): event detail eligibility uses the same set and excludes unassigned calendars")
        }
        let unknownFocus = try! JSONDecoder().decode(FocusCalendarSet.self, from: Data("{\"mode\":\"unknown-focus\"}".utf8))
        let fallbackCases: [(String, FocusCalendarSet?)] = [
            ("No Focus", nil), ("Sleep", FocusCalendarSet(calendars: [], label: "Sleep")),
            ("Unknown Focus", unknownFocus)
        ]
        for (context, filter) in fallbackCases {
            routed.appliedFocus = filter
            checkCalendarAgreement(routed, expected: routedIDs, context: "\(context) union fallback")
            let projected = TimelineProjection(date: date(13), events: routedEvents, calendar: calendar,
                settings: DisplaySettings(group: .work), focus: .work, selection: routed)
            check(Set(projected.visibleEvents.map(\.id)) == routedIDs && routed.unionCalendarIDs == routedIDs,
                  "\(context) fallback is the union across every existing mode, including overlapping memberships")
            check(projected.displayName.isEmpty && routed.activeLabel.isEmpty,
                  "\(context) union fallback has no mode label")
            check(!projected.visibleEvents.contains { $0.id == "r24c-unassigned" },
                  "\(context) never displays a calendar selected in no mode")
        }
        for mode in [CalendarGroup.work, .family, .everything] {
            routed.appliedFocus = FocusCalendarSet(mode: mode)
            let projected = TimelineProjection(date: date(13), events: routedEvents, calendar: calendar, selection: routed)
            let expected = routed.membershipIDs(in: mode)
            checkCalendarAgreement(routed, expected: expected, context: "Focus-selected \(mode.title)")
            check(Set(projected.visibleEvents.map(\.id)) == expected && projected.displayName == mode.title,
                  "Focus-selected \(mode.title) shows only its existing calendars and its mode name")
            check(Set(Agenda.events(at: date(9), in: routedEvents, selection: routed, calendar: calendar).map(\.id)) == expected,
                  "Agenda and widget agree on \(mode.title) Focus membership")
        }
        routed.workIDs = []
        routed.appliedFocus = FocusCalendarSet(mode: .work)
        checkCalendarAgreement(routed, expected: [], context: "Empty Work membership")
        check(Agenda.events(at: date(9), in: routedEvents, selection: routed, calendar: calendar).isEmpty,
              "An active empty mode stays empty rather than showing the union")
        routed.workIDs = ["r24c-work", "r24c-shared"]
        routed.appliedFocus = nil
        let appDefaults = UserDefaults(suiteName: SharedSettings.appGroup)!
        let oldSelectionData = appDefaults.data(forKey: "calendarSelection.v1")
        let savedFilter = SharedSettings.focusPayload
        let savedOverride = SharedSettings.watchOverride
        let savedMigrationMarker = appDefaults.object(forKey: "legacyFilterMembershipMigrated.v1")
        let incomingFilters: [FocusCalendarSet?] = [FocusCalendarSet(mode: .family), nil]
        for incoming in incomingFilters {
            let oldMapping = CalendarSelection(workIDs: ["preexisting-work"], demoEnabled: true)
            appDefaults.set(try! JSONEncoder().encode(oldMapping), forKey: "calendarSelection.v1")
            appDefaults.removeObject(forKey: "legacyFilterMembershipMigrated.v1")
            SharedSettings.focusPayload = FocusSyncPayload(selection: FocusCalendarSet(calendars: [
                CalendarDescriptor(id: "legacy-before-activation", title: "Saved calendar", source: "Account")
            ], label: "Work"), updatedAt: day)
            let accepted = SharedSettings.applyFocusPayload(FocusSyncPayload(selection: incoming, updatedAt: day.addingTimeInterval(1)))
            let persisted = try! JSONDecoder().decode(CalendarSelection.self, from: appDefaults.data(forKey: "calendarSelection.v1")!)
            check(accepted && persisted.workIDs == ["preexisting-work", "legacy-before-activation"] && persisted.demoEnabled,
                  "A new \(incoming == nil ? "Focus clear" : "mode activation") preserves the old calendar-list filter before first runtime load, even with saved demo-on preferences")
        }
        SharedSettings.save(routed)
        let fresh = FocusSyncPayload(selection: FocusCalendarSet(mode: .work), updatedAt: .distantFuture)
        SharedSettings.focusPayload = nil
        SharedSettings.watchOverride = nil
        check(SharedSettings.applyFocusPayload(fresh), "Watch accepts a newer mode filter payload")
        check(!SharedSettings.applyFocusPayload(FocusSyncPayload(selection: nil, updatedAt: day)), "Watch rejects stale filter clears")
        check(SharedSettings.runtimeSelection().appliedFocus?.mode == .work,
              "Widget/store resolves the synced Focus mode")
        for mode in [CalendarGroup.automatic, .work, .family, .everything] {
            SharedSettings.watchOverride = mode
            checkCalendarAgreement(SharedSettings.runtimeSelection(), expected: routed.membershipIDs(in: mode),
                                   context: "Manual Watch \(mode == .automatic ? "All" : mode.title) override")
        }
        SharedSettings.watchOverride = .family
        let overridden = SharedSettings.runtimeSelection()
        check(overridden.activeLabel == "Family" && overridden.calendarIDs(in: .automatic) == routed.membershipIDs(in: .family),
              "Watch mode override uses only that mode and its name")
        SharedSettings.watchOverride = .automatic
        let allOverride = SharedSettings.runtimeSelection()
        check(allOverride.activeLabel.isEmpty && allOverride.calendarIDs(in: .automatic) == routedIDs
              && !allOverride.contains("r24c-unassigned", in: .automatic),
              "Watch All override uses the union without a mode label or unassigned calendars")
        check(!SharedSettings.applyFocusPayload(fresh)
              && SharedSettings.watchOverride == .automatic,
              "An identical Focus payload replay preserves the temporary Watch override")
        check(SharedSettings.applyFocusPayload(FocusSyncPayload(selection: fresh.selection, updatedAt: fresh.updatedAt.addingTimeInterval(1)))
              && SharedSettings.watchOverride == nil,
              "A new Focus activation selecting the same mode clears the temporary Watch override")
        SharedSettings.watchOverride = .automatic
        check(SharedSettings.applyFocusPayload(FocusSyncPayload(selection: FocusCalendarSet(mode: .family), updatedAt: fresh.updatedAt.addingTimeInterval(2)))
              && SharedSettings.watchOverride == nil && SharedSettings.runtimeSelection().activeLabel == "Family",
              "Changing Focus mode clears the Watch override and restores the new mode")
        SharedSettings.watchOverride = .work
        check(SharedSettings.applyFocusPayload(FocusSyncPayload(selection: nil, updatedAt: fresh.updatedAt.addingTimeInterval(3)))
              && SharedSettings.watchOverride == nil,
              "A Focus clear also clears the temporary Watch override")
        let clearedRuntime = SharedSettings.runtimeSelection()
        check(clearedRuntime.appliedFocus == nil && clearedRuntime.activeLabel.isEmpty
              && clearedRuntime.calendarIDs(in: .automatic) == routedIDs,
              "Sleep/no-filter clear restores the usable unlabeled union in widget/store")
        SharedSettings.focusPayload = savedFilter
        SharedSettings.watchOverride = savedOverride
        appDefaults.set(try! JSONEncoder().encode(CalendarSelection(demoEnabled: true)), forKey: "calendarSelection.v1")
        check(!SharedSettings.runtimeSelection(arguments: []).demoEnabled, "Normal host launch uses real calendars even after saved demo-on state")
        if let oldSelectionData { appDefaults.set(oldSelectionData, forKey: "calendarSelection.v1") }
        else { appDefaults.removeObject(forKey: "calendarSelection.v1") }
        if let savedMigrationMarker { appDefaults.set(savedMigrationMarker, forKey: "legacyFilterMembershipMigrated.v1") }
        else { appDefaults.removeObject(forKey: "legacyFilterMembershipMigrated.v1") }
        check(!DemoLaunchPolicy.enabled(arguments: [], debugSimulator: true), "Missing debug argument disables fixture path")
        check(DemoLaunchPolicy.enabled(arguments: ["--demo-data"], debugSimulator: true), "Simulator debug argument enables fixture path")
        check(!DemoLaunchPolicy.enabled(arguments: ["--demo-data"], debugSimulator: false), "Shipping/physical-device launches cannot enable fixtures")
        let watchUI = try! String(contentsOfFile: "ModeCal/ContentView.swift", encoding: .utf8)
        let phoneUI = try! String(contentsOfFile: "ModeCalPhone/ModeCalPhoneApp.swift", encoding: .utf8)
        check(!watchUI.contains("Toggle(\"Demo data\"") && !phoneUI.contains("Toggle(\"Demo data\""), "Both production settings sources have no demo switch")
        check(!phoneUI.contains("modes-demo-toggle") && !phoneUI.contains("sample calendars"), "Old demo switch identifier and helper copy are gone")
        let intentUI = try! String(contentsOfFile: "Shared/CalendarIntents.swift", encoding: .utf8)
        check(intentUI.contains("@Parameter(title: \"Mode\") var mode: ModeEntity?")
              && !intentUI.contains("@Parameter(title: \"Calendars\")") && !intentUI.contains("@Parameter(title: \"Display name\")"),
              "Focus filter exposes one existing ModeCal mode rather than calendars or a custom label")
        check(intentUI.contains("catch SetFocusFilterIntentError.missingParameterValue {\n            await PhoneFocusSync.shared.reconcile(nil)"),
              "A legacy Focus filter missing the new Mode parameter clears to union fallback")
        check(watchUI.contains("CalendarResolution.resolve(") && watchUI.contains(".includes($0)"),
              "Event detail deep links cannot reveal a calendar outside the active mode or union")
        check(phoneUI.contains("PhoneModesView") && phoneUI.contains("ForEach([CalendarGroup.work, .family, .everything])")
              && !phoneUI.contains("default-calendar-picker"),
              "Phone retains the existing per-mode calendar editors")
        check(!watchUI.contains("Toggle(\"Demo") && !watchUI.contains("Picker(\"Simulate Focus"), "Watch settings expose no demo or predefined Focus picker")
        let widgetUI = try! String(contentsOfFile: "ModeCalWidget/ModeCalWidget.swift", encoding: .utf8)
        check(![watchUI, phoneUI, appTimelineSource, intentUI, widgetUI].joined().contains("No Focus"),
              "App, widget and Focus configuration have no user-visible No Focus copy")
        check(appTimelineSource.contains("if !projection.displayName.isEmpty")
              && watchUI.contains("beginSelector")
              && appTimelineSource.contains("ModeHoldSurface(completed: openModes)")
              && nativeTimelineSource.contains("LongPressGesture(minimumDuration: ModeHoldPolicy.minimumDuration")
              && nativeTimelineSource.contains(".simultaneousGesture(")
              && watchUI.contains("rowAction(.automatic, $0)")
              && watchUI.contains("ForEach(CalendarGroup.modes)"),
              "Sleep/no-filter keeps the long-press mode-or-All picker while the empty mode name takes no header row")
        let mainAgendaSource = appTimelineSource.components(separatedBy: "struct NativeScrollingTimeline: View")[0]
        check(!mainAgendaSource.contains("Mode / All")
              && !mainAgendaSource.contains("NavigationLink(\"Mode\"")
              && !mainAgendaSource.contains("NavigationLink(\"Timeline\""),
              "The main agenda has no Mode or Timeline text buttons")
        check(!watchUI.contains("timelinePage") && !watchUI.contains("overview(at:")
              && !watchUI.contains("--open-timeline") && !watchUI.contains("case .timeline:")
              && !appTimelineSource.contains("case timeline"),
              "The leftover Timeline screen, route and launch argument are deleted")
        check(watchUI.contains("NavigationStack(path: $path)")
              && watchUI.contains("case .modePicker:") && watchUI.contains("case .picker(let group):")
              && watchUI.contains("CalendarPickerView(controller: controller, group: group)")
              && !watchUI.contains("navigationBarBackButtonHidden(true)"),
              "Mode selection and calendar editing remain native destinations with native back navigation")

        var dotSelection = CalendarSelection(workIDs: ["one", "missing"], familyIDs: ["two"],
                                             everythingIDs: ["one", "three"])
        let dotCatalog = [
            CalendarDescriptor(id: "one", title: "One", source: "Test", color: CalendarColor(red: 0.9, green: 0.2, blue: 0.1)),
            CalendarDescriptor(id: "two", title: "Two", source: "Test", color: CalendarColor(red: 0.1, green: 0.8, blue: 0.3)),
            CalendarDescriptor(id: "three", title: "Three", source: "Test", color: CalendarColor(red: 0.2, green: 0.3, blue: 0.9)),
            CalendarDescriptor(id: "excluded", title: "Excluded", source: "Test")]
        for (group, expected) in [(CalendarGroup.work, ["one"]), (.family, ["two"]),
                                  (.everything, ["one", "three"]), (.automatic, ["one", "two", "three"])] {
            let dots = dotSelection.memberCalendars(in: group, available: dotCatalog)
            check(dots.map(\.id) == expected, "\(group) dots contain exactly available membership calendars, union deduplicated")
            check(dots.allSatisfy { dot in dotCatalog.first { $0.id == dot.id }?.color == dot.color },
                  "\(group) dots preserve the exact descriptor/EKCalendar colors")
        }
        dotSelection.defaultRouting = true
        dotSelection.appliedFocus = FocusCalendarSet(mode: .family)
        check(dotSelection.memberCalendars(in: .work, available: dotCatalog).map(\.id) == ["one"],
              "Focus routing does not change which calendars the Work membership dots show")
        dotSelection.set("three", in: .work, enabled: true, available: dotCatalog)
        check(dotSelection.memberCalendars(in: .work, available: dotCatalog).map(\.id) == ["one", "three"],
              "Existing selection edits immediately update the dots without a second store")
        let dotSource = watchUI.components(separatedBy: "private struct ModeCalendarDots: View").last!
            .components(separatedBy: "/// A simultaneous hold").first!
        check(dotSource.contains("Circle()") && dotSource.contains("calendar.color.red")
              && dotSource.contains(".adaptive(minimum: 8, maximum: 8)") && !dotSource.contains("Text("),
              "Dot rows contain only real calendar-color circles, wrap, and render no title text")

        check(WatchNotes.sanitize(WatchNotes.kanbanFixture) == "Kanban Board: example.atlassian.net/…\nBug Board: example.atlassian.net/…", "Exact Google Calendar Kanban/Bug fixture is readable on Watch")
        check(WatchNotes.sanitize("<p>Hello <b>team</b></p><p>Next<br/>line</p>") == "Hello team\nNext\nline", "Paragraphs and breaks become newlines and remaining tags disappear")
        check(WatchNotes.sanitize("&amp; &lt; &gt; &quot; &apos; &nbsp; &#169; &#x1F44D; &ndash; &hellip;") == "& < > \" ' © 👍 – …", "Named, decimal and hexadecimal HTML entities decode")
        check(WatchNotes.sanitize("<a href=\"https://example.com/long/path\">Board</a>") == "Board", "Anchors preserve human link text")
        check(WatchNotes.shortenedURL("https://example.atlassian.net/jira/software/c/projects/DATA/boards/570") == "example.atlassian.net/…", "Long URL text uses domain plus one ellipsis")
        check(WatchNotes.sanitize("https://a.test/x") == "https://a.test/x", "Short URLs stay readable")
        check(WatchNotes.sanitize("Agenda\n\n  Discuss  metrics  \n\nNext") == "Agenda\nDiscuss metrics\nNext", "Empty lines and repeated spaces collapse")
        check(WatchNotes.sanitize("Plan\nJoin Zoom Meeting\nhttps://us02web.zoom.us/j/12345678901234567890123456789012345\nMeeting ID: 123\nPasscode: secret\nJoin with Google Meet\nhttps://meet.google.com/abc-defg-hij\nReview") == "Plan\nReview", "Noisy Zoom/Meet boilerplate drops while useful notes remain")
        check(WatchNotes.sanitize("Discuss Zoom integration") == "Discuss Zoom integration", "Meaningful conference-related prose is retained")
        check(WatchNotes.sanitize("<script>bad()</script><style>.hidden{}</style>Safe") == "Safe", "Script/style content is removed")
        check(WatchNotes.sanitize(String(repeating: "x", count: 900)).count == WatchNotes.characterLimit, "Long notes have a 600-character Watch cap")
        check(WatchNotes.sanitize(String(repeating: "🙂", count: 900)).hasSuffix("…"), "Truncation handles composed characters and adds one ellipsis")
        check(WatchNotes.sanitize("short", limit: 0).isEmpty && WatchNotes.sanitize("ab", limit: 1) == "…", "Tiny note caps are safe")

        for width in [187.0, 211.0] {
            let available = StickyDayLayout.availableWidth(width)
            check(StickyDayLayout.leading + available <= width - StickyDayLayout.clockWidth,
                  "Pinned date frame cannot intersect the reserved clock region at \(width)pt")
            check(StickyDayLayout.text(day: day, screenWidth: width, longWidth: available + 1, calendar: english) == "Mon 23",
                  "Date switches to short form when long text collides at \(width)pt")
            check(StickyDayLayout.text(day: day, screenWidth: width, longWidth: available, calendar: english) == "Mon Nov 23",
                  "Long date stays when it fits at \(width)pt")
        }
        check(StickyDayLayout.textTop(187) == 13 && StickyDayLayout.textTop(211) == 19, "42mm and 49mm use their native clock's own vertical strip")
        check(!appTimelineSource.contains("Swipe to browse") && !appTimelineSource.contains("accessibilityHint("), "Watch timeline has no visible or accessibility gesture hints")
        check(nativeTimelineSource.contains("Button(\"Now\")") && nativeTimelineSource.contains("browsing.returnToNow()")
              && nativeTimelineSource.contains(".disabled(browsing.isFollowingNow)"),
              "Now remains the functional return-to-live control and disables while following live time")
        check(appTimelineSource.contains("NativeScrollingTimeline(") && !watchUI.contains("timelinePage"),
              "The main agenda retains its native scrolling chart after deleting the leftover Timeline page")
        check(!widgetUI.contains("ScrollView(.horizontal") && !widgetUI.contains("NativeScrollingTimeline("),
              "The rectangular widget remains a static now-window renderer")
        check(![watchUI, phoneUI].joined().contains("Settings → Focus → choose") && !phoneUI.contains("Choose the default calendars"), "Watch and phone instructional setup copy is removed")
        check(grouped.map(\.day) == grouped.map(\.day).sorted(), "Pinned sections replace in chronological day order")
        let agendaUI = try! String(contentsOfFile: "ModeCal/AgendaView.swift", encoding: .utf8)
        check(agendaUI.contains("pinnedViews: [.sectionHeaders]") && agendaUI.contains("scrollEdgeEffectHidden") && agendaUI.contains("ClockReservedMask().fill(Color.white"), "Native sticky sections hide the system scroll-edge effect")
        check(!agendaUI.contains(".material") && agendaUI.contains(".background(Color.black)"), "Pinned strip has solid black background with no material")
        check(![watchUI, phoneUI, agendaUI].joined().contains("navigationTitle(\"ModeCal\"") && !agendaUI.contains("navigationTitle(\"Event\""), "Branding and page titles are removed")

        // Audit High #1: iPhone foreground must not mint a fresh nil Focus payload and wipe Watch override.
        do {
            let nilPayload = FocusSyncPayload(selection: nil, updatedAt: day)
            let workPayload = FocusSyncPayload(selection: FocusCalendarSet(mode: .work), updatedAt: day)
            check(FocusSyncPayload.shouldApplyReconciliation(current: nil, incoming: nil),
                  "Initial nil Focus reconciliation establishes a baseline payload")
            check(!FocusSyncPayload.shouldApplyReconciliation(current: nilPayload, incoming: nil),
                  "Repeated nil Focus reconciliation does not re-mint payload or wipe Watch override")
            check(!FocusSyncPayload.shouldApplyReconciliation(current: workPayload, incoming: FocusCalendarSet(mode: .work)),
                  "Unchanged active Focus reconciliation preserves Watch override")
            check(FocusSyncPayload.shouldApplyReconciliation(current: workPayload, incoming: nil),
                  "Clearing an active Focus still reconciles and clears Watch override")
            check(FocusSyncPayload.shouldApplyReconciliation(current: nilPayload, incoming: FocusCalendarSet(mode: .family)),
                  "Activating a Focus from nil reconciles and broadcasts the new mode")
            check(phoneSyncSource.contains("FocusSyncPayload.shouldApplyReconciliation")
                  && !phoneSyncSource.contains("if selection == nil ||"),
                  "PhoneFocusSync.reconcile uses FocusSyncPayload.shouldApplyReconciliation without unconditional nil writes")
        }

        // Audit High #2: Watch EventKit access request and permission/empty states.
        do {
            check(WatchCalendarEmptyState.resolve(isDemo: false, access: .notDetermined, hasCalendars: false, hasSelectedCalendars: false) == .needsAccess,
                  "Undetermined Watch EventKit authorization surfaces the access prompt")
            check(WatchCalendarEmptyState.resolve(isDemo: false, access: .denied, hasCalendars: true, hasSelectedCalendars: true) == .accessDenied,
                  "Denied Watch EventKit authorization surfaces Settings guidance")
            check(WatchCalendarEmptyState.resolve(isDemo: false, access: .authorized, hasCalendars: false, hasSelectedCalendars: false) == .noCalendars,
                  "Authorized Watch with zero calendars explains that no calendars are available")
            check(WatchCalendarEmptyState.resolve(isDemo: false, access: .authorized, hasCalendars: true, hasSelectedCalendars: false) == .noSelectedCalendars,
                  "Authorized Watch with no selected mode calendars explains no calendars are selected")
            check(WatchCalendarEmptyState.resolve(isDemo: false, access: .authorized, hasCalendars: true, hasSelectedCalendars: true) == .noUpcomingEvents,
                  "Authorized Watch with selected calendars shows No upcoming events")
            check(WatchCalendarEmptyState.resolve(isDemo: true, access: .notDetermined, hasCalendars: false, hasSelectedCalendars: false) == .noUpcomingEvents,
                  "Demo mode bypasses Watch EventKit permission prompts")
            check(agendaUI.contains("WatchCalendarAccessSection(controller: controller)")
                  && watchUI.contains("WatchCalendarAccessSection(controller: controller)")
                  && watchUI.contains("controller.requestAccess()")
                  && watchUI.contains("controller.errorMessage")
                  && watchUI.contains("No calendars are available on this Watch."),
                  "Watch agenda and CalendarPickerView wire EventKit access requests, errors, and empty states")
        }

        // Audit High #3: Watch <-> iPhone sync loops, clock skew, GPS sync, echo, and background task safety.
        do {
            var runtimeSel = CalendarSelection(workIDs: ["w1"], familyIDs: ["f1"], demoEnabled: true,
                                               everythingIDs: ["e1"], demoWorkIDs: ["dw1"])
            runtimeSel.defaultRouting = true
            runtimeSel.appliedFocus = FocusCalendarSet(mode: .work)
            let stripped = runtimeSel.persisted()
            check(!stripped.demoEnabled && stripped.defaultRouting == nil && stripped.appliedFocus == nil
                  && stripped.workIDs == ["w1"] && stripped.familyIDs == ["f1"]
                  && stripped.everythingIDs == ["e1"] && stripped.demoWorkIDs == ["dw1"],
                  "CalendarSelection.persisted strips transient runtime/demo flags while retaining memberships")
            let normalizedPayload = SelectionSyncPayload(selection: runtimeSel, calendars: catalog, updatedAt: day)
            check(normalizedPayload.selection == stripped,
                  "SelectionSyncPayload.init strips transient runtime/demo flags")

            // Decode an unstripped legacy payload JSON and verify SharedSettings strips it on apply and load.
            let rawUnstrippedJSON = """
            {"selection":{"workIDs":["w1"],"familyIDs":["f1"],"demoEnabled":true,"defaultRouting":true,"appliedFocus":{"mode":"work","calendars":[]}},"calendars":[],"updatedAt":1000}
            """.data(using: .utf8)!
            let decodedRaw = try! JSONDecoder().decode(SelectionSyncPayload.self, from: rawUnstrippedJSON)
            let stripSuite = "ModeCalStripSyncTests.\(UUID().uuidString)"
            let stripDefaults = UserDefaults(suiteName: stripSuite)!
            defer { stripDefaults.removePersistentDomain(forName: stripSuite) }
            check(SharedSettings.applySelectionPayload(decodedRaw, defaults: stripDefaults),
                  "SharedSettings.applySelectionPayload accepts newer legacy payload")
            let reloadedPayload = SharedSettings.loadSelectionPayload(defaults: stripDefaults)
            check(reloadedPayload?.selection.defaultRouting == nil
                  && reloadedPayload?.selection.appliedFocus == nil
                  && reloadedPayload?.selection.demoEnabled == false,
                  "SharedSettings.applySelectionPayload strips runtime/demo flags so Phone/Watch comparisons never echo")

            let baseTime = day
            check(SyncClock.nextTimestamp(after: nil, now: baseTime) == baseTime,
                  "SyncClock uses now when no previous timestamp exists")
            check(SyncClock.nextTimestamp(after: baseTime.addingTimeInterval(-10), now: baseTime) == baseTime,
                  "SyncClock uses now when previous timestamp is in the past")
            check(SyncClock.nextTimestamp(after: baseTime, now: baseTime) > baseTime,
                  "SyncClock advances strictly past an equal timestamp")
            let watchAhead = baseTime.addingTimeInterval(300)
            check(SyncClock.nextTimestamp(after: watchAhead, now: baseTime) > watchAhead,
                  "SyncClock bumps updatedAt past a paired device clock that is ahead")

            let gpsSuite = "ModeCalLocationObserverTests.\(UUID().uuidString)"
            let gpsDefaults = UserDefaults(suiteName: gpsSuite)!
            defer { gpsDefaults.removePersistentDomain(forName: gpsSuite) }
            let localCounts = Mutex(0)
            let allCounts = Mutex(0)
            let localObs = WeatherLocationChangeObservation {
                localCounts.withLock { $0 += 1 }
            }
            let rawToken = NotificationCenter.default.addObserver(forName: WeatherLocation.didChange, object: nil, queue: nil) { _ in
                allCounts.withLock { $0 += 1 }
            }
            defer { NotificationCenter.default.removeObserver(rawToken) }
            check(SharedSettings.applyPhoneLocation(WeatherLocation(latitude: 40.71, longitude: -74.01, name: "NYC", updatedAt: day), defaults: gpsDefaults),
                  "Local phone GPS fix saves")
            check(localCounts.withLock { $0 } == 1 && allCounts.withLock { $0 } == 1,
                  "Local GPS fix notifies both sync observer and UI subscribers")
            SharedSettings.clearPhoneLocation(defaults: gpsDefaults)
            SharedSettings.clearPhoneLocation(defaults: gpsDefaults)
            check(localCounts.withLock { $0 } == 2,
                  "Clearing an existing location notifies once; clearing an already-empty location is a no-op")
            let remoteWatchData = try! JSONEncoder().encode(WeatherLocation(latitude: 42.36, longitude: -71.06, name: "Boston", updatedAt: day.addingTimeInterval(10)))
            check(SharedSettings.applyWeatherLocations(defaultData: nil, phoneData: nil, watchData: remoteWatchData, defaults: gpsDefaults),
                  "Remote WatchConnectivity weather location applies")
            check(localCounts.withLock { $0 } == 2 && allCounts.withLock { $0 } == 3,
                  "Remote weather location updates notify UI without triggering a sync echo loop")
            withExtendedLifetime(localObs) {}

            let watchSyncSource = try! String(contentsOfFile: "ModeCal/WatchFocusSync.swift", encoding: .utf8)
            let controllerSource = try! String(contentsOfFile: "ModeCal/CalendarController.swift", encoding: .utf8)
            check(phoneSyncSource.contains("WeatherLocationChangeObservation")
                  && phoneSyncSource.contains("SyncClock.nextTimestamp")
                  && phoneUI.contains("modes.refresh(publishChanges: false)")
                  && phoneUI.contains("SyncClock.nextTimestamp"),
                  "Phone sync observes local GPS fixes, bumps timestamps past clock skew, and avoids double publish on didChange")
            let watchFlushBody = watchSyncSource.components(separatedBy: "func flush() {")[1]
                .components(separatedBy: "private func finishBackgroundTasks")[0]
            let watchHandleBody = watchSyncSource.components(separatedBy: "func handle(_ task: WKWatchConnectivityRefreshBackgroundTask) {")[1]
                .components(separatedBy: "private func receive(")[0]
            check(!watchFlushBody.contains("EventSnapshotPayload.contextKey"),
                  "WatchFocusSync.flush no longer echoes 28 KB EventSnapshotPayload back to iPhone")
            check(watchHandleBody.contains("activateSession()") && !watchHandleBody.contains("start()"),
                  "WatchFocusSync background refresh tasks activate WCSession without starting GPS")
            check(watchSyncSource.contains("\\.hasContentPending")
                  && watchSyncSource.contains("finishBackgroundTasks(force: true)")
                  && watchSyncSource.contains("WeatherLocationChangeObservation")
                  && controllerSource.contains("selection.persisted()")
                  && controllerSource.contains("SyncClock.nextTimestamp"),
                  "WatchFocusSync observes hasContentPending/location changes, completes tasks on activation failure, and CalendarController strips/bumps selection payloads")
        }

        // Audit High #4: WeatherKit fallback gating and WidgetKit/Watch weather attribution.
        do {
            check(!WeatherKitAvailability.shouldFallback(toOpenMeteo: CancellationError()),
                  "CancellationError never triggers Open-Meteo fallback")
            let offlineFallbackRecorder = RecordingWeatherSource(provider: .openMeteo)
            let offlineSource = FallbackWeatherSource(primary: FailingWeatherSource(), fallback: offlineFallbackRecorder)
            var offlineThrew = false
            do {
                _ = try await offlineSource.forecast(at: now, location: nyc)
            } catch {
                offlineThrew = true
            }
            let offlineFallbackCalls = await offlineFallbackRecorder.locations.count
            check(offlineThrew && offlineFallbackCalls == 0,
                  "FallbackWeatherSource rethrows offline errors instead of calling Open-Meteo")

            let cancelFallbackRecorder = RecordingWeatherSource(provider: .openMeteo)
            let cancelSource = FallbackWeatherSource(primary: CancellingWeatherSource(), fallback: cancelFallbackRecorder)
            var cancelThrewCancellation = false
            do {
                _ = try await cancelSource.forecast(at: now, location: nyc)
            } catch is CancellationError {
                cancelThrewCancellation = true
            } catch {}
            let cancelFallbackCalls = await cancelFallbackRecorder.locations.count
            check(cancelThrewCancellation && cancelFallbackCalls == 0,
                  "FallbackWeatherSource rethrows CancellationError without calling Open-Meteo")

            let cancelSuite = "ModeCalCancelWeatherTests.\(UUID().uuidString)"
            let cancelDefaults = UserDefaults(suiteName: cancelSuite)!
            defer { cancelDefaults.removePersistentDomain(forName: cancelSuite) }
            let cancellingRepo = WeatherRepository(suiteName: cancelSuite, source: CancellingWeatherSource())
            let cancelledResult = await cancellingRepo.refresh(at: now, now: now)
            check(cancelledResult.origin == .sample && cancelDefaults.string(forKey: "weather.attempt.provider.v4") == nil,
                  "Cancelled weather refresh does not record a failed attempt")
            let recoveryRepo = WeatherRepository(suiteName: cancelSuite, source: RecordingWeatherSource(provider: .weatherKit))
            let recovered = await recoveryRepo.refresh(at: now, now: now)
            check(recovered.origin == .live && recovered.provider == .weatherKit,
                  "A real refresh immediately succeeds after a cancelled attempt without waiting 30 minutes")

            let wrappedCancel = NSError(domain: "WeatherKit", code: 401,
                                        userInfo: [NSUnderlyingErrorKey: NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)])
            check(WeatherKitAvailability.isCancellation(CancellationError())
                  && WeatherKitAvailability.isCancellation(URLError(.cancelled))
                  && WeatherKitAvailability.isCancellation(NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled))
                  && WeatherKitAvailability.isCancellation(wrappedCancel)
                  && !WeatherKitAvailability.isCancellation(URLError(.notConnectedToInternet)),
                  "WeatherKitAvailability.isCancellation detects CancellationError, URLError.cancelled, and wrapped NSURLErrorCancelled")
            check(!WeatherKitAvailability.shouldFallback(toOpenMeteo: URLError(.cancelled))
                  && !WeatherKitAvailability.shouldFallback(toOpenMeteo: wrappedCancel),
                  "URLError.cancelled and wrapped cancellations never trigger Open-Meteo fallback")

            let urlCancelFallbackRecorder = RecordingWeatherSource(provider: .openMeteo)
            let urlCancelSource = FallbackWeatherSource(primary: URLCancellingWeatherSource(), fallback: urlCancelFallbackRecorder)
            var urlCancelThrewCancelled = false
            do {
                _ = try await urlCancelSource.forecast(at: now, location: nyc)
            } catch let error as URLError where error.code == .cancelled {
                urlCancelThrewCancelled = true
            } catch {}
            let urlCancelFallbackCalls = await urlCancelFallbackRecorder.locations.count
            check(urlCancelThrewCancelled && urlCancelFallbackCalls == 0,
                  "FallbackWeatherSource rethrows URLError.cancelled without calling Open-Meteo")

            let urlCancelSuite = "ModeCalURLCancelWeatherTests.\(UUID().uuidString)"
            let urlCancelDefaults = UserDefaults(suiteName: urlCancelSuite)!
            defer { urlCancelDefaults.removePersistentDomain(forName: urlCancelSuite) }
            let urlCancellingRepo = WeatherRepository(suiteName: urlCancelSuite, source: URLCancellingWeatherSource())
            let urlCancelledResult = await urlCancellingRepo.refresh(at: now, now: now)
            check(urlCancelledResult.origin == .sample && urlCancelledResult.primaryError == nil
                  && urlCancelDefaults.string(forKey: "weather.attempt.provider.v4") == nil
                  && urlCancelDefaults.string(forKey: "weather.lastError.v1") == nil,
                  "URLError.cancelled weather refresh does not record a failed attempt or error")
            let urlRecoveryRepo = WeatherRepository(suiteName: urlCancelSuite, source: RecordingWeatherSource(provider: .weatherKit))
            let urlRecovered = await urlRecoveryRepo.refresh(at: now, now: now)
            check(urlRecovered.origin == .live && urlRecovered.provider == .weatherKit,
                  "Immediate refresh after URLError.cancelled succeeds without waiting 30 minutes")
            let staleAttempt = now.addingTimeInterval(-35 * 60)
            urlCancelDefaults.set(staleAttempt, forKey: "weather.attempt.v4")
            _ = await urlCancellingRepo.refresh(at: now, now: now)
            let urlRecoveredAfterStale = await urlRecoveryRepo.refresh(at: now, now: now)
            check(urlRecoveredAfterStale.origin == .live && urlRecoveredAfterStale.provider == .weatherKit,
                  "URLError.cancelled after an expired attempt restores the prior timestamp without throttling retry")

            let markBytes = Data([0x89, 0x50, 0x4E, 0x47])
            let attrWithData = WeatherAttributionInfo(
                legalPageURL: WeatherAttributionInfo.legalFallback,
                combinedMarkLightURL: URL(string: "https://example.com/l.png")!,
                combinedMarkDarkURL: URL(string: "https://example.com/d.png")!,
                combinedMarkLightData: nil,
                combinedMarkDarkData: markBytes)
            let decodedAttr = try! JSONDecoder().decode(WeatherAttributionInfo.self, from: JSONEncoder().encode(attrWithData))
            check(decodedAttr == attrWithData && decodedAttr.markData(forDarkScheme: true) == markBytes
                  && decodedAttr.markData(forDarkScheme: false) == nil,
                  "WeatherAttributionInfo persists cached mark data per color scheme")
            let legacyAttrJSON = """
            {"legalPageURL":"https://weatherkit.apple.com/legal-attribution.html","combinedMarkLightURL":"https://example.com/l.png","combinedMarkDarkURL":"https://example.com/d.png"}
            """.data(using: .utf8)!
            let legacyAttr = try! JSONDecoder().decode(WeatherAttributionInfo.self, from: legacyAttrJSON)
            check(legacyAttr.combinedMarkDarkData == nil && legacyAttr.combinedMarkLightData == nil,
                  "Legacy WeatherAttributionInfo cache without embedded mark bytes decodes cleanly")
            let tempMarkURL = FileManager.default.temporaryDirectory.appendingPathComponent("modecal-mark-\(UUID().uuidString).png")
            try! markBytes.write(to: tempMarkURL)
            defer { try? FileManager.default.removeItem(at: tempMarkURL) }
            let fetchedFileMark = await WeatherAttributionInfo.fetchMarkData(from: tempMarkURL)
            check(fetchedFileMark == markBytes,
                  "WeatherAttributionInfo.fetchMarkData loads local file URLs returned by WeatherKit")
            let oversizedMarkURL = FileManager.default.temporaryDirectory.appendingPathComponent("modecal-big-mark-\(UUID().uuidString).png")
            try! Data(repeating: 0xAB, count: WeatherAttributionInfo.maxCachedMarkBytes + 1).write(to: oversizedMarkURL)
            defer { try? FileManager.default.removeItem(at: oversizedMarkURL) }
            let rejectedOversized = await WeatherAttributionInfo.fetchMarkData(from: oversizedMarkURL)
            check(rejectedOversized == nil,
                  "WeatherAttributionInfo.fetchMarkData rejects marks exceeding the cache size cap")

            let markStructSource = sharedTimelineSource.components(separatedBy: "struct WeatherAttributionMark: View")[1]
            check(!markStructSource.contains("AsyncImage(") && markStructSource.contains("case .openMeteo:"),
                  "WeatherAttributionMark avoids AsyncImage in WidgetKit and supports Open-Meteo attribution")
            check(!sharedTimelineSource.contains(".overlay(alignment: .bottomTrailing)")
                  && !agendaUI.contains(".overlay(alignment: .bottomTrailing)")
                  && agendaUI.contains("controller.weatherProvider != .sample"),
                  "Compact widget and Watch timeline place attribution outside event overlays and attribute Open-Meteo")
        }

        // Audit High #5: Horizontal timeline scroll sync state and visible-window label clamping.
        do {
            let syncNow = date(14, 15)
            let liveStart = ModeSchedule.window(at: syncNow, calendar: calendar).start
            let viewportWidth = 200.0
            let secondsPerPoint = TimelineScrollWindow.duration / viewportWidth
            var syncState = TimelineScrollSyncState()
            let token1 = syncState.beginProgrammaticScroll(to: liveStart.addingTimeInterval(-100 * 3600),
                                                           now: syncNow, uptime: 10.0, calendar: calendar)
            check(syncState.pendingTarget == TimelineScrollWindow.bounds(now: syncNow, calendar: calendar).lowerBound,
                  "Programmatic scroll clamps out-of-range targets to valid scroll bounds")

            let token2 = syncState.beginProgrammaticScroll(to: liveStart, now: syncNow, uptime: 20.0, calendar: calendar)
            check(token2 != token1, "Each programmatic scroll mints a fresh token")
            // Stale deceleration offset 120pt away before deadline is ignored.
            check(!syncState.shouldAccept(observedStart: liveStart.addingTimeInterval(120 * secondsPerPoint),
                                          liveStart: liveStart, width: viewportWidth, uptime: 20.05, isFollowingNow: true),
                  "Pre-settle deceleration offsets do not falsely exit live mode")
            // Stale token from earlier scroll cannot prematurely clear token2.
            syncState.finishProgrammaticScroll(expectedToken: token1, observedStart: liveStart,
                                               liveStart: liveStart, width: viewportWidth, isFollowingNow: true)
            check(syncState.pendingTarget != nil, "Stale settle token cannot clear a newer programmatic scroll")
            // Offset within 2.5pt (> old 1pt lock threshold, <= 3pt settle tolerance) settles cleanly.
            check(syncState.shouldAccept(observedStart: liveStart.addingTimeInterval(2.5 * secondsPerPoint),
                                         liveStart: liveStart, width: viewportWidth, uptime: 20.1, isFollowingNow: true)
                  && syncState.pendingTarget == nil,
                  "Landing within 3pt clears pendingTarget without permanently locking scroll observation")

            // Slightly-off landing (4pt) settled via finishProgrammaticScroll anchors live mode and detects real user scroll.
            let token3 = syncState.beginProgrammaticScroll(to: liveStart, now: syncNow, uptime: 30.0, calendar: calendar)
            let settledFourPt = liveStart.addingTimeInterval(4 * secondsPerPoint)
            syncState.finishProgrammaticScroll(expectedToken: token3, observedStart: settledFourPt,
                                               liveStart: liveStart, width: viewportWidth, isFollowingNow: true)
            check(syncState.pendingTarget == nil
                  && !syncState.hasDriftedFromLive(observedStart: settledFourPt, liveStart: liveStart, width: viewportWidth),
                  "Settling 4pt off liveStart clears pendingTarget and avoids immediately exiting live mode")
            check(syncState.hasDriftedFromLive(observedStart: settledFourPt.addingTimeInterval(5 * secondsPerPoint),
                                               liveStart: liveStart, width: viewportWidth),
                  "Scrolling more than 2pt away from the settled anchor immediately exits live mode")

            // Deadline guarantees scroll observation can never freeze even if scrollTo lands far off.
            _ = syncState.beginProgrammaticScroll(to: liveStart, now: syncNow, uptime: 40.0, calendar: calendar)
            check(syncState.shouldAccept(observedStart: liveStart.addingTimeInterval(30 * secondsPerPoint),
                                         liveStart: liveStart, width: viewportWidth,
                                         uptime: 40.0 + TimelineScrollSyncState.maxSettleWindow, isFollowingNow: true)
                  && syncState.pendingTarget == nil,
                  "Settle deadline always unlocks scroll observation")

            // User interaction immediately clears any pending programmatic target.
            _ = syncState.beginProgrammaticScroll(to: liveStart, now: syncNow, uptime: 50.0, calendar: calendar)
            syncState.userInteractionBegan()
            check(syncState.pendingTarget == nil, "User interaction immediately cancels pending programmatic target")

            // Unstarted/delayed programmatic scroll sitting at the old offset cannot settle early.
            let delayedToken = syncState.beginProgrammaticScroll(to: liveStart, now: syncNow, uptime: 60.0, calendar: calendar)
            let oldOffset = liveStart.addingTimeInterval(120 * secondsPerPoint)
            check(!syncState.shouldSettleStableOffset(expectedToken: delayedToken, observedStart: oldOffset,
                                                      width: viewportWidth, uptime: 60.05)
                  && !syncState.shouldSettleStableOffset(expectedToken: delayedToken, observedStart: oldOffset,
                                                         width: viewportWidth, uptime: 60.15)
                  && !syncState.shouldAccept(observedStart: oldOffset, liveStart: liveStart,
                                             width: viewportWidth, uptime: 60.15, isFollowingNow: true)
                  && syncState.pendingTarget == liveStart,
                  "Unstarted/delayed programmatic scroll at old offset cannot settle early and exit live mode")
            check(syncState.shouldSettleStableOffset(expectedToken: delayedToken, observedStart: settledFourPt,
                                                     width: viewportWidth, uptime: 60.25),
                  "Stable offset near target is allowed to settle before deadline")
            check(!syncState.shouldSettleStableOffset(expectedToken: token1, observedStart: settledFourPt,
                                                      width: viewportWidth, uptime: 60.25),
                  "Stale token cannot settle a newer programmatic scroll via stable-offset checks")
            check(syncState.shouldSettleStableOffset(expectedToken: delayedToken, observedStart: oldOffset,
                                                     width: viewportWidth, uptime: 60.0 + TimelineScrollSyncState.maxSettleWindow),
                  "Stable offset settles once the programmatic scroll deadline has elapsed")

            // Stale onIdle from an earlier scroll cannot clear a newer pendingTarget.
            let idleTokenA = syncState.beginProgrammaticScroll(to: liveStart, now: syncNow, uptime: 70.0, calendar: calendar)
            syncState.recordProgrammaticScrollPhaseActive()
            check(syncState.activeScrollPhaseToken == idleTokenA,
                  "Entering animating phase binds scroll-phase ownership to the active token")
            let targetB = liveStart.addingTimeInterval(3600)
            let idleTokenB = syncState.beginProgrammaticScroll(to: targetB, now: syncNow, uptime: 70.05, calendar: calendar)
            let nearTargetB = targetB.addingTimeInterval(4 * secondsPerPoint)
            check(syncState.activeScrollPhaseToken == nil
                  && !syncState.handleScrollIdle(observedStart: nearTargetB, liveStart: liveStart,
                                                 width: viewportWidth, isFollowingNow: false)
                  && !syncState.handleScrollIdle(expectedToken: idleTokenA, observedStart: nearTargetB,
                                                 liveStart: liveStart, width: viewportWidth, isFollowingNow: false)
                  && syncState.pendingTarget == targetB,
                  "Stale onIdle callback from an earlier scroll cannot clear a newer pendingTarget")
            syncState.recordProgrammaticScrollPhaseActive(for: idleTokenA)
            check(syncState.activeScrollPhaseToken == nil,
                  "Stale token cannot claim active scroll-phase ownership for a newer scroll")
            syncState.recordProgrammaticScrollPhaseActive()
            check(syncState.activeScrollPhaseToken == idleTokenB
                  && !syncState.handleScrollIdle(observedStart: oldOffset, liveStart: liveStart,
                                                 width: viewportWidth, isFollowingNow: false)
                  && syncState.pendingTarget == targetB,
                  "Idle signal far from target does not clear pendingTarget early")
            check(syncState.handleScrollIdle(observedStart: nearTargetB, liveStart: liveStart,
                                             width: viewportWidth, isFollowingNow: false)
                  && syncState.pendingTarget == nil
                  && syncState.activeScrollPhaseToken == nil,
                  "Idle signal owned by the active token near target clears pendingTarget cleanly")

            let liveIdleToken = syncState.beginProgrammaticScroll(to: liveStart, now: syncNow, uptime: 80.0, calendar: calendar)
            syncState.recordProgrammaticScrollPhaseActive(for: liveIdleToken)
            check(syncState.handleScrollIdle(expectedToken: liveIdleToken, observedStart: settledFourPt,
                                             liveStart: liveStart, width: viewportWidth, isFollowingNow: true)
                  && syncState.pendingTarget == nil
                  && !syncState.hasDriftedFromLive(observedStart: settledFourPt, liveStart: liveStart, width: viewportWidth),
                  "Active-token idle settle while following Now anchors live mode without exiting")

            check(agendaUI.contains("shouldSettleStableOffset(")
                  && agendaUI.contains("handleScrollIdle(")
                  && agendaUI.contains("recordProgrammaticScrollPhaseActive()")
                  && agendaUI.contains("onAnimating:")
                  && agendaUI.contains("retryIfStuck: true")
                  && !agendaUI.contains("retryIfStuck: false"),
                  "AgendaView wires stable-offset gating, active-token onIdle gating, and repositioning retries")

            // Long / all-day event label clamping inside visible viewport.
            let allDayPlacement = EventBarLabel.placement(
                barLeft: 0, barRight: 1200, visibleLeft: 700, visibleRight: 900, markerX: 710)
            check(allDayPlacement != nil && allDayPlacement!.x >= 714 && allDayPlacement!.x + allDayPlacement!.width <= 900,
                  "All-day event label clamps inside the visible viewport and clears the now marker")
            let clippedLeading = EventBarLabel.placement(
                barLeft: 100, barRight: 500, visibleLeft: 300, visibleRight: 500, markerX: nil)
            check(clippedLeading == EventBarLabelPlacement(x: 301, width: 198),
                  "Long event starting before visibleWindow draws its label at visibleWindow.start")
            check(EventBarLabel.placement(barLeft: 0, barRight: 200, visibleLeft: 300, visibleRight: 500, markerX: nil) == nil,
                  "Completely off-screen event produces no visible label placement")
        }

        // Audit High #6: Stale landingID fallback and agenda scroll-yank prevention.
        do {
            let liveVisible = Agenda.events(at: date(14, 5), in: agendaEvents, settings: workSettings, calendar: calendar)
            let liveDefault = Agenda.landing(in: liveVisible, at: date(14, 5))?.id
            let secondVisible = liveVisible.dropFirst().first?.id
            check(liveDefault != nil && secondVisible != nil, "Fixture agenda has multiple visible work events")
            check(Agenda.resolvedLandingID(requested: secondVisible, in: liveVisible, at: date(14, 5)) == secondVisible,
                  "Deep-linked event remains highlighted while visible")
            check(Agenda.resolvedLandingID(requested: "ended-or-filtered-event", in: liveVisible, at: date(14, 5)) == liveDefault,
                  "Stale or filtered-out landingID falls back to the current Now/Up next event")
            check(Agenda.resolvedLandingID(requested: nil, in: liveVisible, at: date(14, 5)) == liveDefault,
                  "Nil landingID resolves to the live landing event")

            var policy = AgendaScrollPolicy()
            check(policy.targetToScroll(targetID: nil, requestID: 0) == nil && !policy.hasPerformedInitialScroll,
                  "Empty initial render does not consume the one-time initial scroll")
            check(policy.targetToScroll(targetID: "event-1", requestID: 0) == "event-1" && policy.hasPerformedInitialScroll,
                  "First non-nil target triggers the initial agenda scroll")
            check(policy.targetToScroll(targetID: "event-1", requestID: 0) == nil,
                  "Returning from EventDetailView (onAppear) does not yank scroll position")
            check(policy.targetToScroll(targetID: "event-2", requestID: 0) == nil,
                  "Minute rollover changing targetID does not yank scroll position")
            check(policy.targetToScroll(targetID: "event-3", requestID: 1) == "event-3",
                  "Explicit deep-link requestID triggers agenda scroll to the requested event")
            check(policy.targetToScroll(targetID: "event-3", requestID: 1) == nil,
                  "Subsequent appearances after a deep link preserve user scroll position")

            let genericAgendaURL = URL(string: "modecal://agenda")!
            check(AgendaLink.isAgenda(genericAgendaURL) && AgendaLink.eventID(from: genericAgendaURL) == nil,
                  "Generic agenda deep link has no explicit event ID")
            let nilDeepLinkMarked = Agenda.resolvedLandingID(requested: AgendaLink.eventID(from: genericAgendaURL),
                                                             in: liveVisible, at: date(14, 5))
            check(nilDeepLinkMarked == liveDefault
                  && policy.targetToScroll(targetID: nilDeepLinkMarked, requestID: 2) == liveDefault
                  && policy.targetToScroll(targetID: nilDeepLinkMarked, requestID: 2) == nil
                  && policy.targetToScroll(targetID: secondVisible, requestID: 2) == nil,
                  "No-event-ID deep link highlights live landing, scrolls once, and preserves scroll across return and rollover")
        }

                print("All \(count) calendar logic checks passed.")
    }
}
