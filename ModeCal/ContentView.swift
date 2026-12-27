import EventKit
import SwiftUI
import WatchKit

struct ContentView: View {
    @State private var path: [ContentRoute] = []
    @State private var controller = CalendarController()
    @State private var landingID: String?
    @State private var scrollID: String?
    @State private var scrollRequest = 0
    @Namespace private var modeNamespace
    @AppStorage(ModePeekPolicy.learnedKey) private var learnedModeHold = false
    @State private var shrinkRoute: ContentRoute?
    @State private var peeking = false
    @State private var didAttemptPeek = false
    #if targetEnvironment(simulator)
    @State private var configuredDebugLaunch = false
    @State private var ranModeDebugAction = false
    #endif
    @State private var peekCount = 0
    @State private var hapticCount = 0
    @State private var pressCount = 0
    @State private var shrinkCount = 0
    #if DEBUG && targetEnvironment(simulator)
    @State private var completionEvents: [String] = []
    @State private var completionOnMainThread = true
    @State private var rowActions: [String] = []
    #endif
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        if ProcessInfo.processInfo.arguments.contains("--widget-preview") {
            widgetPreviewRoot
        } else {
        NavigationStack(path: $path) {
            TimelineView(.periodic(from: .now, by: 60)) { context in
                AgendaListView(date: SimulationClock.injectedDate ?? context.date, controller: controller,
                               landingID: landingID, scrollID: scrollID, scrollRequest: scrollRequest,
                               modeNamespace: modeNamespace,
                               timelineHidden: shrinkRoute == .modePicker,
                               peekScale: peeking ? ModeHoldPolicy.shrunkScale : 1,
                               openModes: beginSelector)
            }
            .navigationDestination(for: ContentRoute.self) { route in
                switch route {
                case .modePicker:
                    WatchModePicker(controller: controller, modeNamespace: modeNamespace,
                                    shrinkingGroup: shrinkingGroup, rowAction: handleModeRow)
                case .picker(let group):
                    CalendarPickerView(controller: controller, group: group)
                case .event(let id):
                    if let event = controller.events.first(where: {
                        $0.id == id && CalendarResolution.resolve(at: SimulationClock.now, settings: controller.display,
                            focus: controller.focus, schedule: controller.schedule, selection: controller.selection).includes($0)
                    }) {
                        EventDetailView(event: event, calendars: controller.calendars)
                    } else {
                        Text("This event is no longer available.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .onOpenURL { url in
                applyOpenURL(url)
            }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .modifier(WatchChrome())
            .task {
                #if targetEnvironment(simulator)
                let arguments = ProcessInfo.processInfo.arguments
                // Navigation reappears after a picker dismissal. Fixture injection
                // represents a launch, not a new Focus activation on each return.
                let shouldApplyDebugLaunch = !configuredDebugLaunch
                configuredDebugLaunch = true
                if shouldApplyDebugLaunch {
                    SimulationClock.configure(arguments: arguments)
                    SharedSettings.reloadWidgets()
                }
                #endif
                controller.refresh()
                pruneLandingID()
                #if targetEnvironment(simulator)
                if shouldApplyDebugLaunch {
                if let index = arguments.firstIndex(of: "--debug-selection-payload"), arguments.indices.contains(index + 1),
                   let data = arguments[index + 1].data(using: .utf8),
                   let payload = try? JSONDecoder().decode(SelectionSyncPayload.self, from: data) {
                    SharedSettings.applySelectionPayload(payload)
                    controller.refresh()
                }

                if arguments.contains("--open-mode-picker") { path = [.modePicker] }
                if let index = arguments.firstIndex(of: "--picker-group"), arguments.indices.contains(index + 1),
                   let group = CalendarGroup(rawValue: arguments[index + 1]) {
                    path = [.modePicker, .picker(group)]
                }
                // Simulator smoke tests use the same temporary override as the picker.
                // Demo data is session-only, configured by SimulationClock.
                if let index = arguments.firstIndex(of: "--display-group"), arguments.indices.contains(index + 1),
                   let group = CalendarGroup(rawValue: arguments[index + 1]) {
                    controller.setGroup(group)
                }
                if let index = arguments.firstIndex(of: "--preview-focus"), arguments.indices.contains(index + 1),
                   let preview = FocusPreview(rawValue: arguments[index + 1]) {
                    controller.setFocusPreview(preview)
                }
                applyAgendaLaunchArguments(arguments)
                }
                #endif
                await controller.refreshServices()
                #if targetEnvironment(simulator)
                if shouldApplyDebugLaunch { applyAgendaLaunchArguments(ProcessInfo.processInfo.arguments) }
                #endif
                await playPeekIfNeeded()
                #if DEBUG && targetEnvironment(simulator)
                // A fixture spans native pushes; the root view's task is
                // cancelled when it disappears, so keep this test sequence alive.
                Task { @MainActor in await runModeDebugAction() }
                #endif
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    DeviceLocationMonitor.watch.refresh()
                    controller.refresh()
                    pruneLandingID()
                    Task { await controller.refreshServices() }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged)) { _ in
                controller.refresh()
                pruneLandingID()
            }
            .onReceive(NotificationCenter.default.publisher(for: WatchFocusSync.didChange)) { _ in
                controller.refresh()
                pruneLandingID()
                Task { await controller.refreshServices() }
            }
            .onReceive(NotificationCenter.default.publisher(for: WeatherLocation.didChange)) { _ in
                Task { await controller.refreshServices() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
                controller.refresh()
                pruneLandingID()
            }
            .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in
                controller.refresh()
                pruneLandingID()
            }
        }
        .overlay { modeTransitionOverlay }
        }
    }

    private var widgetPreviewRoot: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            widgetPreview(at: SimulationClock.injectedDate ?? context.date)
        }
        .task {
            SimulationClock.configure(arguments: ProcessInfo.processInfo.arguments)
            SharedSettings.reloadWidgets()
            controller.refresh()
            await controller.refreshServices()
        }
    }

    private func widgetPreview(at date: Date) -> some View {
        let projection = TimelineProjection(date: date, events: controller.events, settings: controller.display,
                                            focus: controller.focus, schedule: controller.schedule, selection: controller.selection)
        return CalendarTimelineView(projection: projection, isDemo: controller.isDemo, compact: true,
                                    weather: controller.weather, weatherProvider: controller.weatherProvider,
                                    weatherAttribution: controller.weatherAttribution)
            .frame(width: 170, height: 84)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .background(Color.black)
    }

    private func pruneLandingID() {
        guard let id = landingID else { return }
        let visible = Agenda.events(at: SimulationClock.now, in: controller.events,
                                    settings: controller.display, focus: controller.focus,
                                    schedule: controller.schedule, selection: controller.selection)
        if !visible.contains(where: { $0.id == id }) {
            landingID = nil
        }
    }

    private func applyOpenURL(_ url: URL) {
        if url.host == "groups" {
            path = [.modePicker]
            return
        }
        guard AgendaLink.isAgenda(url) else { return }
        path = []
        scrollID = nil
        landingID = AgendaLink.eventID(from: url)
        scrollRequest += 1
    }

    private func applyAgendaLaunchArguments(_ arguments: [String]) {
        let date = SimulationClock.injectedDate ?? SimulationClock.now
        let landing = Agenda.landing(at: date, in: controller.events, settings: controller.display,
                                     focus: controller.focus, schedule: controller.schedule,
                                     selection: controller.selection)
        if arguments.contains("--widget-open"), landing != nil {
            applyOpenURL(AgendaLink.url(at: date, events: controller.events, settings: controller.display,
                                        focus: controller.focus, schedule: controller.schedule,
                                        selection: controller.selection))
        }
        if arguments.contains("--open-event-detail"), let id = landing?.id {
            path = [.event(id)]
        }
        if let index = arguments.firstIndex(of: "--agenda-scroll"), arguments.indices.contains(index + 1) {
            let token = arguments[index + 1]
            let visible = Agenda.events(at: date, in: controller.events, settings: controller.display,
                                        focus: controller.focus, schedule: controller.schedule,
                                        selection: controller.selection)
            let sections = Agenda.sections(at: date, in: visible)
            if token == "tomorrow" {
                scrollID = sections.first(where: { $0.title == "Tomorrow" })?.events.first?.id
            } else if let event = visible.first(where: { $0.title == token || $0.id.hasSuffix(token) }) {
                scrollID = event.id
            }
            if scrollID != nil { scrollRequest += 1 }
        }
    }

    private var shrinkingGroup: CalendarGroup? {
        if case .picker(let group) = shrinkRoute { return group }
        return nil
    }

    @MainActor private func beginSelector() {
        guard path.isEmpty, shrinkRoute == nil else { return }
        learnedModeHold = true // Only a successful real hold teaches the gesture.
        peeking = false
        completeHold(to: .modePicker)
    }

    @MainActor private func beginEditor(_ group: CalendarGroup) {
        guard group != .automatic, shrinkRoute == nil else { return }
        completeHold(to: .picker(group))
    }

    @MainActor private func completeHold(to route: ContentRoute) {
        let sourcePath = path
        // One synchronous completion owns both effects. The haptic is requested
        // on the main thread before any spring, sleep, or cancellable task.
        ModeHoldCompletion.perform(haptic: {
            #if DEBUG && targetEnvironment(simulator)
            // Native regression fixtures count requests without repeatedly
            // playing the simulator's tactile/audio preview.
            let args = ProcessInfo.processInfo.arguments
            let suppressPlayback = args.contains("--debug-suppress-haptic-playback")
                || ProcessInfo.processInfo.environment["MODECAL_SUPPRESS_HAPTICS"] == "1"
            if !suppressPlayback { WKInterfaceDevice.current().play(.start) }
            #else
            WKInterfaceDevice.current().play(.start)
            #endif
            hapticCount += 1
            #if DEBUG && targetEnvironment(simulator)
            completionEvents.append("haptic")
            completionOnMainThread = completionOnMainThread && Thread.isMainThread
            #endif
        }, transition: {
            #if DEBUG && targetEnvironment(simulator)
            completionEvents.append("transition")
            #endif
            shrinkCount += 1
            withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) { shrinkRoute = route }
        })
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(340))
            guard shrinkRoute == route else { return }
            // Native back may leave the source during the bridge. Never append
            // an editor onto the agenda without its selector underneath it.
            guard path == sourcePath else { shrinkRoute = nil; return }
            // The shared-geometry bridge has already animated the actual surface.
            // Push a regular native destination so back always unwinds one level.
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                path.append(route)
                shrinkRoute = nil
            }
            #if DEBUG && targetEnvironment(simulator)
            writeModeDebugReport()
            #endif
        }
    }

    @MainActor private func handleModeRow(_ group: CalendarGroup, _ action: ModeRowAction) {
        guard shrinkRoute == nil else { return }
        #if DEBUG && targetEnvironment(simulator)
        rowActions.append("\(action == .tap ? "tap" : "hold"):\(group.rawValue)")
        #endif
        ModeRowInteraction.perform(action, allowsEditor: group != .automatic,
            choose: { chooseMode(group) }, openEditor: { beginEditor(group) })
    }

    private func chooseMode(_ group: CalendarGroup) {
        landingID = nil
        controller.setGroup(group)
        path = []
        #if DEBUG && targetEnvironment(simulator)
        writeModeDebugReport()
        #endif
    }

    @ViewBuilder private var modeTransitionOverlay: some View {
        if shrinkRoute == .modePicker || peeking {
            VStack(spacing: 5) {
                if !peeking {
                    NativeScrollingTimeline(date: SimulationClock.now, controller: controller)
                        .frame(width: 132)
                        .matchedGeometryEffect(id: "timeline-mode", in: modeNamespace)
                        .padding(.top, 30)
                } else { Spacer(minLength: 110) }
                modePreviewRows
                    .opacity(peeking ? 0.88 : 1)
                    .background(Color.black)
                Spacer(minLength: 0)
            }
            .background(peeking ? Color.clear : Color.black)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .transition(.opacity)
        } else if let group = shrinkingGroup {
            VStack(spacing: 5) {
                Text(group.title).font(.caption.weight(.semibold))
                    .frame(width: 132, height: 28)
                    .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                    .matchedGeometryEffect(id: "mode-\(group.rawValue)", in: modeNamespace)
                    .padding(.top, 30)
                CalendarPickerView(controller: controller, group: group)
            }
            .background(Color.black)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .transition(.opacity)
        }
    }

    private var modePreviewRows: some View {
        VStack(spacing: 3) {
            ForEach([CalendarGroup.automatic] + CalendarGroup.modes) { group in
                Text(group == .automatic ? "All" : group.title)
                    .font(.caption.weight(.medium))
                    .frame(maxWidth: .infinity, minHeight: 25, alignment: .leading)
                    .padding(.horizontal, 14)
                    .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 11))
            }
        }
        .padding(.horizontal, 10)
        .scaleEffect(peeking ? 0.88 : 1)
    }

    private func playPeekIfNeeded() async {
        guard !didAttemptPeek else { return }
        didAttemptPeek = true
        var force = false
        #if DEBUG && targetEnvironment(simulator)
        let args = ProcessInfo.processInfo.arguments
        if ModePeekPolicy.resetRequested(arguments: args) { learnedModeHold = false }
        force = ModePeekPolicy.forceRequested(arguments: args)
        if args.contains("--debug-mode-peek-disable") { return }
        #endif
        guard path.isEmpty, ModePeekPolicy.shouldPeek(learned: learnedModeHold, force: force) else { return }
        try? await Task.sleep(for: .milliseconds(650))
        guard !Task.isCancelled, path.isEmpty, shrinkRoute == nil, !learnedModeHold || force else { return }
        peekCount += 1
        withAnimation(.spring(response: 0.4, dampingFraction: 0.86)) { peeking = true }
        var duration = 650
        #if DEBUG && targetEnvironment(simulator)
        if args.contains("--debug-mode-peek-capture") { duration = 2200 }
        #endif
        #if DEBUG && targetEnvironment(simulator)
        if args.contains("--debug-mode-peek-capture") {
            try? await Task.sleep(for: .milliseconds(250))
            writeModeDebugReport()
        }
        #endif
        try? await Task.sleep(for: .milliseconds(duration))
        withAnimation(.spring(response: 0.42, dampingFraction: 0.72)) { peeking = false }
        // Completing the silent animation deliberately does not set AppStorage.
    }

    #if DEBUG && targetEnvironment(simulator)
    private func runModeDebugAction() async {
        guard !ranModeDebugAction else { return }
        ranModeDebugAction = true
        let args = ProcessInfo.processInfo.arguments
        try? await Task.sleep(for: .milliseconds(800))
        if let i = args.firstIndex(of: "--debug-mode-action"), args.indices.contains(i + 1) {
            let action = args[i + 1]
            if action == "timeline-flick" {
                var attempt = ModeHoldAttempt()
                attempt.start(at: 0)
                pressCount += 1
                attempt.recordMovement(distance: ModeHoldPolicy.maximumDistance + 1)
                if attempt.complete(at: ModeHoldPolicy.minimumDuration) { beginSelector() }
            } else {
                pressCount += 1
                try? await Task.sleep(for: .seconds(ModeHoldPolicy.minimumDuration))
                beginSelector()
                try? await Task.sleep(for: .milliseconds(500))
                if action.hasPrefix("tap-"), let group = CalendarGroup(rawValue: String(action.dropFirst(4))) {
                    handleModeRow(group, .tap)
                } else if action.hasPrefix("row-hold-") || action == "edit-work" || action == "back-editor" {
                    let token = action.hasPrefix("row-hold-") ? String(action.dropFirst(9)) : "work"
                    if let group = CalendarGroup(rawValue: token) {
                        pressCount += 1
                        handleModeRow(group, .hold)
                        try? await Task.sleep(for: .milliseconds(500))
                        if action == "edit-work", let item = controller.calendars.first {
                            let included = controller.selection.membershipIDs(in: .work).contains(item.id)
                            controller.update(item.id, in: .work, enabled: !included)
                        }
                        if action == "back-editor" { path.removeLast() }
                    }
                } else if action == "back-selector" { path.removeLast() }
            }
        }
        try? await Task.sleep(for: .milliseconds(500))
        writeModeDebugReport()
    }

    private func writeModeDebugReport() {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "--debug-mode-report"), args.indices.contains(i + 1) else { return }
        let date = SimulationClock.now
        let projection = TimelineProjection(date: date, events: controller.events, settings: controller.display,
            focus: controller.focus, schedule: controller.schedule, selection: controller.selection)
        let agenda = Agenda.events(at: date, in: controller.events, settings: controller.display,
            focus: controller.focus, schedule: controller.schedule, selection: controller.selection)
        let resolution = CalendarResolution.resolve(at: date, settings: controller.display,
            focus: controller.focus, schedule: controller.schedule, selection: controller.selection)
        var savedSelection = SharedSettings.loadSelectionPayload()?.selection ?? CalendarSelection()
        savedSelection.demoEnabled = controller.selection.demoEnabled
        let routes = path.map { route -> String in
            switch route {
            case .modePicker: "modePicker"
            case .picker(let group): "picker:\(group.rawValue)"
            case .event(let id): "event-\(id)"
            }
        }
        let values: [String: Any] = ["path": routes, "learned": learnedModeHold, "peekCount": peekCount, "peeking": peeking,
            "hapticCount": hapticCount, "pressCount": pressCount, "shrinkCount": shrinkCount,
            "completionEvents": completionEvents, "completionOnMainThread": completionOnMainThread,
            "rowActions": rowActions,
            "modeCalendarDots": Dictionary(uniqueKeysWithValues: ([CalendarGroup.automatic] + CalendarGroup.modes).map { group in
                (group.rawValue, controller.selection.memberCalendars(in: group, available: controller.calendars).map { calendar in
                    ["id": calendar.id, "color": ["red": calendar.color.red, "green": calendar.color.green, "blue": calendar.color.blue]] as [String: Any]
                })
            }),
            "minimumDuration": ModeHoldPolicy.minimumDuration, "maximumDistance": ModeHoldPolicy.maximumDistance,
            "agendaEventIDs": agenda.map(\.id).sorted(), "timelineEventIDs": projection.visibleEvents.map(\.id).sorted(),
            "agendaOverlapEventIDs": agenda.filter { $0.start < projection.window.end && $0.end > date }.map(\.id).sorted(),
            "timelineCalendarIDs": projection.calendarIDs.sorted(), "agendaCalendarIDs": resolution.calendarIDs.sorted(),
            "selectionWorkIDs": controller.selection.membershipIDs(in: .work).sorted(),
            "selectionPayloadWorkIDs": savedSelection.membershipIDs(in: .work).sorted(),
            "selectedGroup": SharedSettings.watchOverride?.rawValue ?? "none"]
        if let data = try? JSONSerialization.data(withJSONObject: values, options: [.prettyPrinted, .sortedKeys]) {
            let folder = URL.documentsDirectory
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? data.write(to: folder.appendingPathComponent(args[i + 1]), options: .atomic)
        }
    }
    #endif
}

