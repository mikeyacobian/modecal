import Foundation
import WatchConnectivity
import WatchKit
import WidgetKit
import OSLog

@MainActor
final class WatchFocusSync: NSObject, WCSessionDelegate {
    static let shared = WatchFocusSync()
    static let didChange = Notification.Name("ModeCal.syncedFocusChanged")
    private let logger = Logger(subsystem: "com.mikeyacobian.modecal.codex", category: "FocusSync")
    private var refreshTasks: [WKWatchConnectivityRefreshBackgroundTask] = []
    private var pendingFlush = false

    func start() {
        DeviceLocationMonitor.watch.start()
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = self
        session.activate()
    }

    func handle(_ task: WKWatchConnectivityRefreshBackgroundTask) {
        refreshTasks.append(task)
        start()
        finishBackgroundTasks()
    }

    private func receive(focusData: Data?, scheduleData: Data?, selectionData: Data?, eventsData: Data?,
                         defaultLocation: Data?, phoneLocation: Data?, watchLocation: Data?) {
        var changed = false
        if let focusData, let payload = try? JSONDecoder().decode(FocusSyncPayload.self, from: focusData),
           SharedSettings.applyFocusPayload(payload) {
            changed = true
            logger.notice("Received Focus context: \(payload.selection?.displayName ?? "none", privacy: .public)")
        }
        if let scheduleData, let payload = try? JSONDecoder().decode(ScheduleSyncPayload.self, from: scheduleData),
           SharedSettings.applySchedulePayload(payload) {
            changed = true
            logger.notice("Received schedule context: \(payload.schedule.summary, privacy: .public)")
        }
        if let selectionData, let payload = try? JSONDecoder().decode(SelectionSyncPayload.self, from: selectionData),
           SharedSettings.applySelectionPayload(payload) { changed = true }
        if let eventsData, let payload = try? JSONDecoder().decode(EventSnapshotPayload.self, from: eventsData),
           SharedSettings.eventSnapshot.map({ $0.updatedAt < payload.updatedAt }) ?? true {
            SharedSettings.eventSnapshot = payload
            changed = true
        }
        if SharedSettings.applyWeatherLocations(defaultData: defaultLocation, phoneData: phoneLocation,
                                                watchData: watchLocation) { changed = true }
        if changed {
            WidgetCenter.shared.reloadAllTimelines()
            NotificationCenter.default.post(name: Self.didChange, object: nil)
        }
    }

    /// Send the current Focus, schedule and membership context to iPhone.
    /// Application context replaces the previous dictionary, so every independently
    /// versioned value is included. Last-write-wins is applied on arrival via updatedAt.
    func flush() {
        guard WCSession.isSupported() else { return }
        start()
        let session = WCSession.default
        guard session.activationState == .activated else {
            pendingFlush = true
            return
        }
        pendingFlush = false
        do {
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
                let mappingBytes = (context[SelectionSyncPayload.contextKey] as? Data)?.count ?? 0
                if data.count + mappingBytes < 48_000 { context[EventSnapshotPayload.contextKey] = data }
            }
            try SharedSettings.encodeWeatherLocations(into: &context)
            try session.updateApplicationContext(context)
            logger.notice("Submitted membership context to iPhone")
        } catch {
            pendingFlush = true
            logger.error("Membership context pending: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func finishBackgroundTasks() {
        guard WCSession.default.activationState == .activated, !WCSession.default.hasContentPending else { return }
        refreshTasks.forEach { $0.setTaskCompletedWithSnapshot(false) }
        refreshTasks.removeAll()
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState,
                             error: (any Error)?) {
        let data = session.receivedApplicationContext[FocusSyncPayload.contextKey] as? Data
        let schedule = session.receivedApplicationContext[ScheduleSyncPayload.contextKey] as? Data
        let selection = session.receivedApplicationContext[SelectionSyncPayload.contextKey] as? Data
        let events = session.receivedApplicationContext[EventSnapshotPayload.contextKey] as? Data
        let defaultLocation = session.receivedApplicationContext[WeatherLocation.defaultContextKey] as? Data
        let phoneLocation = session.receivedApplicationContext[WeatherLocation.phoneContextKey] as? Data
        let watchLocation = session.receivedApplicationContext[WeatherLocation.watchContextKey] as? Data
        Task { @MainActor in
            receive(focusData: data, scheduleData: schedule, selectionData: selection, eventsData: events,
                    defaultLocation: defaultLocation, phoneLocation: phoneLocation, watchLocation: watchLocation)
            if pendingFlush { flush() }
            finishBackgroundTasks()
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        let data = applicationContext[FocusSyncPayload.contextKey] as? Data
        let schedule = applicationContext[ScheduleSyncPayload.contextKey] as? Data
        let selection = applicationContext[SelectionSyncPayload.contextKey] as? Data
        let events = applicationContext[EventSnapshotPayload.contextKey] as? Data
        let defaultLocation = applicationContext[WeatherLocation.defaultContextKey] as? Data
        let phoneLocation = applicationContext[WeatherLocation.phoneContextKey] as? Data
        let watchLocation = applicationContext[WeatherLocation.watchContextKey] as? Data
        Task { @MainActor in
            receive(focusData: data, scheduleData: schedule, selectionData: selection, eventsData: events,
                    defaultLocation: defaultLocation, phoneLocation: phoneLocation, watchLocation: watchLocation)
            finishBackgroundTasks()
        }
    }
}

final class ModeCalWatchDelegate: NSObject, WKApplicationDelegate {
    func handle(_ backgroundTasks: Set<WKRefreshBackgroundTask>) {
        for task in backgroundTasks {
            if let connectivity = task as? WKWatchConnectivityRefreshBackgroundTask {
                WatchFocusSync.shared.handle(connectivity)
            } else {
                task.setTaskCompletedWithSnapshot(false)
            }
        }
    }
}
