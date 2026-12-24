import Foundation
import Observation
import WatchConnectivity
import OSLog

@MainActor @Observable
final class PhoneFocusSync: NSObject, WCSessionDelegate {
    static let shared = PhoneFocusSync()
    static let didChange = Notification.Name("ModeCal.phoneSyncedSelectionChanged")
    var filter = SharedSettings.focusPayload?.selection
    var schedule = SharedSettings.schedule
    var status = "Waiting for watch connection"
    #if DEBUG
    var isDebugPreview = false
    #endif
    private let calendarReader = CalendarReader()
    private var calendarChanges: CalendarChangeObservation?
    private let logger = Logger(subsystem: "com.mikeyacobian.modecal", category: "FocusSync")

    func start() {
        if calendarChanges == nil {
            _ = calendarReader.store
            calendarChanges = CalendarChangeObservation { [weak self] in
                Task { @MainActor in self?.refreshCalendarData() }
            }
        }
        if SharedSettings.loadSchedulePayload() == nil {
            SharedSettings.applySchedulePayload(ScheduleSyncPayload(schedule: .default))
        }
        DeviceLocationMonitor.phone.start()
        guard WCSession.isSupported() else {
            status = "Watch connectivity is unavailable"
            return
        }
        WCSession.default.delegate = self
        if WCSession.default.activationState != .activated { WCSession.default.activate() }
        else { flush() }
    }

