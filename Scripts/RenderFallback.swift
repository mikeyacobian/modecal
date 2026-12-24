// Renders the production SwiftUI view with ImageRenderer, without CoreSimulator.
// These are layout checks, not Xcode WidgetKit canvas snapshots.
import AppKit
import SwiftUI
import WidgetKit

@main
struct RenderFallback {
    @MainActor
    static func main() throws {
        let output = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "screenshots")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for (name, hour, minute, privacy, accented) in [
            ("work-hours", 13, 10, false, false),
            ("evening", 17, 40, false, false),
            ("privacy", 13, 10, true, false),
            ("accented", 17, 40, false, true)
        ] {
            let date = DemoData.date(hour: hour, minute: minute)
            let view = CalendarTimelineView(
                projection: TimelineProjection(date: date, events: DemoData.events(on: date)), isDemo: true, compact: true)
                .environment(\.colorScheme, .dark)
                .environment(\.widgetRenderingMode, accented ? .accented : .fullColor)
                .redacted(reason: privacy ? .privacy : [])
                .frame(width: 171, height: 54)
                .background(.black)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 3
            guard let cgImage = renderer.cgImage else { fatalError("ImageRenderer returned no image") }
            let bitmap = NSBitmapImageRep(cgImage: cgImage)
            guard let data = bitmap.representation(using: .png, properties: [:]) else { fatalError("PNG encoding failed") }
            let path = output.appendingPathComponent("\(name).png")
            try data.write(to: path)
            print("Rendered \(path.path)")
        }
    }
}
