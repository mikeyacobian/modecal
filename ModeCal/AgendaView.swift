import SwiftUI

enum ContentRoute: Hashable {
    case modePicker, picker(CalendarGroup), event(String)
}

struct AgendaListView: View {
    let date: Date
    let controller: CalendarController
    var landingID: String?
    var scrollID: String? = nil
    var widget: CalendarGroup = .automatic
    let modeNamespace: Namespace.ID
    var timelineHidden = false
    var peekScale = 1.0
    let openModes: () -> Void

    private var visible: [CalendarEvent] {
        Agenda.events(at: date, in: controller.events, widget: widget, settings: controller.display,
                      focus: controller.focus, schedule: controller.schedule, selection: controller.selection)
    }

    private var sections: [Agenda.Section] {
        Agenda.sections(at: date, in: visible)
    }

    private var resolvedLandingID: String? {
        landingID ?? Agenda.landing(in: visible, at: date)?.id
    }

    var body: some View {
        let markedID = resolvedLandingID
        let targetID = scrollID ?? markedID
        GeometryReader { geometry in
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                        if sections.isEmpty {
                            Section {
                                overviewCard.padding(.horizontal, 8)
                                Text("No upcoming events").font(.caption).foregroundStyle(.secondary).padding(12)
                            } header: { StickyDayHeader(day: date, width: geometry.size.width) }
                        }
                        ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
                            Section {
                                if index == 0 { overviewCard.padding(.horizontal, 8).padding(.bottom, 8) }
                                ForEach(section.events) { event in
                                    NavigationLink(value: ContentRoute.event(event.id)) {
                                        AgendaRow(event: event, date: date, calendars: controller.calendars,
                                                  isLanding: event.id == markedID)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .padding(.horizontal, 12).padding(.vertical, 7)
                                            .background(event.id == markedID ? Color.white.opacity(0.10) : Color.black)
                                    }
                                    .buttonStyle(.plain)
                                    .id(event.id)
                                }
                            } header: {
                                StickyDayHeader(day: section.day, width: geometry.size.width)
                                    .id("day-\(index)")
                            }
                        }
                    }
                }
                .background(Color.black)
                // Pinned sections paint above navigation chrome on watchOS 27.
                // Exclude the system clock slot from the entire scrolling layer.
                .mask { ClockReservedMask().fill(Color.white, style: FillStyle(eoFill: true)) }
                .overlay(alignment: .topTrailing) {
                    Color.clear.frame(width: StickyDayLayout.clockWidth, height: StickyDayLayout.height)
                        .timelineFrame("clock-reserved")
                        .allowsHitTesting(false)
                }
                // The inset belongs to the viewport, not to each pushed header.
                .padding(.top, StickyDayLayout.textTop(Double(geometry.size.width)))
                .modifier(WatchChrome())
                .onAppear { scroll(proxy, to: targetID) }
                .onChange(of: targetID) { _, newValue in scroll(proxy, to: newValue) }
                .task {
                    #if DEBUG && targetEnvironment(simulator)
                    let args = ProcessInfo.processInfo.arguments
                    if let i = args.firstIndex(of: "--debug-boundary"), args.indices.contains(i + 1) {
                        try? await Task.sleep(for: .milliseconds(500))
                        // Scroll the real section header into the clock strip for deterministic captures.
                        let fraction = args[i + 1] == "mid" ? 0.045 : args[i + 1] == "after" ? 0.0 : 0.45
                        proxy.scrollTo("day-1", anchor: UnitPoint(x: 0, y: fraction))
                    }
                    #endif
                }
            }
        }
        .ignoresSafeArea(.container, edges: .top)
    }

    private var overviewCard: some View {
        let projection = TimelineProjection(date: date, events: controller.events, settings: controller.display,
                                            focus: controller.focus, schedule: controller.schedule,
                                            selection: controller.selection)
        return VStack(alignment: .leading, spacing: 6) {
            if !projection.displayName.isEmpty {
                Text(projection.displayName)
                    .font(.caption2.weight(.semibold))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .timelineFrame("mode")
            }
            if timelineHidden {
                Color.clear.frame(height: 87)
            } else {
                NativeScrollingTimeline(date: date, controller: controller, widget: widget)
                    .matchedGeometryEffect(id: "timeline-mode", in: modeNamespace)
                    .scaleEffect(peekScale, anchor: .top)
                    .modifier(ModeHoldSurface(completed: openModes))
            }
        }
        .padding(.vertical, 2)
    }

    private func scroll(_ proxy: ScrollViewProxy, to id: String?) {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("--agenda-top") { return }
        #endif
        guard let id else { return }
        DispatchQueue.main.async {
            proxy.scrollTo(id, anchor: .center)
        }
    }
}