/// A temporary display choice over the existing mode memberships.
struct WatchModePicker: View {
    @Bindable var controller: CalendarController
    let modeNamespace: Namespace.ID
    var shrinkingGroup: CalendarGroup?
    let rowAction: (CalendarGroup, ModeRowAction) -> Void

    var body: some View {
        ScrollViewReader { proxy in
        List {
            ModePickerRow(group: .automatic,
                          calendars: controller.selection.memberCalendars(in: .automatic, available: controller.calendars),
                          action: { rowAction(.automatic, $0) })
                .listRowInsets(EdgeInsets())
                .timelineFrame("mode-picker-all")
                .id(CalendarGroup.automatic)
            ForEach(CalendarGroup.modes) { group in
                if shrinkingGroup == group {
                    Color.clear.frame(height: 44)
                } else {
                    ModePickerRow(group: group,
                                  calendars: controller.selection.memberCalendars(in: group, available: controller.calendars),
                                  action: { rowAction(group, $0) })
                        .listRowInsets(EdgeInsets())
                        .matchedGeometryEffect(id: "mode-\(group.rawValue)", in: modeNamespace)
                        .id(group)
                }
            }
        }
        .listStyle(.plain)
        .environment(\.defaultMinListRowHeight, 44)
        .navigationTitle("")
        .modifier(WatchChrome())
        #if DEBUG && targetEnvironment(simulator)
        .task {
            if ProcessInfo.processInfo.arguments.contains("--debug-mode-selector-bottom") {
                try? await Task.sleep(for: .milliseconds(500))
                // Position the actual native List for the small-Watch capture.
                proxy.scrollTo(CalendarGroup.everything, anchor: .bottom)
            }
        }
        #endif
        }
    }
}

