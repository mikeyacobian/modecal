import SwiftUI

@main
struct ModeCalApp: App {
    @WKApplicationDelegateAdaptor(ModeCalWatchDelegate.self) private var delegate

    init() {
        SimulationClock.configure(arguments: ProcessInfo.processInfo.arguments)
        WatchFocusSync.shared.start()
    }

    var body: some Scene {
        WindowGroup {
            #if DEBUG && targetEnvironment(simulator)
            ContentView()
                .modifier(AlwaysOnContent())
                .coordinateSpace(name: "timeline-test")
                .onPreferenceChange(TimelineTextFrames.self) { frames in
                    guard let index = ProcessInfo.processInfo.arguments.firstIndex(of: "--debug-frame-report"),
                          ProcessInfo.processInfo.arguments.indices.contains(index + 1) else { return }
                    let values = frames.mapValues { ["x": $0.minX, "y": $0.minY, "width": $0.width, "height": $0.height] }
                    if let data = try? JSONSerialization.data(withJSONObject: values, options: [.prettyPrinted, .sortedKeys]) {
                        let url = URL.documentsDirectory.appending(path: ProcessInfo.processInfo.arguments[index + 1])
                        try? data.write(to: url, options: .atomic)
                    }
                }
                .transformEnvironment(\.isLuminanceReduced) { reduced in
                    if ProcessInfo.processInfo.arguments.contains("--debug-aod") { reduced = true }
                }
                // Reproduce the system privacy environment independently of luminance for regression captures.
                .redacted(reason: ProcessInfo.processInfo.arguments.contains("--debug-system-privacy") ? .privacy : [])
                .transformEnvironment(\.dynamicTypeSize) { size in
                    if ProcessInfo.processInfo.arguments.contains("--debug-large-type") { size = .accessibility5 }
                }
            #else
            ContentView()
                .modifier(AlwaysOnContent())
            #endif
        }
    }
}