/// A native, non-paging horizontal scroll surface embedded in the vertical agenda.
/// The crown stays with the parent because the chart never becomes focusable.
struct NativeScrollingTimeline: View {
    let date: Date
    let controller: CalendarController
    var widget: CalendarGroup = .automatic
    @State private var cache: TimelineLayoutCache?
    @State private var browsing = TimelineScrollWindow()
    @State private var rendered: TimelineProjection?
    @State private var layoutIndex = -1
    @State private var ready = false
    @State private var pendingTarget: Date?
    @State private var offsetObservation = TimelineOffsetObservation()
    @State private var positionedRangeStart: Date?
    @State private var positionedLiveStart: Date?
    #if DEBUG && targetEnvironment(simulator)
    @State private var debugPositionApplied = false
    #endif

    private var inputs: TimelineCacheInputs {
        TimelineCacheInputs(date: date, events: controller.events, widget: widget,
                            settings: controller.display, focus: controller.focus,
                            schedule: controller.schedule, selection: controller.selection)
    }
    // The sole app chart: R25 weather plus the original event lane area.
    private let plotHeight: CGFloat = 69


    var body: some View {
        ScrollViewReader { proxy in
            VStack(alignment: .leading, spacing: 4) {
                GeometryReader { geometry in
                    if let cache {
                        let width = geometry.size.width
                        let contentWidth = width * cache.range.duration / TimelineScrollWindow.duration
                        let projection = rendered ?? cache.live
                        ScrollView(.horizontal, showsIndicators: false) {
                            ZStack(alignment: .topLeading) {
                                TimelineLaneCanvas(projection: projection, range: cache.range,
                                                   viewportWidth: width)
                                TimelineWeatherStrip(window: cache.range, weather: controller.weather,
                                                     compact: true, width: contentWidth,
                                                     indexOffset: -Int(cache.live.window.start.timeIntervalSince(cache.range.start) / 3600))
                                    .frame(width: contentWidth, height: 31, alignment: .topLeading)
                                    .drawingGroup()
                                scrollTarget("timeline-now", date: cache.live.window.start, cache: cache, width: width)
                                scrollTarget("timeline-current", date: browsing.window(now: date).start, cache: cache, width: width)
                                #if DEBUG && targetEnvironment(simulator)
                                if let target = debugStart {
                                    scrollTarget("timeline-debug", date: target, cache: cache, width: width)
                                }
                                #endif
                            }
                            .frame(width: contentWidth, height: plotHeight)
                            .background(GeometryReader { content in
                                Color.clear.preference(key: TimelineNativeOffset.self,
                                    value: content.frame(in: .global).minX)
                            })
                        }
                        .coordinateSpace(name: "timeline-native-scroll")
                        .scrollBounceBehavior(.always, axes: .horizontal)
                        .focusable(false)
                        .modifier(TimelineNativeOffsetReader(viewportX: geometry.frame(in: .global).minX) { offset in
                            offsetObservation.latest = offset
                            observe(offset: offset, width: width, cache: cache)
                        })
                        .accessibilityIdentifier("timeline-native-scroll")
                        .overlay(alignment: .bottomTrailing) {
                            if controller.weatherProvider == .weatherKit {
                                WeatherAttributionMark(attribution: controller.weatherAttribution, height: 8)
                                    .background(Color.black).allowsHitTesting(false)
                            }
                        }
                        .task(id: cache.generation) {
                            // Reposition only on first layout, a midnight rollover, or a
                            // new live hour. A minute tick while browsing must not interrupt coasting.
                            let firstLayout = positionedRangeStart == nil
                            let rangeChanged = positionedRangeStart != cache.range.start
                            let liveChanged = positionedLiveStart != cache.live.window.start
                            if firstLayout || rangeChanged || (browsing.isFollowingNow && liveChanged) {
                                ready = false
                                try? await Task.sleep(for: .milliseconds(100))
                                guard !Task.isCancelled else { return }
                                let target = browsing.isFollowingNow ? cache.live.window.start : browsing.window(now: date).start
                                pendingTarget = target
                                ready = true
                                proxy.scrollTo(browsing.isFollowingNow ? "timeline-now" : "timeline-current", anchor: .leading)
                                try? await Task.sleep(for: .milliseconds(50))
                            }
                            guard !Task.isCancelled else { return }
                            positionedRangeStart = cache.range.start
                            positionedLiveStart = cache.live.window.start
                            observe(offset: offsetObservation.latest, width: width, cache: cache)
                            #if DEBUG && targetEnvironment(simulator)
                            if !debugPositionApplied, let debugStart {
                                debugPositionApplied = true
                                pendingTarget = nil
                                browsing.start = debugStart
                                proxy.scrollTo("timeline-debug", anchor: .leading)
                                try? await Task.sleep(for: .milliseconds(150))
                                observe(offset: offsetObservation.latest, width: width, cache: cache)
                                if ProcessInfo.processInfo.arguments.contains("--debug-timeline-return-now") {
                                    returnToNow(proxy, cache: cache)
                                }
                            }
                            #endif
                        }
                    }
                }
                .frame(height: plotHeight)
                .timelineFrame("plot")
                .accessibilityIdentifier("timeline-finger-preview")
                HStack {
                    if let projection = rendered ?? cache?.live, projection.hiddenFamilyCount > 0 {
                        Text("Family \(projection.hiddenFamilyCount)")
                            .font(.system(size: 10, weight: .semibold))
                            .accessibilityLabel("\(projection.hiddenFamilyCount) hidden Family events")
                    }
                    if !browsing.isFollowingNow {
                        Text(browsing.window(now: date).start.formatted(.dateTime.weekday(.abbreviated).hour().minute()))
                            .font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Button("Now") {
                        if let cache { returnToNow(proxy, cache: cache) }
                    }
                    .font(.system(size: 11, weight: .semibold)).buttonStyle(.plain)
                    .disabled(browsing.isFollowingNow)
                    .accessibilityIdentifier("timeline-return-to-now")
                }
                .timelineFrame("browse-controls")
            }
            .onChange(of: inputs, initial: true) { _, value in
                let updated = TimelineLayoutCache(date: value.date, events: value.events, widget: value.widget,
                    settings: value.settings, focus: value.focus, schedule: value.schedule, selection: value.selection)
                cache = updated
                rendered = browsing.isFollowingNow ? updated.live : updated.layout(at: offsetObservation.start ?? browsing.window(now: date).start)
                layoutIndex = -1
            }
        }
    }

    private func scrollTarget(_ id: String, date: Date, cache: TimelineLayoutCache, width: CGFloat) -> some View {
        let limits = TimelineScrollWindow.bounds(now: self.date)
        let target = min(limits.upperBound, max(limits.lowerBound, date))
        return HStack(spacing: 0) {
            Color.clear.frame(width: target.timeIntervalSince(cache.range.start) / TimelineScrollWindow.duration * width, height: 1)
            Color.clear.frame(width: 1, height: 1).id(id)
            Spacer(minLength: 0)
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    private func returnToNow(_ proxy: ScrollViewProxy, cache: TimelineLayoutCache) {
        browsing.returnToNow()
        rendered = cache.live
        layoutIndex = -1
        pendingTarget = cache.live.window.start
        proxy.scrollTo("timeline-now", anchor: .leading)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(50))
            pendingTarget = nil
            observe(offset: offsetObservation.latest, width: offsetObservation.width, cache: cache)
        }
    }

    private func observe(offset: CGFloat, width: CGFloat, cache: TimelineLayoutCache) {
        guard ready, width > 0 else { return }
        var observed = TimelineScrollWindow()
        observed.observe(offset: offset, width: width, now: date)
        guard let start = observed.start else { return }
        offsetObservation.start = start
        offsetObservation.width = width
        if let target = pendingTarget {
            if abs(start.timeIntervalSince(target)) > TimelineScrollWindow.duration / width { return }
            pendingTarget = nil
        } else if browsing.isFollowingNow && abs(start.timeIntervalSince(cache.live.window.start)) > TimelineScrollWindow.duration / width {
            browsing.start = start
        }
        // Offset observation does no sorting or lane placement. Native scrolling
        // composites this content between membership boundaries without relayout.
        if !browsing.isFollowingNow {
            let index = cache.index(at: start)
            if index != layoutIndex {
                layoutIndex = index
                rendered = cache.layout(at: start)
            }
            let minute = Date(timeIntervalSinceReferenceDate: floor(start.timeIntervalSinceReferenceDate / 60) * 60)
            if browsing.start.map({ abs($0.timeIntervalSince(minute)) >= 60 }) ?? true { browsing.start = minute }
        }
        #if DEBUG && targetEnvironment(simulator)
        writeDebugReport(start: start, offset: offset, cache: cache)
        #endif
    }

    #if DEBUG && targetEnvironment(simulator)
    private var debugStart: Date? {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "--debug-timeline-start"), args.indices.contains(index + 1) else { return nil }
        return ISO8601DateFormatter().date(from: args[index + 1])
    }
    private func writeDebugReport(start: Date, offset: CGFloat, cache: TimelineLayoutCache) {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "--debug-timeline-report"), args.indices.contains(index + 1) else { return }
        let limits = TimelineScrollWindow.bounds(now: date)
        let values: [String: Any] = ["start": start.timeIntervalSinceReferenceDate,
            "followingNow": browsing.isFollowingNow, "laneCount": (rendered ?? cache.live).laneCount,
            "contentOffset": offset, "minimumStart": limits.lowerBound.timeIntervalSinceReferenceDate,
            "maximumStart": limits.upperBound.timeIntervalSinceReferenceDate,
            "plotHeight": plotHeight, "eventHeight": plotHeight - 31]
        if let data = try? JSONSerialization.data(withJSONObject: values, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL.documentsDirectory.appending(path: args[index + 1]), options: .atomic)
        }
    }
    #endif
}

