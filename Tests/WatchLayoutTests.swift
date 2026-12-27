import AppKit
import SwiftUI
import WidgetKit

/// Renders the production views and measures their real SwiftUI bounds.
/// Native watchOS frame checks complement these host-side render tests.
@main
struct WatchLayoutTests {
    @MainActor static func main() throws {
        _ = NSApplication.shared
        var count = 0
        func check(_ condition: @autoclosure () -> Bool, _ message: String) {
            precondition(condition(), message)
            count += 1
            print("PASS: \(message)")
        }
        let calendar = Calendar.current
        let monday = DemoData.date(hour: 18, minute: 15)
        let wednesday = calendar.date(byAdding: .day, value: 2, to: monday)!
        let event = CalendarEvent(id: "haircut", title: "Haircut appointment - Main Street Barber…",
                                  start: monday.addingTimeInterval(-900), end: monday.addingTimeInterval(2700), set: .family)
        let projection = TimelineProjection(date: monday, events: [event], settings: DisplaySettings(group: .everything))

        for width in [176.0, 195.0, 224.0] {
            for size in [DynamicTypeSize.small, .accessibility5] {
                for (date, mode) in [(monday, "Everything"), (wednesday, "Everything including a long calendar name")] {
                    var frames: [String: CGRect] = [:]
                    let plotHeight: CGFloat = width < 180 ? 64 : (width < 200 ? 84 : 96)
                    let card = VStack(alignment: .leading, spacing: 6) {
                        WatchDayHeader(date: date, modeName: mode)
                        CalendarTimelineView(projection: projection, showsModeHeader: false, plotHeightOverride: plotHeight)
                    }
                    .coordinateSpace(name: "timeline-test")
                    .onPreferenceChange(TimelineTextFrames.self) { frames = $0.filter { ["day", "mode", "date", "selected"].contains($0.key) } }
                    .environment(\.dynamicTypeSize, size)
                    .frame(width: width)
                    let host = NSHostingView(rootView: card)
                    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 600),
                                          styleMask: [], backing: .buffered, defer: false)
                    window.contentView = host
                    host.layoutSubtreeIfNeeded()
                    RunLoop.main.run(until: Date().addingTimeInterval(0.03))
                    host.layoutSubtreeIfNeeded()
                    let context = "\(Int(width))pt \(size) \(mode)"
                    check(Set(frames.keys) == ["day", "mode", "date", "selected"], "Measured all four text frames: \(context)")
                    let bounds = Array(frames.values)
                    check(bounds.indices.allSatisfy { a in bounds.indices.allSatisfy { b in
                        a == b || !bounds[a].intersects(bounds[b])
                    } }, "Day, mode, date and selected title never intersect: \(context)")
                    check(bounds.allSatisfy { $0.minX >= -0.5 && $0.maxX <= width + 0.5 && $0.height > 0 },
                          "All text remains within the card: \(context)")
                    check(frames["selected"]!.minY >= frames["day"]!.maxY + plotHeight,
                          "Selected title follows a complete plot: \(context)")
                    window.contentView = nil
                }
            }
        }

        // Render the production weather row, not a test facsimile. The compact
        // preview is 170pt wide. Native frame reports give app widths 159/183pt
        // and agenda widths 167/191pt on 42/49mm. Wider widths retain coverage too.
        // Wide and negative temperatures must stay complete at the nominal font.
        let weatherProjection = TimelineProjection(date: monday, events: [], settings: DisplaySettings(group: .everything))
        let weatherDates = WeatherAxis.dates(in: weatherProjection.window)
        let temperatures = [43.0, -15, 105, -105]
        let weatherFixture = WeatherForecast(fetchedAt: monday, hours: zip(weatherDates, temperatures).enumerated().map { index, pair in
            HourlyWeather(date: pair.0, fahrenheit: pair.1, code: index % 2 == 0 ? 0 : 2, isDay: false)
        })
        for compact in [true, false] {
            let metrics = TimelineWeatherRowMetrics(compact: compact)
            let oldWordHeight: CGFloat = compact ? 10 : 35
            let oldTemperatureSize: CGFloat = compact ? 8 : 11
            check(metrics.rowHeight > oldWordHeight && metrics.temperatureSize > oldTemperatureSize,
                  "Weather row and nominal temperatures are larger than the word row, compact=\(compact)")
            // R19's single-line row used approximately 8pt temperature text and
            // word-sized symbols; these explicit floors prevent that small look.
            check(metrics.iconSize >= (compact ? 13 : 15) && metrics.temperatureSize >= (compact ? 12 : 13),
                  "Weather icons and temperatures have glanceable R25 minimum sizes, compact=\(compact)")
            for width: CGFloat in (compact ? [167, 170, 191] : [159, 176, 183, 224]) {
                for renderingMode in [WidgetRenderingMode.fullColor, .accented] {
                    var frames: [String: CGRect] = [:]
                    let card = CalendarTimelineView(projection: weatherProjection, compact: compact, showsModeHeader: false,
                                                    weather: weatherFixture)
                        .coordinateSpace(name: "timeline-test")
                        .onPreferenceChange(TimelineTextFrames.self) { frames = $0 }
                        .environment(\.widgetRenderingMode, renderingMode)
                        .environment(\.colorScheme, .dark)
                        .frame(width: width, height: compact ? 69 : 160, alignment: .topLeading)
                    let host = NSHostingView(rootView: card)
                    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 200),
                                          styleMask: [], backing: .buffered, defer: false)
                    window.contentView = host
                    host.layoutSubtreeIfNeeded()
                    RunLoop.main.run(until: Date().addingTimeInterval(0.03))
                    host.layoutSubtreeIfNeeded()
                    let context = "\(Int(width))pt compact=\(compact) mode=\(renderingMode)"
                    for index in 0..<weatherDates.count {
                        let keys = ["weather-row-\(index)", "weather-hour-\(index)", "weather-icon-\(index)", "weather-temperature-\(index)"]
                        check(keys.allSatisfy { frames[$0] != nil }, "Production weather row exposes hour, SF Symbol and temperature geometry: \(context), column=\(index)")
                        let row = frames[keys[0]]!, hour = frames[keys[1]]!, icon = frames[keys[2]]!, temperature = frames[keys[3]]!
                        let left = width * CGFloat(index) / 4, right = width * CGFloat(index + 1) / 4
                        check([hour, icon, temperature].allSatisfy { $0.minX >= left - 0.5 && $0.maxX <= right + 0.5 && $0.height > 0 },
                              "Hour, icon and complete \(weatherFixture.hours[index].temperature) temperature stay in their own column: \(context), column=\(index), bounds=\([hour, icon, temperature]) expected=\(left)...\(right)")
                        let primaryOrder = hour.maxY <= min(icon.minY, temperature.minY) + 0.5 && icon.maxX <= temperature.minX + 0.5
                        let fallbackOrder = hour.maxX <= icon.minX + 0.5 && max(hour.maxY, icon.maxY) <= temperature.minY + 0.5
                        check(primaryOrder || fallbackOrder,
                              "Weather layout preserves hour then icon then temperature in either fitting arrangement: \(context), column=\(index)")
                        let contents = [hour, icon, temperature]
                        check(contents.indices.allSatisfy { a in contents.indices.allSatisfy { b in
                            a == b || !contents[a].insetBy(dx: 0.25, dy: 0.25).intersects(contents[b].insetBy(dx: 0.25, dy: 0.25))
                        } }, "Hour, weather icon and temperature never intersect: \(context), column=\(index)")
                        check(row.height >= metrics.rowHeight - 0.5 && contents.allSatisfy { $0.minY >= row.minY - 0.5 && $0.maxY <= row.maxY + 0.5 },
                              "The larger weather row contains the complete icon and temperature: \(context), column=\(index)")
                        check(icon.height >= metrics.iconSize - 0.5,
                              "Rendered SF Symbol retains its glanceable height: \(context), column=\(index)")
                        let naturalText = NSHostingView(rootView: Text(weatherFixture.hours[index].temperature)
                            .font(.system(size: metrics.temperatureSize, weight: .medium))
                            .monospacedDigit().fixedSize())
                        let naturalSize = naturalText.fittingSize
                        check(temperature.width >= naturalSize.width - 0.5 && temperature.height >= naturalSize.height - 0.5,
                              "Temperature \(weatherFixture.hours[index].temperature) keeps its full nominal-size intrinsic text bounds without truncation: \(context)")
                    }
                    // All pixels in this event-free timeline must stay neutral,
                    // including the SF Symbols in the accented environment.
                    let renderer = ImageRenderer(content: card)
                    renderer.scale = 2
                    let bitmap = NSBitmapImageRep(cgImage: renderer.cgImage!)
                    var weatherInk = 0, coloredPixels = 0
                    for y in 0..<min(bitmap.pixelsHigh, Int(metrics.rowHeight * 2)) {
                        for x in 0..<bitmap.pixelsWide {
                            let color = bitmap.colorAt(x: x, y: y)!.usingColorSpace(.deviceRGB)!
                            let high = max(color.redComponent, color.greenComponent, color.blueComponent)
                            let low = min(color.redComponent, color.greenComponent, color.blueComponent)
                            if high > 0.1 { weatherInk += 1 }
                            if high - low > 0.02 { coloredPixels += 1 }
                        }
                    }
                    check(weatherInk > 200 && coloredPixels == 0,
                          "Weather glyphs actually render as neutral template content without a fixed hue: \(context)")
                    window.contentView = nil
                }
            }
        }

        var fallbackFrames: [String: CGRect] = [:]
        let fallbackHeader = WatchDayHeader(date: monday, modeName: "")
            .coordinateSpace(name: "timeline-test")
            .onPreferenceChange(TimelineTextFrames.self) { fallbackFrames = $0 }
            .frame(width: 195)
        let fallbackHost = NSHostingView(rootView: fallbackHeader)
        let fallbackWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 195, height: 100),
                                      styleMask: [], backing: .buffered, defer: false)
        fallbackWindow.contentView = fallbackHost
        fallbackHost.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        fallbackHost.layoutSubtreeIfNeeded()
        check(Set(fallbackFrames.keys) == ["day", "date"], "Union fallback header renders date and day with no mode frame")
        fallbackWindow.contentView = nil
        var fallbackSelection = CalendarSelection(demoEnabled: true)
        fallbackSelection.defaultRouting = true
        let fallbackProjection = TimelineProjection(date: monday, events: [], selection: fallbackSelection)
        func compactFallbackPixels(showsHeader: Bool, provider: WeatherProvider) -> [UInt8] {
            let view = CalendarTimelineView(projection: fallbackProjection, compact: true, showsModeHeader: showsHeader,
                                            weather: DemoWeather.forecast(at: monday), weatherProvider: provider)
                .frame(width: 195, height: 64)
                .background(Color.black)
                .environment(\.colorScheme, .dark)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let bitmap = NSBitmapImageRep(cgImage: renderer.cgImage!)
            return (0..<bitmap.pixelsHigh).flatMap { row in
                Array(UnsafeBufferPointer(start: bitmap.bitmapData! + row * bitmap.bytesPerRow,
                                          count: bitmap.pixelsWide * bitmap.samplesPerPixel))
            }
        }
        for provider in [WeatherProvider.sample, .weatherKit, .openMeteo] {
            let fallbackWithHeader = compactFallbackPixels(showsHeader: true, provider: provider)
            let fallbackWithoutHeader = compactFallbackPixels(showsHeader: false, provider: provider)
            check(fallbackWithHeader.count == fallbackWithoutHeader.count
                  && zip(fallbackWithHeader, fallbackWithoutHeader).allSatisfy { abs(Int($0.0) - Int($0.1)) <= 1 },
                  "Compact widget union fallback consumes no mode header row with \(provider)")
        }
        let sampleFallback = compactFallbackPixels(showsHeader: true, provider: .sample)
        let attributedFallback = compactFallbackPixels(showsHeader: true, provider: .weatherKit)
        check(zip(sampleFallback, attributedFallback).filter { abs(Int($0.0) - Int($0.1)) > 1 }.count > 20,
              "Compact WeatherKit union fallback retains visible Apple Weather attribution")
        let openMeteoFallback = compactFallbackPixels(showsHeader: true, provider: .openMeteo)
        check(zip(sampleFallback, openMeteoFallback).filter { abs(Int($0.0) - Int($0.1)) > 1 }.count > 20,
              "Compact Open-Meteo union fallback retains visible Open-Meteo attribution")

        for provider in [WeatherProvider.weatherKit, .openMeteo] {
            var compactFrames: [String: CGRect] = [:]
            let compactAttributed = CalendarTimelineView(
                projection: fallbackProjection, compact: true, showsModeHeader: true,
                weather: DemoWeather.forecast(at: monday), weatherProvider: provider)
                .coordinateSpace(name: "timeline-test")
                .onPreferenceChange(TimelineTextFrames.self) { compactFrames = $0 }
                .frame(width: 195, height: 64)
                .background(Color.black)
                .environment(\.colorScheme, .dark)
            let compactHost = NSHostingView(rootView: compactAttributed)
            let compactWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 195, height: 64),
                                         styleMask: [], backing: .buffered, defer: false)
            compactWindow.contentView = compactHost
            compactHost.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            compactHost.layoutSubtreeIfNeeded()
            check(compactFrames["compact-plot"] != nil && compactFrames["weather-attribution"] != nil,
                  "Compact \(provider) layout exposes plot and attribution footer frames")
            if let plotFrame = compactFrames["compact-plot"], let attrFrame = compactFrames["weather-attribution"] {
                check(attrFrame.minY >= plotFrame.maxY - 0.5 && !plotFrame.insetBy(dx: 0, dy: 0.5).intersects(attrFrame),
                      "Compact \(provider) attribution footer sits below the plot without overlapping bottom-right events")
            }
            compactWindow.contentView = nil
        }

        let markRep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 20, pixelsHigh: 8,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let solidWhite = NSColor(deviceRed: 1, green: 1, blue: 1, alpha: 1)
        for y in 0..<8 {
            for x in 0..<20 {
                markRep.setColor(solidWhite, atX: x, y: y)
            }
        }
        let markPNG = markRep.representation(using: .png, properties: [:])!
        let cachedAttribution = WeatherAttributionInfo(
            legalPageURL: WeatherAttributionInfo.legalFallback,
            combinedMarkLightURL: URL(string: "https://example.com/light.png")!,
            combinedMarkDarkURL: URL(string: "https://example.com/dark.png")!,
            combinedMarkDarkData: markPNG)
        let markView = WeatherAttributionMark(provider: .weatherKit, attribution: cachedAttribution, height: 8)
            .frame(width: 40, height: 10)
            .background(Color.black)
            .environment(\.colorScheme, .dark)
        let markRenderer = ImageRenderer(content: markView)
        markRenderer.scale = 2
        let markBitmap = NSBitmapImageRep(cgImage: markRenderer.cgImage!)
        var litMarkPixels = 0
        for y in 0..<markBitmap.pixelsHigh {
            for x in 0..<markBitmap.pixelsWide {
                let pixel = markBitmap.colorAt(x: x, y: y)!.usingColorSpace(.deviceRGB)!
                if pixel.redComponent > 0.9 && pixel.greenComponent > 0.9 && pixel.blueComponent > 0.9 {
                    litMarkPixels += 1
                }
            }
        }
        check(litMarkPixels > 50, "WeatherAttributionMark renders cached dark mark PNG synchronously without AsyncImage")

        for compact in [false, true] {
            func render(dim: Bool, privacy: Bool) -> NSBitmapImageRep {
                let view = CalendarTimelineView(projection: projection, compact: compact, showsModeHeader: false,
                                                weather: DemoWeather.forecast(at: monday))
                    .frame(width: 195, height: compact ? 64 : 145)
                    .modifier(AlwaysOnContent())
                    .redacted(reason: privacy ? .privacy : [])
                    .environment(\.isLuminanceReduced, dim)
                    .environment(\.colorScheme, .dark)
                    .background(Color.black)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                return NSBitmapImageRep(cgImage: renderer.cgImage!)
            }
            let normal = render(dim: false, privacy: false)
            let privateNormal = render(dim: false, privacy: true)
            let dimmed = render(dim: true, privacy: false)
            let privateDimmed = render(dim: true, privacy: true)
            func pixels(_ bitmap: NSBitmapImageRep) -> [UInt8] {
                // Core Graphics aligns scanlines; padding bytes are not image pixels.
                (0..<bitmap.pixelsHigh).flatMap { row in
                    Array(UnsafeBufferPointer(start: bitmap.bitmapData! + row * bitmap.bytesPerRow,
                                              count: bitmap.pixelsWide * bitmap.samplesPerPixel))
                }
            }
            func samePixels(_ a: [UInt8], _ b: [UInt8]) -> Bool {
                // ImageRenderer's opacity pass can round a channel by one code
                // value between identical renders (observed at two pixels).
                // Compare every channel; geometry/content differences still fail.
                a.count == b.count && zip(a, b).allSatisfy { abs(Int($0.0) - Int($0.1)) <= 1 }
            }
            let full = pixels(normal), reduced = pixels(dimmed)
            check(samePixels(full, pixels(privateNormal)), "Privacy never replaces timeline content, compact=\(compact)")
            check(samePixels(reduced, pixels(privateDimmed)), "AOD plus privacy keeps identical event bars, titles, weather and grid, compact=\(compact)")
            check(full != reduced, "Wrist-down actually dims the rendered timeline, compact=\(compact)")
            var fullLit = 0, dimLit = 0, fullEnergy = 0, dimEnergy = 0
            for y in 0..<normal.pixelsHigh {
                for x in 0..<normal.pixelsWide {
                    let a = normal.colorAt(x: x, y: y)!.usingColorSpace(.deviceRGB)!
                    let b = dimmed.colorAt(x: x, y: y)!.usingColorSpace(.deviceRGB)!
                    let av = Int((a.redComponent + a.greenComponent + a.blueComponent) * 255)
                    let bv = Int((b.redComponent + b.greenComponent + b.blueComponent) * 255)
                    if av > 12 { fullLit += 1 }
                    if bv > 12 { dimLit += 1 }
                    fullEnergy += av; dimEnergy += bv
                }
            }
            check(dimLit > fullLit * 9 / 10 && dimEnergy < fullEnergy && dimEnergy > fullEnergy / 2,
                  "AOD retains the same lit shapes with modest dimming, compact=\(compact)")
        }
        // Render the production shared timeline at the reported 11:27 PM clock.
        // Inspect every marker row, including both ends and the surrounding pixels:
        // a triangle, round cap, glow, or flared overlay changes these rectangles.
        var midnightCalendar = Calendar(identifier: .gregorian)
        midnightCalendar.timeZone = TimeZone(identifier: "America/New_York")!
        let lateNight = midnightCalendar.date(from: DateComponents(year: 2026, month: 11, day: 23, hour: 23, minute: 27))!
        let markerProjection = TimelineProjection(date: lateNight, events: [], calendar: midnightCalendar,
                                                  settings: DisplaySettings(group: .everything))
        for width in [176.0, 224.0] {
            for compact in [true, false] {
                let height: CGFloat = compact ? 64 : 145
                let view = CalendarTimelineView(projection: markerProjection, compact: compact, showsModeHeader: false,
                                                weather: DemoWeather.forecast(at: lateNight, calendar: midnightCalendar))
                    .frame(width: width, height: height, alignment: .top)
                    .padding(8)
                    .background(Color.black)
                    .environment(\.colorScheme, .dark)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                let bitmap = NSBitmapImageRep(cgImage: renderer.cgImage!)
                let markerX = min(width - 2, max(1, width * markerProjection.nowFraction))
                let centerX = Int(((8 + markerX + 1) * 2).rounded(.down))
                let weatherTop = TimelineWeatherRowMetrics(compact: compact).rowHeight
                let top = Int((8 + weatherTop - 1) * 2)
                let markerHeight = (compact ? 64.0 - weatherTop - 1 + 2 : 101.0 - weatherTop - 2 + 2)
                let bottom = top + Int(markerHeight * 2)
                func isWhite(_ x: Int, _ y: Int) -> Bool {
                    let pixel = bitmap.colorAt(x: x, y: y)!.usingColorSpace(.deviceRGB)!
                    return min(pixel.redComponent, pixel.greenComponent, pixel.blueComponent) > 0.98
                }
                func whiteColumns(at y: Int) -> [Int] {
                    ((centerX - 6)...(centerX + 6)).filter { isWhite($0, y) }
                }
                let bodyColumns = whiteColumns(at: (top + bottom) / 2)
                let context = "\(Int(width))pt compact=\(compact)"
                check(bodyColumns.count == 4, "Now marker is exactly a 2pt white line: \(context)")
                check((top..<bottom).allSatisfy { whiteColumns(at: $0) == bodyColumns },
                      "Now marker keeps constant width along its entire height: \(context)")
                check(whiteColumns(at: top) == bodyColumns && whiteColumns(at: top - 1).isEmpty,
                      "Now marker has a flat top with no triangle or flare: \(context)")
                check(whiteColumns(at: bottom - 1) == bodyColumns && whiteColumns(at: bottom).isEmpty,
                      "Now marker has a flat bottom with no cap: \(context)")
            }
        }
        // Inspect actual renderer pixels, including a refreshed color and demo colors.
        for (name, rgb) in [("real purple", CalendarColor(red: 0.72, green: 0.18, blue: 0.83)),
                            ("store-changed red", CalendarColor(red: 0.91, green: 0.23, blue: 0.11)),
                            ("demo calendar", DemoData.meetings.color)] {
            var coloredEvent = event
            coloredEvent.calendarID = "fixture-calendar"
            coloredEvent.calendarColor = rgb
            let coloredProjection = TimelineProjection(date: monday, events: [coloredEvent], settings: DisplaySettings(group: .everything),
                                                       selection: CalendarSelection(everythingIDs: ["fixture-calendar"]))
            for compact in [true, false] {
                let view = CalendarTimelineView(projection: coloredProjection, compact: compact, showsModeHeader: false)
                    .frame(width: 195, height: compact ? 64 : 145)
                    .background(Color.black)
                    .environment(\.colorScheme, .dark)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                let bitmap = NSBitmapImageRep(cgImage: renderer.cgImage!)
                var matchingPixels = 0
                for y in 0..<bitmap.pixelsHigh {
                    for x in 0..<bitmap.pixelsWide {
                        let pixel = bitmap.colorAt(x: x, y: y)!
                        if abs(pixel.redComponent-rgb.red) < 0.015 && abs(pixel.greenComponent-rgb.green) < 0.015 && abs(pixel.blueComponent-rgb.blue) < 0.015 { matchingPixels += 1 }
                    }
                }
                check(matchingPixels > 300, "Renderer paints exact \(name) RGB in event bars, compact=\(compact)")
            }
        }
        print("All \(count) Watch layout/render checks passed.")
    }
}
