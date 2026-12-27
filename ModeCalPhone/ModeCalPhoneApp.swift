import SwiftUI
import UIKit
import AppIntents
import EventKit
import Observation
import MapKit
import CoreLocation

@main
struct ModeCalPhoneApp: App {
    @Environment(\.scenePhase) private var scenePhase
    init() {
        SimulationClock.configure(arguments: ProcessInfo.processInfo.arguments)
        PhoneFocusSync.shared.start()
    }
    var body: some Scene {
        WindowGroup {
            PhoneContentView()
                .task {
                    SimulationClock.configure(arguments: ProcessInfo.processInfo.arguments)
                    await SystemFocus.refresh()
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { Task { await SystemFocus.refresh() } }
                }
        }
    }
}

struct PhoneContentView: View {
    @State private var modes = PhoneModesController()
    @State private var showPicker = false
    @State private var weatherResult: WeatherResult?
    @Environment(\.scenePhase) private var scenePhase
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NavigationLink("Modes") { PhoneModesView(controller: modes) }
                        .accessibilityIdentifier("modes-link")
                }
                if let mode = SharedSettings.focusPayload?.selection?.mode, mode != .automatic {
                    Section {
                        Text(mode.title).accessibilityIdentifier("current-filter")
                    }
                }
                Section {
                    NavigationLink("Default location") { DefaultLocationView() }
                    if let weatherResult {
                        PhoneWeatherAttribution(provider: weatherResult.provider, attribution: weatherResult.attribution)
                    }
                }
            }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(isPresented: $showPicker) { PhoneModesView(controller: modes) }
            .task {
                modes.refresh()
                #if DEBUG && targetEnvironment(simulator)
                showPicker = ProcessInfo.processInfo.arguments.contains("--modes")
                #endif
                weatherResult = await WeatherRepository.shared.refresh(at: .now)
            }
            .onChange(of: scenePhase) { _, phase in if phase == .active { modes.refresh() } }
            .onReceive(NotificationCenter.default.publisher(for: PhoneFocusSync.didChange)) { _ in
                modes.refresh(publishChanges: false)
            }
        }
    }
}

@MainActor @Observable
final class PhoneModesController {
    private let reader = CalendarReader()
    var selection = SharedSettings.runtimeSelection()
    var calendars: [CalendarDescriptor] = []
    var hasAccess = false
    var requesting = false
    var message: String?
    func refresh(publishChanges: Bool = true) {
        selection = SharedSettings.runtimeSelection()
        // Edit existing memberships independently of the active Focus routing.
        selection.defaultRouting = nil
        selection.appliedFocus = nil
        hasAccess = reader.hasFullAccess
        calendars = reader.calendars(selection: selection)
        if publishChanges { publish() }
    }
    private func publish() {
        if selection.demoEnabled { SharedSettings.save(selection); return }
        let snapshot = reader.snapshot(at: .now, selection: selection)
        PhoneFocusSync.shared.applySelection(selection, calendars: calendars, events: snapshot.events)
    }
    func update(_ id: String, group: CalendarGroup, enabled: Bool) {
        selection.set(id, in: group, enabled: enabled, available: calendars)
        publish()
    }
    func requestAccess() async {
        requesting = true
        defer { requesting = false }
        do {
            let granted = try await reader.store.requestFullAccessToEvents()
            message = granted ? nil : "Allow Full Access in Settings → Privacy & Security → Calendars → ModeCal."
        } catch { message = error.localizedDescription }
        refresh()
    }
}

struct PhoneModesView: View {
    @Bindable var controller: PhoneModesController