private struct TimelineCacheInputs: Equatable {
    let date: Date
    let events: [CalendarEvent]
    let widget: CalendarGroup
    let settings: DisplaySettings
    let focus: CalendarGroup?
    let schedule: ScheduleRule
    let selection: CalendarSelection
}

/// A non-observable geometry sample: storing a raw offset never invalidates views.
private final class TimelineOffsetObservation {
    var latest: CGFloat = 0
    var width: CGFloat = 0
    var start: Date?
}

/// Read system scroll geometry on current watches. Older watches use the same
/// native surface with global-frame observation, without adding any touch gesture.
private struct TimelineNativeOffsetReader: ViewModifier {
    let viewportX: CGFloat
    let action: (CGFloat) -> Void
    @ViewBuilder func body(content: Content) -> some View {
        if #available(watchOS 11.0, *) {
            content.onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.contentOffset.x + geometry.contentInsets.leading
            } action: { _, offset in action(offset) }
        } else {
            content.onPreferenceChange(TimelineNativeOffset.self) { contentX in
                action(viewportX - contentX)
            }
        }
    }
}

private struct TimelineNativeOffset: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

/// One cheap display list for event rectangles, titles and dotted guides. The
/// projection is cached for this visible membership; coordinates span the range.
private struct TimelineLaneCanvas: View {
    let projection: TimelineProjection
    let range: DateInterval
    let viewportWidth: CGFloat