/// A plain native Button receives every short touch, including the color dots.
/// The simultaneous hold never makes its failure a prerequisite for the tap.
private struct ModePickerRow: View {
    let group: CalendarGroup
    let calendars: [CalendarDescriptor]
    let action: (ModeRowAction) -> Void
    @State private var touchState = ModeRowTouchState()

    var body: some View {
        let base = Group {
            if group == .automatic {
                button
            } else {
                button
                    .simultaneousGesture(
                        LongPressGesture(minimumDuration: ModeHoldPolicy.minimumDuration,
                                         maximumDistance: ModeHoldPolicy.maximumDistance)
                            .onEnded { _ in
                                if let resolved = touchState.holdSucceeded(allowsEditor: true) {
                                    action(resolved)
                                }
                            }
                    )
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(group == .automatic ? "All" : group.title)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { action(.tap) }
        .accessibilityIdentifier("watch-mode-\(group == .automatic ? "all" : group.rawValue)")
        .onDisappear { touchState.reset() }

        if group == .automatic {
            base
        } else {
            base.accessibilityAction(named: Text("Edit calendars")) { action(.hold) }
        }
    }

    private var button: some View {
        Button(action: activateFromShortTouch) { label }
            .buttonStyle(.plain)
    }

    private func activateFromShortTouch() {
        if let resolved = touchState.buttonActivated() { action(resolved) }
    }

    private var label: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(group == .automatic ? "All" : group.title)
                .font(.callout.weight(.medium))
                .timelineFrame("mode-title-\(group.rawValue)")
            if !calendars.isEmpty {
                ModeCalendarDots(group: group, calendars: calendars)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// Membership colors only: no calendar titles or secondary text. Adaptive cells
/// wrap additional calendars while preserving 8pt dots even on the 42mm Watch.
private struct ModeCalendarDots: View {
    let group: CalendarGroup
    let calendars: [CalendarDescriptor]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 8, maximum: 8), spacing: 5)],
                  alignment: .leading, spacing: 5) {
            ForEach(calendars) { calendar in
                Circle()
                    .fill(Color(red: calendar.color.red, green: calendar.color.green, blue: calendar.color.blue))
                    .frame(width: 8, height: 8)
                    .timelineFrame("mode-dot-\(group.rawValue)-\(calendar.id)")
            }
        }
        .timelineFrame("mode-dots-\(group.rawValue)")
        .accessibilityHidden(true)
    }
}