    var body: some View {
        List {
            Section {
                ForEach([CalendarGroup.work, .family, .everything]) { group in
                    NavigationLink {
                        PhoneCalendarPicker(controller: controller, group: group)
                    } label: {
                        HStack {
                            Text(group.title)
                            Spacer()
                            Text("\(controller.selection.calendarIDs(in: group, available: controller.calendars).intersection(Set(controller.calendars.map(\.id))).count)")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("modes-\(group.rawValue)")
                }
            } footer: {
                Text("Choose calendars for each mode. A calendar can appear in more than one mode. Changes save here and sync to your Watch.")
            }
            if !controller.selection.demoEnabled && !controller.hasAccess { accessSection }
        }
        .navigationTitle("Modes")
        .onAppear { controller.refresh(publishChanges: false) }
    }

    private var accessSection: some View {
        Section {
            Text("ModeCal only reads calendars already on this iPhone. Allow Full Access to choose them.")
            Button(controller.requesting ? "Requesting access…" : "Allow calendar read access") {
                Task { await controller.requestAccess() }
            }
            .disabled(controller.requesting)
            .accessibilityIdentifier("modes-calendar-access")
            Text("Settings → Privacy & Security → Calendars → ModeCal → Full Access")
                .font(.footnote).foregroundStyle(.secondary)
            if let message = controller.message { Text(message).font(.footnote) }
        }
    }
}

struct PhoneCalendarPicker: View {
    @Bindable var controller: PhoneModesController
    let group: CalendarGroup
    private var sources: [String] {
        controller.calendars.map(\.source).reduce(into: [String]()) { result, source in
            if !result.contains(source) { result.append(source) }
        }
    }

    var body: some View {
        List {
            Section {
                Text("Choose any calendars for \(group.title). Membership in other modes stays the same.")
                    .font(.footnote).foregroundStyle(.secondary)
                if !controller.selection.demoEnabled && !controller.hasAccess {
                    Text("ModeCal only reads calendars already on this iPhone. Allow Full Access from Modes, or in Settings → Privacy & Security → Calendars.")
                } else if controller.calendars.isEmpty { Text("No calendars are available on this iPhone.") }
            }
            ForEach(sources, id: \.self) { source in
                Section(source) {
                    ForEach(controller.calendars.filter { $0.source == source }) { calendar in
                        let included = controller.selection.contains(calendar.id, in: group, available: controller.calendars)
                        Button {
                            controller.update(calendar.id, group: group, enabled: !included)
                        } label: {
                            HStack(spacing: 12) {
                                Circle().fill(Color(red: calendar.color.red, green: calendar.color.green, blue: calendar.color.blue))
                                    .frame(width: 12, height: 12).accessibilityHidden(true)
                                Text(calendar.title).foregroundStyle(.primary)
                                Spacer()
                                Image(systemName: included ? "checkmark.square.fill" : "square")
                                    .foregroundStyle(included ? Color.accentColor : Color.secondary)
                                    .font(.title3)
                            }
                            .padding(.vertical, 3)
                        }
                        .accessibilityIdentifier("mode-\(group.rawValue)-calendar-\(calendar.id)")
                        .accessibilityLabel(calendar.title)
                        .accessibilityValue(included ? "Included" : "Excluded")
                    }
                }
            }
        }
        .navigationTitle(group.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}


struct DefaultLocationView: View {
    @State private var current = SharedSettings.loadDefaultLocation()
    @State private var query = ""
    @State private var results: [WeatherLocation] = []
    @State private var message: String?
    @State private var searching = false

    var body: some View {
        List {
            Section {
                Text(current.name)
                    .font(.headline)
                    .accessibilityIdentifier("default-location-name")
                Text(String(format: "%.2f, %.2f", current.latitude, current.longitude))
                    .font(.footnote).foregroundStyle(.secondary)
                    .accessibilityIdentifier("default-location-coordinates")
                Button("Use Boston, MA") {
                    save(WeatherLocation(latitude: 42.36, longitude: -71.06, name: "Boston, MA"))
                }
                .accessibilityIdentifier("default-location-boston")
            } header: {
                Text("Current default")
            }
            Section("Search for a city") {
                TextField("City or place", text: $query)
                    .textInputAutocapitalization(.words)
                    .disableAutocorrection(true)
                    .accessibilityIdentifier("default-location-search")
                    .onSubmit { Task { await search() } }
                Button(searching ? "Searching…" : "Search") { Task { await search() } }
                    .disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || searching)
                    .accessibilityIdentifier("default-location-search-button")
                if let message {
                    Text(message).font(.footnote).foregroundStyle(.secondary)
                }
                ForEach(Array(results.enumerated()), id: \.offset) { _, location in
                    Button {
                        save(location)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(location.name).foregroundStyle(.primary)
                            Text(String(format: "%.2f, %.2f", location.latitude, location.longitude))
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("default-location-result")
                }
            }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .onReceive(NotificationCenter.default.publisher(for: WeatherLocation.didChange)) { _ in
            current = SharedSettings.loadDefaultLocation()
        }
    }

    private func save(_ location: WeatherLocation) {
        var next = location
        next.updatedAt = SyncClock.nextTimestamp(after: SharedSettings.loadDefaultLocation().updatedAt)
        if SharedSettings.applyDefaultLocation(next) {
            current = SharedSettings.loadDefaultLocation()
            SharedSettings.reloadWidgets()
            message = nil
        }
    }

    private func search() async {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        searching = true
        defer { searching = false }
        var found: [WeatherLocation] = []

        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = text
        request.resultTypes = .address
        if let response = try? await MKLocalSearch(request: request).start() {
            found.append(contentsOf: response.mapItems.compactMap(Self.location(from:)))
        }
        if found.isEmpty, let marks = try? await CLGeocoder().geocodeAddressString(text) {
            found.append(contentsOf: marks.compactMap(Self.location(from:)))
        }
        var unique: [WeatherLocation] = []
        for item in found where !unique.contains(where: { $0.name == item.name && abs($0.latitude - item.latitude) < 0.01 }) {
            unique.append(item)
        }
        results = Array(unique.prefix(8))
        message = results.isEmpty ? "No places matched that search." : nil
    }

    private static func location(from item: MKMapItem) -> WeatherLocation? {
        let place = item.placemark
        guard let coordinate = place.location?.coordinate else { return nil }
        return named(coordinate.latitude, coordinate.longitude, locality: place.locality,
                     area: place.administrativeArea, fallback: item.name ?? place.name)
    }

    private static func location(from place: CLPlacemark) -> WeatherLocation? {
        guard let coordinate = place.location?.coordinate else { return nil }
        return named(coordinate.latitude, coordinate.longitude, locality: place.locality,
                     area: place.administrativeArea, fallback: place.name)
    }

    private static func named(_ latitude: Double, _ longitude: Double, locality: String?,
                              area: String?, fallback: String?) -> WeatherLocation? {
        let parts = [locality, area].compactMap { $0 }.filter { !$0.isEmpty }
        let name = parts.isEmpty ? (fallback?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "") : parts.joined(separator: ", ")
        let location = WeatherLocation(latitude: latitude, longitude: longitude, name: name)
        return location.isValid ? location : nil
    }
}

struct PhoneWeatherAttribution: View {
    var provider: WeatherProvider
    var attribution: WeatherAttributionInfo?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        switch provider {
        case .weatherKit:
            VStack(alignment: .leading, spacing: 4) {
                if let data = attribution?.markData(forDarkScheme: colorScheme == .dark),
                   let uiImage = UIImage(data: data) {
                    Image(uiImage: uiImage)
                        .resizable()
                        .scaledToFit()
                        .frame(height: 16)
                        .accessibilityLabel("Apple Weather")
                } else if let url = colorScheme == .dark ? attribution?.combinedMarkDarkURL : attribution?.combinedMarkLightURL {
                    AsyncImage(url: url) { image in
                        image.resizable().scaledToFit()
                    } placeholder: {
                        Text("Apple Weather").font(.footnote).foregroundStyle(.secondary)
                    }
                    .frame(height: 16)
                    .accessibilityLabel("Apple Weather")
                } else {
                    Text("Apple Weather").font(.footnote).foregroundStyle(.secondary)
                }
                Link("Legal", destination: attribution?.legalPageURL ?? WeatherAttributionInfo.legalFallback)
                    .font(.footnote)
            }
        case .openMeteo:
            Link("Open-Meteo weather", destination: URL(string: "https://open-meteo.com/")!)
                .font(.footnote)
        case .sample:
            EmptyView()
        }
    }
}