    private func refreshCalendarData() {
        let reader = calendarReader
        var selection = SharedSettings.load()
        selection.demoEnabled = false
        selection.defaultRouting = nil
        selection.appliedFocus = nil
        applySelection(selection, calendars: reader.calendars(selection: selection),
                       events: reader.snapshot(at: .now, selection: selection).events)
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    /// Used by the real SetFocusFilterIntent and the labeled Debug hook.
    func apply(_ selection: FocusCalendarSet?) async {
        let payload = FocusSyncPayload(selection: selection)
        SharedSettings.applyFocusPayload(payload)
        self.filter = payload.selection
        SharedSettings.reloadWidgets()
        // Filter activation may occur while the phone app is closed. Refresh the real
        // EventKit catalog/snapshot here so newly selected accounts also reach Watch.
        let reader = calendarReader
        var defaults = SharedSettings.load()
        defaults.demoEnabled = false
        defaults.defaultRouting = nil
        defaults.appliedFocus = nil
        applySelection(defaults, calendars: reader.calendars(selection: defaults),
                       events: reader.snapshot(at: .now, selection: defaults).events)
        NotificationCenter.default.post(name: Self.didChange, object: nil)
        status = "Queued for watch"
        start()
        // Keep perform() alive while the asynchronous WCSession activation finishes.
        // Persisting first also permits retry after a launch, pairing or app install.
        for _ in 0..<50 {
            if WCSession.default.activationState == .activated { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        flush()
    }

    func reconcile(_ selection: FocusCalendarSet?) async {
        #if DEBUG
        guard !isDebugPreview else { return }
        #endif
        if selection == nil || SharedSettings.focusPayload == nil || self.filter != selection {
            await apply(selection)
        } else { start() }
    }

    func applySchedule(_ schedule: ScheduleRule) async {
        guard schedule.isValid else { return }
        SharedSettings.applySchedulePayload(ScheduleSyncPayload(schedule: schedule))
        self.schedule = SharedSettings.schedule
        status = "Schedule queued for watch"
        start()
        for _ in 0..<50 {
            if WCSession.default.activationState == .activated { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        flush()
    }

    func applySelection(_ selection: CalendarSelection, calendars: [CalendarDescriptor], events: [CalendarEvent]) {
        let previous = SharedSettings.loadSelectionPayload()
        if previous?.selection != selection || previous?.calendars != calendars {
            SharedSettings.applySelectionPayload(SelectionSyncPayload(selection: selection, calendars: calendars))
        }
        SharedSettings.eventSnapshot = EventSnapshotPayload.compact(at: .now, events: events, isDemo: selection.demoEnabled)
        SharedSettings.reloadWidgets()
        start()
        flush()
    }

    private func receive(selectionData: Data?, defaultLocation: Data?, phoneLocation: Data?, watchLocation: Data?) {
        var changed = false
        if let selectionData, let payload = try? JSONDecoder().decode(SelectionSyncPayload.self, from: selectionData),
           SharedSettings.applySelectionPayload(payload) {
            changed = true
            status = "Updated from watch"
            logger.notice("Received membership context from watch")
        }
        if SharedSettings.applyWeatherLocations(defaultData: defaultLocation, phoneData: phoneLocation,
                                                watchData: watchLocation) {
            changed = true
            logger.notice("Received weather location context from watch")
        }
        guard changed else { return }
        SharedSettings.reloadWidgets()
        NotificationCenter.default.post(name: Self.didChange, object: nil)
        // Echo the accepted payload so the watch keeps the same last-write-wins timestamp.
        flush()
    }

    private func flush() {
        let session = WCSession.default
        guard session.activationState == .activated else { return }
        guard session.isPaired, session.isWatchAppInstalled else {
            status = "Queued · waiting for paired watch app"
            return
        }
        do {
            // Application context replaces the previous dictionary. Always include
            // every independently versioned value so edits preserve the complete state.
            var context: [String: Any] = [:]
            if let payload = SharedSettings.focusPayload {
                context[FocusSyncPayload.contextKey] = try JSONEncoder().encode(payload)
            }
            if let payload = SharedSettings.loadSchedulePayload() {
                context[ScheduleSyncPayload.contextKey] = try JSONEncoder().encode(payload)
            }
            if let payload = SharedSettings.loadSelectionPayload() {
                context[SelectionSyncPayload.contextKey] = try JSONEncoder().encode(payload)
            }
            if let payload = SharedSettings.eventSnapshot {
                let data = try JSONEncoder().encode(payload)
                // Leave ample headroom below applicationContext's transport limit.
                let mappingBytes = (context[SelectionSyncPayload.contextKey] as? Data)?.count ?? 0
                if data.count + mappingBytes < 48_000 { context[EventSnapshotPayload.contextKey] = data }
            }
            try SharedSettings.encodeWeatherLocations(into: &context)
            try session.updateApplicationContext(context)
            status = "Sent to watch · delivery is managed by watchOS"
            logger.notice("Submitted Focus + schedule context: \(self.filter?.displayName ?? "none", privacy: .public), \(self.schedule.summary, privacy: .public)")
        } catch {
            status = "Queued · \(error.localizedDescription)"
            logger.error("Focus context pending: \(error.localizedDescription, privacy: .public)")
        }
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState,
                             error: (any Error)?) {
        let message = error?.localizedDescription
        let selection = session.receivedApplicationContext[SelectionSyncPayload.contextKey] as? Data
        let defaultLocation = session.receivedApplicationContext[WeatherLocation.defaultContextKey] as? Data
        let phoneLocation = session.receivedApplicationContext[WeatherLocation.phoneContextKey] as? Data
        let watchLocation = session.receivedApplicationContext[WeatherLocation.watchContextKey] as? Data
        Task { @MainActor in
            if let message { status = "Queued · \(message)" }
            receive(selectionData: selection, defaultLocation: defaultLocation,
                    phoneLocation: phoneLocation, watchLocation: watchLocation)
            flush()
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        let selection = applicationContext[SelectionSyncPayload.contextKey] as? Data
        let defaultLocation = applicationContext[WeatherLocation.defaultContextKey] as? Data
        let phoneLocation = applicationContext[WeatherLocation.phoneContextKey] as? Data
        let watchLocation = applicationContext[WeatherLocation.watchContextKey] as? Data
        Task { @MainActor in
            receive(selectionData: selection, defaultLocation: defaultLocation,
                    phoneLocation: phoneLocation, watchLocation: watchLocation)
        }
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in flush() }
    }
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    nonisolated func sessionDidDeactivate(_ session: WCSession) { session.activate() }
}