    var body: some View {
        Canvas { context, size in
            let scale = viewportWidth / TimelineScrollWindow.duration
            let top: CGFloat = 31
            let stride = (size.height - top) / CGFloat(projection.laneCount)
            let laneHeight = max(2, stride - 1)
            let fontSize = min(7.5, max(5, laneHeight - 2))
            func x(_ date: Date) -> CGFloat { date.timeIntervalSince(range.start) * scale }
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black))
            for tick in TimelineAxis.ticks(in: range) {
                var path = Path()
                path.move(to: CGPoint(x: x(tick.date), y: 0))
                path.addLine(to: CGPoint(x: x(tick.date), y: size.height))
                context.stroke(path, with: .color(.white.opacity(tick.isHour ? 0.22 : 0.14)),
                    style: StrokeStyle(lineWidth: 1, dash: tick.isHour ? [1.5, 2.5] : [1, 3.5]))
            }
            let markerX = x(projection.date)
            for bar in projection.bars {
                let left = x(max(range.start, bar.event.start))
                let width = max(2, x(min(range.end, bar.event.end)) - left - 1)
                let rect = CGRect(x: left, y: top + CGFloat(bar.lane) * stride, width: width, height: laneHeight)
                let rgb = EventColors.resolve(bar.event)
                context.fill(Path(roundedRect: rect, cornerRadius: 2),
                    with: .color(Color(red: rgb.red, green: rgb.green, blue: rgb.blue)))
                let before = max(0, min(width, markerX - 3 - left))
                let afterStart = max(0, min(width, markerX + 4 - left))
                let textStart: CGFloat = before >= width - afterStart ? 0 : afterStart
                let textWidth = max(0, max(before, width - afterStart) - 2)
                let title = EventBarLabel.text(for: bar.event.title, width: textWidth, fontSize: fontSize)
                let text = Text(verbatim: title).font(.system(size: fontSize, weight: .semibold, design: .monospaced)).foregroundStyle(.black)
                var labelContext = context
                labelContext.clip(to: Path(rect.insetBy(dx: 1, dy: 0)))
                labelContext.draw(text, at: CGPoint(x: left + textStart + 1, y: rect.midY), anchor: .leading)
            }
            if projection.overflow > 0, let fraction = projection.overflowFraction {
                let busy = projection.window.start.addingTimeInterval(fraction * projection.window.duration)
                let label = Text("+\(projection.overflow)").font(.system(size: 8, weight: .bold)).foregroundStyle(.white)
                let point = CGPoint(x: max(0, x(busy) - 22), y: top + stride * CGFloat(projection.laneCount - 1))
                context.fill(Path(roundedRect: CGRect(origin: point, size: CGSize(width: 24, height: laneHeight)), cornerRadius: 4), with: .color(.black.opacity(0.72)))
                context.draw(label, at: point, anchor: .topLeading)
            }
            if projection.date >= range.start && projection.date < range.end {
                let marker = CGRect(x: markerX - 1, y: top - 1, width: 4, height: size.height - top + 1)
                context.fill(Path(marker), with: .color(.black), style: FillStyle(antialiased: false))
                context.fill(Path(CGRect(x: markerX, y: marker.minY, width: 2, height: marker.height)),
                             with: .color(.white), style: FillStyle(antialiased: false))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(projection.laneCount) event rows. " + projection.visibleEvents.map(\.title).joined(separator: ", "))
    }
}

