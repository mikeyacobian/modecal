import SwiftUI

enum ContentRoute: Hashable {
    case modePicker, picker(CalendarGroup), event(String)
}

struct AgendaListView: View {
    let date: Date
    let controller: CalendarController
    var landingID: String?
    var scrollID: String? = nil
    var scrollRequest: Int = 0
    var widget: CalendarGroup = .automatic
    let modeNamespace: Namespace.ID
    var timelineHidden = false
    var peekScale = 1.0
    let openModes: () -> Void
    @State private var scrollPolicy = AgendaScrollPolicy()

    private var visible: [CalendarEvent] {
        Agenda.events(at: date, in: controller.events, widget: widget, settings: controller.display,
                      focus: controller.focus, schedule: controller.schedule, selection: controller.selection)
    }

    private var sections: [Agenda.Section] {
        Agenda.sections(at: date, in: visible)
    }

    private var resolvedLandingID: String? {
        Agenda.resolvedLandingID(requested: landingID, in: visible, at: date)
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
                                emptyAgendaState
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
                        if !sections.isEmpty && !controller.selection.demoEnabled && !controller.hasAccess {
                            WatchCalendarAccessSection(controller: controller)
                                .padding(12)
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
                .onAppear { scrollIfNeeded(proxy, to: targetID) }
                .onChange(of: targetID) { _, newValue in scrollIfNeeded(proxy, to: newValue) }
                .onChange(of: scrollRequest) { _, _ in scrollIfNeeded(proxy, to: targetID) }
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

    @ViewBuilder private var emptyAgendaState: some View {
        let state = WatchCalendarEmptyState.resolve(
            isDemo: controller.selection.demoEnabled,
            access: controller.accessState,
            hasCalendars: !controller.calendars.isEmpty,
            hasSelectedCalendars: !controller.selection.unionCalendarIDs.isEmpty
        )
        switch state {
        case .needsAccess, .accessDenied:
            WatchCalendarAccessSection(controller: controller)
                .padding(12)
        case .noCalendars:
            Text("No calendars are available on this Watch.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(12)
        case .noSelectedCalendars:
            Text("No calendars selected.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(12)
        case .noUpcomingEvents:
            Text("No upcoming events")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(12)
        }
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
                    .accessibilityAction(named: Text("Change mode"), openModes)
            }
            if timelineHidden {
                Color.clear.frame(height: 87)
            } else {
                NativeScrollingTimeline(date: date, controller: controller, widget: widget, openModes: openModes)
                    .matchedGeometryEffect(id: "timeline-mode", in: modeNamespace)
                    .scaleEffect(peekScale, anchor: .top)
                    .modifier(ModeHoldSurface(completed: openModes))
            }
        }
        .padding(.vertical, 2)
    }

    private func scrollIfNeeded(_ proxy: ScrollViewProxy, to id: String?) {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("--agenda-top") { return }
        #endif
        guard let target = scrollPolicy.targetToScroll(targetID: id, requestID: scrollRequest) else { return }
        DispatchQueue.main.async {
            proxy.scrollTo(target, anchor: .center)
        }
    }
}

/// A native, non-paging horizontal scroll surface embedded in the vertical agenda.
/// The crown stays with the parent because the chart never becomes focusable.
struct NativeScrollingTimeline: View {
    let date: Date
    let controller: CalendarController
    var widget: CalendarGroup = .automatic
    var openModes: (() -> Void)? = nil
    @State private var cache: TimelineLayoutCache?
    @State private var browsing = TimelineScrollWindow()
    @State private var rendered: TimelineProjection?
    @State private var layoutIndex = -1
    @State private var ready = false
    @State private var scrollSync = TimelineScrollSyncState()
    @State private var settleTask: Task<Void, Never>?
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
                        let visibleWindow = browsing.isFollowingNow ? projection.window : browsing.window(now: date)
                        ScrollView(.horizontal, showsIndicators: false) {
                            ZStack(alignment: .topLeading) {
                                TimelineLaneCanvas(projection: projection, range: cache.range,
                                                   visibleWindow: visibleWindow, viewportWidth: width,
                                                   openModes: openModes)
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
                        .modifier(TimelineNativeOffsetReader(
                            viewportX: geometry.frame(in: .global).minX,
                            onOffset: { offset in
                                offsetObservation.latest = offset
                                offsetObservation.width = width
                                observe(offset: offset, width: width, cache: cache)
                            },
                            onInteractionBegan: {
                                settleTask?.cancel()
                                settleTask = nil
                                scrollSync.userInteractionBegan()
                            },
                            onAnimating: {
                                scrollSync.recordProgrammaticScrollPhaseActive()
                            },
                            onIdle: {
                                guard ready else { return }
                                let activeWidth = width > 0 ? width : offsetObservation.width
                                guard activeWidth > 0 else { return }
                                let widthPoints = Double(activeWidth)
                                var probe = TimelineScrollWindow()
                                probe.observe(offset: Double(offsetObservation.latest), width: widthPoints, now: date)
                                if scrollSync.handleScrollIdle(
                                    observedStart: probe.start ?? offsetObservation.start,
                                    liveStart: cache.live.window.start,
                                    width: widthPoints,
                                    isFollowingNow: browsing.isFollowingNow) {
                                    settleTask?.cancel()
                                    settleTask = nil
                                    observe(offset: offsetObservation.latest, width: activeWidth, cache: cache)
                                }
                            }
                        ))
                        .accessibilityIdentifier("timeline-native-scroll")
                        .task(id: cache.generation) {
                            offsetObservation.width = width
                            // Reposition only on first layout, a midnight rollover, or a
                            // new live hour. A minute tick while browsing must not interrupt coasting.
                            let firstLayout = positionedRangeStart == nil
                            let rangeChanged = positionedRangeStart != cache.range.start
                            let liveChanged = positionedLiveStart != cache.live.window.start
                            if firstLayout || rangeChanged || (browsing.isFollowingNow && liveChanged) {
                                settleTask?.cancel()
                                settleTask = nil
                                ready = false
                                try? await Task.sleep(for: .milliseconds(100))
                                guard !Task.isCancelled else { return }
                                let target = browsing.isFollowingNow ? cache.live.window.start : browsing.window(now: date).start
                                let targetID = browsing.isFollowingNow ? "timeline-now" : "timeline-current"
                                let token = scrollSync.beginProgrammaticScroll(to: target, now: date,
                                                                               uptime: ProcessInfo.processInfo.systemUptime)
                                ready = true
                                proxy.scrollTo(targetID, anchor: .leading)
                                await settleProgrammaticScroll(proxy: proxy, targetID: targetID, token: token,
                                                               width: width, cache: cache, retryIfStuck: true)
                            }
                            guard !Task.isCancelled else { return }
                            positionedRangeStart = cache.range.start
                            positionedLiveStart = cache.live.window.start
                            observe(offset: offsetObservation.latest, width: width, cache: cache)
                            #if DEBUG && targetEnvironment(simulator)
                            if !debugPositionApplied, let debugStart {
                                debugPositionApplied = true
                                settleTask?.cancel()
                                settleTask = nil
                                scrollSync.userInteractionBegan()
                                browsing.start = debugStart
                                proxy.scrollTo("timeline-debug", anchor: .leading)
                                try? await Task.sleep(for: .milliseconds(150))
                                observe(offset: offsetObservation.latest, width: width, cache: cache)
                                if ProcessInfo.processInfo.arguments.contains("--debug-timeline-return-now") {
                                    returnToNow(proxy, cache: cache, width: width)
                                }
                            }
                            #endif
                        }
                        .onDisappear {
                            settleTask?.cancel()
                            settleTask = nil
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
                    } else if controller.weatherProvider != .sample {
                        WeatherAttributionMark(provider: controller.weatherProvider,
                                               attribution: controller.weatherAttribution, height: 8)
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
                if !browsing.isFollowingNow && controller.weatherProvider != .sample {
                    HStack {
                        WeatherAttributionMark(provider: controller.weatherProvider,
                                               attribution: controller.weatherAttribution, height: 8)
                        Spacer(minLength: 0)
                    }
                }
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

    private func returnToNow(_ proxy: ScrollViewProxy, cache: TimelineLayoutCache, width: CGFloat? = nil) {
        settleTask?.cancel()
        browsing.returnToNow()
        rendered = cache.live
        layoutIndex = -1
        let targetWidth = width ?? offsetObservation.width
        let token = scrollSync.beginProgrammaticScroll(to: cache.live.window.start, now: date,
                                                       uptime: ProcessInfo.processInfo.systemUptime)
        proxy.scrollTo("timeline-now", anchor: .leading)
        settleTask = Task { @MainActor in
            await settleProgrammaticScroll(proxy: proxy, targetID: "timeline-now", token: token,
                                           width: targetWidth, cache: cache, retryIfStuck: true)
        }
    }

    private func settleProgrammaticScroll(proxy: ScrollViewProxy, targetID: String, token: UInt64,
                                          width: CGFloat, cache: TimelineLayoutCache,
                                          retryIfStuck: Bool) async {
        var lastOffset = offsetObservation.latest
        var stableChecks = 0
        var retried = false
        for step in 0..<12 {
            try? await Task.sleep(for: .milliseconds(50))
            guard !Task.isCancelled, scrollSync.token == token else { return }
            guard scrollSync.pendingTarget != nil else { return }
            let currentOffset = offsetObservation.latest
            let activeWidth = width > 0 ? width : offsetObservation.width
            let widthPoints = Double(activeWidth)
            if abs(currentOffset - lastOffset) < 0.5 {
                stableChecks += 1
            } else {
                stableChecks = 0
                lastOffset = currentOffset
            }
            var probe = TimelineScrollWindow()
            if activeWidth > 0 {
                probe.observe(offset: Double(currentOffset), width: widthPoints, now: date)
            }
            if retryIfStuck && !retried && step >= 2 && stableChecks >= 2,
               let observed = probe.start, activeWidth > 0,
               !scrollSync.isNearTarget(observedStart: observed, width: widthPoints) {
                retried = true
                stableChecks = 0
                proxy.scrollTo(targetID, anchor: .leading)
                continue
            }
            if stableChecks >= 3, activeWidth > 0,
               scrollSync.shouldSettleStableOffset(expectedToken: token,
                                                   observedStart: probe.start,
                                                   width: widthPoints,
                                                   uptime: ProcessInfo.processInfo.systemUptime) {
                break
            }
        }
        guard !Task.isCancelled, scrollSync.token == token else { return }
        guard scrollSync.pendingTarget != nil else { return }
        let activeWidth = width > 0 ? width : offsetObservation.width
        let widthPoints = Double(activeWidth)
        var settled = TimelineScrollWindow()
        if activeWidth > 0 {
            settled.observe(offset: Double(offsetObservation.latest), width: widthPoints, now: date)
        }
        scrollSync.finishProgrammaticScroll(expectedToken: token,
                                            observedStart: settled.start,
                                            liveStart: cache.live.window.start,
                                            width: widthPoints,
                                            isFollowingNow: browsing.isFollowingNow)
        if activeWidth > 0 {
            observe(offset: offsetObservation.latest, width: activeWidth, cache: cache)
        }
    }

    private func observe(offset: CGFloat, width: CGFloat, cache: TimelineLayoutCache) {
        guard ready, width > 0 else { return }
        let widthPoints = Double(width)
        var observed = TimelineScrollWindow()
        observed.observe(offset: Double(offset), width: widthPoints, now: date)
        guard let start = observed.start else { return }
        offsetObservation.start = start
        offsetObservation.width = width
        let uptime = ProcessInfo.processInfo.systemUptime
        guard scrollSync.shouldAccept(observedStart: start, liveStart: cache.live.window.start,
                                      width: widthPoints, uptime: uptime,
                                      isFollowingNow: browsing.isFollowingNow) else { return }
        if browsing.isFollowingNow && scrollSync.hasDriftedFromLive(observedStart: start,
                                                                    liveStart: cache.live.window.start,
                                                                    width: widthPoints) {
            scrollSync.clearLiveAnchor()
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
    let onOffset: (CGFloat) -> Void
    let onInteractionBegan: () -> Void
    let onAnimating: () -> Void
    let onIdle: () -> Void
    @ViewBuilder func body(content: Content) -> some View {
        if #available(watchOS 11.0, *) {
            content
                .onScrollGeometryChange(for: CGFloat.self) { geometry in
                    geometry.contentOffset.x + geometry.contentInsets.leading
                } action: { _, offset in onOffset(offset) }
                .onScrollPhaseChange { _, newPhase in
                    switch newPhase {
                    case .tracking, .interacting:
                        onInteractionBegan()
                    case .animating:
                        onAnimating()
                    case .idle:
                        onIdle()
                    default:
                        break
                    }
                }
        } else {
            content.onPreferenceChange(TimelineNativeOffset.self) { contentX in
                onOffset(viewportX - contentX)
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
    let visibleWindow: DateInterval
    let viewportWidth: CGFloat
    var openModes: (() -> Void)? = nil

    private var accessibilitySummary: String {
        let titles = projection.visibleEvents.map(\.title).joined(separator: ", ")
        if titles.isEmpty { return "Timeline. No upcoming events" }
        let rows = projection.laneCount == 1 ? "1 event row" : "\(projection.laneCount) event rows"
        return "\(rows). \(titles)"
    }

    var body: some View {
        let canvas = Canvas { context, size in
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
            let visibleLeft = x(max(range.start, visibleWindow.start))
            let visibleRight = x(min(range.end, visibleWindow.end))
            let showsMarkerInViewport = projection.date >= visibleWindow.start && projection.date < visibleWindow.end
            for bar in projection.bars {
                let left = x(max(range.start, bar.event.start))
                let width = max(2, x(min(range.end, bar.event.end)) - left - 1)
                let rect = CGRect(x: left, y: top + CGFloat(bar.lane) * stride, width: width, height: laneHeight)
                let rgb = EventColors.resolve(bar.event)
                context.fill(Path(roundedRect: rect, cornerRadius: 2),
                    with: .color(Color(red: rgb.red, green: rgb.green, blue: rgb.blue)))
                if let placement = EventBarLabel.placement(
                    barLeft: Double(left), barRight: Double(left + width),
                    visibleLeft: Double(visibleLeft), visibleRight: Double(visibleRight),
                    markerX: showsMarkerInViewport ? Double(markerX) : nil
                ) {
                    let title = EventBarLabel.text(for: bar.event.title, width: placement.width, fontSize: Double(fontSize))
                    if !title.isEmpty {
                        let text = Text(verbatim: title)
                            .font(.system(size: fontSize, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.black)
                        let clipRect = rect.insetBy(dx: 1, dy: 0).intersection(
                            CGRect(x: CGFloat(placement.x), y: rect.minY, width: CGFloat(placement.width), height: rect.height)
                        )
                        if !clipRect.isNull && clipRect.width > 0 {
                            var labelContext = context
                            labelContext.clip(to: Path(clipRect))
                            labelContext.draw(text, at: CGPoint(x: CGFloat(placement.x), y: rect.midY), anchor: .leading)
                        }
                    }
                }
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
        .accessibilityLabel(accessibilitySummary)

        if let openModes {
            canvas.accessibilityAction(named: Text("Change mode"), openModes)
        } else {
            canvas
        }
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