/// A simultaneous hold leaves the native scroll recognizer free to begin immediately.
/// Any motion beyond 8pt fails the system long press; no drag/offset is intercepted.
struct ModeHoldSurface: ViewModifier {
    let completed: () -> Void

    func body(content: Content) -> some View {
        content
            .simultaneousGesture(
                LongPressGesture(minimumDuration: ModeHoldPolicy.minimumDuration,
                                 maximumDistance: ModeHoldPolicy.maximumDistance)
                    // onEnded is the recognized-success callback. Failed/moved
                    // gestures never end; do not add a second Bool gate here.
                    .onEnded { _ in completed() }
            )
    }
}

struct CalendarPickerView: View {
    @Bindable var controller: CalendarController
    let group: CalendarGroup

    var body: some View {
        List {
            if !controller.selection.demoEnabled && !controller.hasAccess {
                Section {
                    WatchCalendarAccessSection(controller: controller)
                }
            } else if controller.calendars.isEmpty {
                Section {
                    Text("No calendars are available on this Watch.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            ForEach(Array(Set(controller.calendars.map(\.source))).sorted(), id: \.self) { source in
                Section(source) {
                    ForEach(controller.calendars.filter { $0.source == source }) { calendar in
                        let included = controller.selection.membershipIDs(in: group).contains(calendar.id)
                        Button {
                            controller.update(calendar.id, in: group, enabled: !included)
                        } label: {
                            HStack {
                                Circle().fill(Color(red: calendar.color.red, green: calendar.color.green, blue: calendar.color.blue))
                                    .frame(width: 8, height: 8)
                                    .accessibilityHidden(true)
                                Text(calendar.title).font(.caption)
                                Spacer()
                                Image(systemName: included ? "checkmark.square.fill" : "square")
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("mode-\(group.rawValue)-calendar-\(calendar.id)")
                        .accessibilityLabel(calendar.title)
                        .accessibilityValue(included ? "Included" : "Excluded")
                    }
                }
            }
        }
        .navigationTitle("")
        .modifier(WatchChrome())
    }
}

struct WatchCalendarAccessSection: View {
    let controller: CalendarController

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("ModeCal only reads calendars already on this device.")
                .font(.caption2)
                .foregroundStyle(.secondary)
            if controller.accessState != .denied {
                Button(controller.isRequesting ? "Requesting access…" : "Allow calendar access") {
                    Task { await controller.requestAccess() }
                }
                .disabled(controller.isRequesting)
                .accessibilityIdentifier("watch-calendar-access")
            }
            if let errorMessage = controller.errorMessage {
                Text(errorMessage)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else if controller.accessState == .denied {
                Text("Allow Full Access in Settings → Privacy & Security → Calendars.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

#Preview("Watch overview") {
    ContentView()
}