struct AgendaRow: View {
    let event: CalendarEvent
    let date: Date
    let calendars: [CalendarDescriptor]
    var isLanding = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            RoundedRectangle(cornerRadius: 1)
                .fill(calendarColor)
                .frame(width: isLanding ? 4 : 3)
            VStack(alignment: .leading, spacing: 2) {
                if isLanding {
                    Text(event.start <= date ? "Now" : "Up next")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                Text(event.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Text(Agenda.timeRangeText(for: event))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                if let location = event.location, !location.isEmpty {
                    Text(location)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
        .accessibilityLabel(accessibilityLabel)
    }

    private var calendarColor: Color {
        EventAppearance.color(for: event, calendars: calendars)
    }

    private var accessibilityLabel: String {
        var parts = [event.title, Agenda.timeRangeText(for: event)]
        if let location = event.location, !location.isEmpty { parts.append(location) }
        if isLanding { parts.append(event.start <= date ? "Now" : "Up next") }
        return parts.joined(separator: ", ")
    }
}

struct EventDetailView: View {
    @Environment(\.dismiss) private var dismiss
    let event: CalendarEvent
    let calendars: [CalendarDescriptor]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text(event.title)
                    .font(.system(.title3, design: .rounded, weight: .bold))
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(EventAppearance.color(for: event, calendars: calendars))
                        .frame(width: 4, height: 18)
                    Text(EventAppearance.calendarName(for: event, calendars: calendars))
                        .font(.system(size: 13, weight: .semibold))
                }
                Text(Agenda.dayAndTimeText(for: event))
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                if let location = event.location, !location.isEmpty {
                    Text(location)
                        .font(.system(size: 13))
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let notes = event.notes, !WatchNotes.sanitize(notes).isEmpty {
                    Text(WatchNotes.sanitize(notes))
                        .accessibilityIdentifier("event-notes")
                        .font(.system(size: 13))
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let attendees = event.attendees, !attendees.isEmpty {
                    Text(attendees.count == 1 ? "1 attendee" : "\(attendees.count) attendees")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text(attendees.joined(separator: "\n"))
                        .font(.system(size: 13))
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Button("Back") { dismiss() }
                        .accessibilityIdentifier("event-back")
                    Spacer()
                    NavigationLink("Mode / All", value: ContentRoute.modePicker)
                }
                .font(.caption)
                if let url = event.url {
                    Text(url.absoluteString)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 2)
            .padding(.bottom, 8)
        }
        .background(Color.black)
        .navigationTitle("")
        .modifier(WatchChrome())
        .navigationBarTitleDisplayMode(.inline)
    }
}

enum EventAppearance {
    static func descriptor(for event: CalendarEvent, calendars: [CalendarDescriptor]) -> CalendarDescriptor? {
        guard let id = event.calendarID else { return nil }
        return calendars.first { $0.id == id }
    }

    static func calendarName(for event: CalendarEvent, calendars: [CalendarDescriptor]) -> String {
        event.calendarName ?? descriptor(for: event, calendars: calendars)?.title ?? "Calendar"
    }

    static func color(for event: CalendarEvent, calendars: [CalendarDescriptor]) -> Color {
        let color = EventColors.resolve(event, calendars: calendars)
        return Color(red: color.red, green: color.green, blue: color.blue)
    }
}

/// Plain black section headers live in the same strip as the system clock.
/// LazyVStack supplies the native push-off/replacement behavior at day boundaries.
struct StickyDayHeader: View {
    let day: Date
    let width: CGFloat
    var body: some View {
        let long = StickyDayLayout.text(day: day, screenWidth: Double(width), longWidth: 0)
        let title = StickyDayLayout.text(day: day, screenWidth: Double(width), longWidth: Double(long.count) * 8.3)
        HStack(spacing: 0) {
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .lineLimit(1)
                .frame(width: StickyDayLayout.availableWidth(Double(width)), alignment: .leading)
                .timelineFrame("sticky-\(Int(day.timeIntervalSince1970))")
            Spacer(minLength: 0)
        }
        .padding(.leading, StickyDayLayout.leading)
        .frame(width: width, height: StickyDayLayout.height, alignment: .topLeading)
        .background(Color.black)
        .accessibilityIdentifier("agenda-day-header")
    }
}

struct WatchChrome: ViewModifier {
    func body(content: Content) -> some View {
        if #available(watchOS 26, *) {
            content.toolbarVisibility(.visible, for: .navigationBar)
                .toolbarBackground(.hidden).scrollEdgeEffectHidden(true, for: .all)
        } else {
            content.toolbarBackground(.hidden)
        }
    }
}

struct ClockReservedMask: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path(rect)
        path.addRect(CGRect(x: rect.maxX - StickyDayLayout.clockWidth, y: rect.minY,
                            width: StickyDayLayout.clockWidth, height: StickyDayLayout.height))
        return path
    }
}
