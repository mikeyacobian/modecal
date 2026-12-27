import SwiftUI
import WidgetKit
#if os(watchOS)
import WatchKit
#endif
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Wrist-down preserves calendar content. Only luminance changes; placeholder
/// redaction used by WidgetKit's loading/gallery state still works normally.
struct AlwaysOnContent: ViewModifier {
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @Environment(\.redactionReasons) private var redactionReasons

    func body(content: Content) -> some View {
        content
            .environment(\.redactionReasons, redactionReasons.subtracting(.privacy))
            .opacity(isLuminanceReduced ? 0.65 : 1)
    }
}

/// Each text owns its measured height. The metadata row stacks at large type
/// sizes or for long mode names, and the weekday can grow vertically.
struct WatchDayHeader: View {
    let date: Date
    let modeName: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if !modeName.isEmpty { mode.fixedSize() }
                    Spacer(minLength: 0)
                    dateLabel.fixedSize()
                }
                VStack(alignment: .leading, spacing: 3) {
                    if !modeName.isEmpty { mode }
                    dateLabel
                }
            }
            Text(date, format: .dateTime.weekday(.wide))
                .font(.system(.title3, design: .rounded, weight: .bold))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("timeline-day")
                .timelineFrame("day")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var mode: some View {
        Text(modeName)
            .font(.caption2.weight(.semibold))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("timeline-mode")
            .timelineFrame("mode")
    }

    private var dateLabel: some View {
        Text(date, format: .dateTime.month(.abbreviated).day())
            .font(.caption2)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("timeline-date")
            .timelineFrame("date")
    }
}

// Geometry preferences let render tests assert the actual SwiftUI text bounds.
struct TimelineTextFrames: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

extension View {
    func timelineFrame(_ name: String) -> some View {
        background(GeometryReader { geometry in
            Color.clear.preference(key: TimelineTextFrames.self,
                                   value: [name: geometry.frame(in: .named("timeline-test"))])
        })
    }
}

/// One filled rectangle and its straight side keylines. Drawing the marker in
/// one clipped canvas prevents inherited stroke caps, joins, or overlay effects
/// from creating a flare at either end in the widget or the app preview.
struct TimelineNowMarker: View {
    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black),
                         style: FillStyle(antialiased: false))
            context.fill(Path(CGRect(x: 1, y: 0, width: 2, height: size.height)), with: .color(.white),
                         style: FillStyle(antialiased: false))
        }
        .frame(width: 4)
        .clipped(antialiased: false)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Shared weather strip sizing, in points. The hour sits above the symbol and
/// temperature so even a narrow complication column has room for both.
struct TimelineWeatherRowMetrics {
    let compact: Bool
    var rowHeight: CGFloat { compact ? 31 : 40 }
    var iconSize: CGFloat { compact ? 13 : 15 }
    var temperatureSize: CGFloat { compact ? 12 : 13 }
    var hourSize: CGFloat { compact ? 8 : 10 }
}

/// Used by the real accessoryRectangular widget and the app's live overview.
struct CalendarTimelineView: View {
    let projection: TimelineProjection
    var isDemo = false
    var compact = false
    var showsModeHeader = true
    var plotHeightOverride: CGFloat? = nil
    var weather: WeatherForecast? = nil
    var weatherProvider: WeatherProvider = .sample
    var weatherAttribution: WeatherAttributionInfo? = nil
    @Environment(\.redactionReasons) private var redactionReasons
    @Environment(\.widgetRenderingMode) private var renderingMode

    private var isRedacted: Bool { redactionReasons.contains(.placeholder) }
    private var weatherMetrics: TimelineWeatherRowMetrics { TimelineWeatherRowMetrics(compact: compact) }
    private var plotTop: CGFloat { weatherMetrics.rowHeight }
    private var appPlotHeight: CGFloat {
        if let plotHeightOverride { return plotHeightOverride }
        #if os(watchOS)
        // Keep the previous event-lane height while giving weather 5pt more room.
        // Reserve room for the measured header and selected title on smaller screens.
        let height = WKInterfaceDevice.current().screenBounds.height
        return (height < 240 ? 64 : (height < 255 ? 84 : 96)) + 5
        #else
        return 101
        #endif
    }

    private func plotMetrics(height: CGFloat) -> (laneHeight: CGFloat, stride: CGFloat, labelSize: CGFloat) {
        let lanes = CGFloat(max(1, projection.laneCount))
        let available = max(1, height - plotTop)
        let stride = available / lanes
        let gap: CGFloat = compact ? 1 : 2
        let laneHeight = max(2, stride - gap)
        let labelSize = min(compact ? 7.5 : 9.5, max(5, laneHeight - 2))
        return (laneHeight, stride, labelSize)
    }

    private var hasWeatherAttribution: Bool {
        weatherProvider == .weatherKit || weatherProvider == .openMeteo
    }

    private var showsHeaderRow: Bool {
        (showsModeHeader && !projection.displayName.isEmpty)
            || projection.hiddenFamilyCount > 0
            || (!compact && hasWeatherAttribution)
    }

    private var showsCompactAttributionFooter: Bool {
        compact && !showsHeaderRow && hasWeatherAttribution && !isRedacted
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 0 : 5) {
            if showsHeaderRow {
                HStack(spacing: 4) {
                    if showsModeHeader && !projection.displayName.isEmpty {
                        Text(projection.displayName)
                            .font(.system(size: compact ? 10 : 12, weight: .semibold))
                            .lineLimit(1).minimumScaleFactor(0.8)
                    }
                    Spacer(minLength: 2)
                    if hasWeatherAttribution, !isRedacted {
                        WeatherAttributionMark(provider: weatherProvider, attribution: weatherAttribution, height: 10)
                    }
                    if projection.hiddenFamilyCount > 0 && !isRedacted {
                        HStack(spacing: 3) {
                            Text("Family \(projection.hiddenFamilyCount)").monospacedDigit()
                        }
                            .font(.system(size: 10, weight: .semibold))
                            .padding(.horizontal, 5).padding(.vertical, 2)
                            .foregroundStyle(.primary)
                            .background(.primary.opacity(0.18), in: Capsule())
                            .fixedSize()
                            .accessibilityLabel("\(projection.hiddenFamilyCount) hidden Family events")
                    }
                }
            }
            GeometryReader { geometry in
                let width = geometry.size.width
                let metrics = plotMetrics(height: geometry.size.height)
                ZStack(alignment: .topLeading) {
                    Color.black
                    hourScale(width: width)
                    timeGrid(width: width, height: geometry.size.height)
                    if isRedacted {
                        ForEach(0..<projection.laneCount, id: \.self) { lane in
                            RoundedRectangle(cornerRadius: 2, style: .continuous).fill(.primary.opacity(0.22))
                                .frame(width: width * (lane == 0 ? 0.65 : 0.4), height: metrics.laneHeight)
                                .offset(x: CGFloat(lane) * width * 0.17, y: plotTop + CGFloat(lane) * metrics.stride)
                        }
                    } else {
                        ForEach(projection.bars) { bar in
                            eventBar(bar, width: width, laneHeight: metrics.laneHeight,
                                     stride: metrics.stride, labelSize: metrics.labelSize)
                        }
                    }
                    if let fraction = projection.overflowFraction, projection.overflow > 0, !isRedacted {
                        Text("+\(projection.overflow)")
                            .font(.system(size: compact ? 8 : 10, weight: .bold))
                            .padding(.horizontal, 3)
                            .background(.black.opacity(0.72), in: Capsule())
                            .foregroundStyle(.white)
                            .accessibilityLabel("\(projection.overflow) more overlapping events")
                            // Sit just left of the busy cluster so the badge does not cover the last bar's label.
                            .offset(x: min(width - 24, max(0, width * fraction - 22)),
                                    y: plotTop + metrics.stride * CGFloat(max(0, projection.laneCount - 1)))
                    }
                    // A dark keyline keeps the hand visible when it crosses a bright event.
                    let markerX = min(width - 2, max(1, width * projection.nowFraction))
                    let markerHeight = metrics.stride * CGFloat(max(0, projection.laneCount - 1)) + metrics.laneHeight + 2
                    if projection.showsNowMarker {
                        TimelineNowMarker()
                            .frame(height: markerHeight)
                            .offset(x: markerX - 1, y: plotTop - 1)
                    }
                }
            }
            .frame(height: compact ? nil : appPlotHeight)
            .frame(maxHeight: compact ? .infinity : nil)
            .timelineFrame("compact-plot")
            if showsCompactAttributionFooter {
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    WeatherAttributionMark(provider: weatherProvider, attribution: weatherAttribution, height: 8)
                }
                .padding(.top, 1)
                .background(Color.black)
                .timelineFrame("weather-attribution")
            }
            if !compact {
                HStack(spacing: 3) {
                    if isRedacted {
                        Text("Calendar events").redacted(reason: .placeholder)
                    } else {
                        Text(projection.visibleEvents.first?.title ?? "No upcoming events")
                            .accessibilityIdentifier("timeline-selected-event")
                            .timelineFrame("selected")
                    }
                    Spacer(minLength: 0)
                }
                .font(.system(size: compact ? 9 : 11, weight: .medium))
                .foregroundStyle(.primary.opacity(0.8))
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilitySummary)
    }

    /// Full-height dotted hour / half-hour guides, behind event bars and through the weather row.
    private func timeGrid(width: CGFloat, height: CGFloat) -> some View {
        let window = projection.window
        return Canvas { context, size in
            for tick in TimelineAxis.ticks(in: window) {
                let x = min(size.width - 0.5, max(0.5, width * CGFloat(tick.fraction)))
                var path = Path()
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: size.height))
                context.stroke(
                    path,
                    with: .color(Color.white.opacity(tick.isHour ? 0.22 : 0.14)),
                    style: StrokeStyle(lineWidth: 1, dash: tick.isHour ? [1.5, 2.5] : [1.0, 3.5]))
            }
        }
        .frame(width: width, height: height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func hourScale(width: CGFloat) -> some View {
        TimelineWeatherStrip(window: projection.window, weather: weather, compact: compact, width: width)
    }

    private func eventBar(_ bar: PlacedEvent, width: CGFloat, laneHeight: CGFloat,
                          stride: CGFloat, labelSize: CGFloat) -> some View {
        let barWidth = max(2, width * (bar.endFraction - bar.startFraction) - 1)
        let rgb = EventColors.resolve(bar.event)
        let color = Color(red: rgb.red, green: rgb.green, blue: rgb.blue)
        let barX = width * bar.startFraction
        let markerX = min(width - 2, max(1, width * projection.nowFraction))
        // Choose the larger uninterrupted part of the bar when the hand crosses it.
        // The 4-point exclusion zone also keeps glyphs away from the marker keyline.
        let left = projection.showsNowMarker ? max(0, min(barWidth, markerX - 3 - barX)) : barWidth
        let rightStart = projection.showsNowMarker ? max(0, min(barWidth, markerX + 4 - barX)) : barWidth
        let textStart = left >= barWidth - rightStart ? CGFloat(0) : rightStart
        let textWidth = max(0, max(left, barWidth - rightStart) - 2)
        let label = EventBarLabel.text(for: bar.event.title, width: textWidth, fontSize: Double(labelSize), hidden: isRedacted)
        return RoundedRectangle(cornerRadius: 2, style: .continuous)
            .fill(renderingMode == .fullColor ? color : .white)
            .widgetAccentable()
            .frame(width: barWidth, height: laneHeight)
            .overlay(alignment: .leading) {
                Text(verbatim: label)
                    .font(.system(size: labelSize, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.black)
                    .lineLimit(1).truncationMode(.tail)
                    .frame(width: textWidth, height: laneHeight, alignment: .leading)
                    .clipped()
                    .offset(x: textStart + 1)
            }
            .clipShape(RoundedRectangle(cornerRadius: 2, style: .continuous))
            .offset(x: barX, y: plotTop + CGFloat(bar.lane) * stride)
    }

    private var accessibilitySummary: String {
        guard !isRedacted else { return "\(projection.resolution.group.title). Calendar content hidden." }
        let titles = projection.visibleEvents.map(\.title).joined(separator: ", ")
        let hidden = projection.hiddenFamilyCount > 0 ? ". \(projection.hiddenFamilyCount) hidden Family events" : ""
        let overflow = projection.overflow > 0 ? ". \(projection.overflow) more overlapping events" : ""
        let forecast = WeatherAxis.columns(in: projection.window, forecast: weather).map { "\(TimelineAxis.hourLabel(at: $0.date)), \($0.weather.conditionText), \($0.weather.temperature) Fahrenheit" }.joined(separator: ", ")
        return "\(projection.resolution.group.title). \(forecast). \(titles.isEmpty ? "No upcoming events" : titles)\(hidden)\(overflow)"
    }
}

/// The same R25 hour / SF Symbol / temperature row for static widgets and native scrolling.
struct TimelineWeatherStrip: View {
    let window: DateInterval
    let weather: WeatherForecast?
    let compact: Bool
    let width: CGFloat
    var indexOffset = 0
    private var metrics: TimelineWeatherRowMetrics { TimelineWeatherRowMetrics(compact: compact) }

    var body: some View {
        let columns = WeatherAxis.columns(in: window, forecast: weather)
        let columnWidth = width * 3600 / window.duration
        return ZStack(alignment: .topLeading) {
            ForEach(Array(columns.enumerated()), id: \.element.id) { rawIndex, column in
            let index = rawIndex + indexOffset
            let hour = Text(TimelineAxis.hourLabel(at: column.date))
                .font(.system(size: metrics.hourSize, weight: .semibold))
                .foregroundStyle(.primary.opacity(0.8))
                .fixedSize()
                .timelineFrame("weather-hour-\(index)")
            let icon = Image(systemName: column.weather.symbol)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .symbolRenderingMode(.monochrome)
                .frame(width: metrics.iconSize, height: metrics.iconSize)
                .accessibilityHidden(true)
                .timelineFrame("weather-icon-\(index)")
            let temperature = Text(column.weather.temperature)
                .font(.system(size: metrics.temperatureSize, weight: .medium))
                .fixedSize()
                .timelineFrame("weather-temperature-\(index)")
            ViewThatFits(in: .horizontal) {
                VStack(alignment: .leading, spacing: 2) {
                    hour
                    HStack(spacing: 1) { icon; temperature }
                }
                .fixedSize()
                // Long negative / three-digit values keep the same large font.
                // Move the icon beside the hour when the lower row cannot fit.
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 1) { hour; icon }
                    temperature
                }
                .fixedSize()
            }
            .foregroundStyle(.primary)
            .widgetAccentable()
            .monospacedDigit()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(TimelineAxis.hourLabel(at: column.date)), \(column.weather.conditionText), \(column.weather.temperature) Fahrenheit")
            .frame(width: columnWidth, height: metrics.rowHeight, alignment: .topLeading)
            .timelineFrame("weather-row-\(index)")
            .offset(x: width * column.fraction)
            }
        }
        .frame(width: width, height: metrics.rowHeight, alignment: .topLeading)
    }
}

struct WeatherAttributionLabel: View {
    var provider: WeatherProvider
    var attribution: WeatherAttributionInfo?
    var compact = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        switch provider {
        case .weatherKit:
            VStack(alignment: .leading, spacing: 3) {
                mark
                Link("Legal", destination: attribution?.legalPageURL ?? WeatherAttributionInfo.legalFallback)
                    .font(compact ? .system(size: 8) : .caption2)
            }
        case .openMeteo:
            VStack(alignment: .leading, spacing: 2) {
                Text("Hourly weather by Open-Meteo.")
                    .font(compact ? .system(size: 8) : .caption2)
                    .foregroundStyle(.secondary)
                Link("Open-Meteo weather", destination: URL(string: "https://open-meteo.com/")!)
                    .font(compact ? .system(size: 8) : .caption2)
            }
        case .sample:
            EmptyView()
        }
    }

    @ViewBuilder private var mark: some View {
        let url = colorScheme == .dark ? attribution?.combinedMarkDarkURL : attribution?.combinedMarkLightURL
        if let url {
            AsyncImage(url: url) { image in
                image.resizable().scaledToFit()
            } placeholder: {
                Text("Apple Weather").font(compact ? .system(size: 8) : .caption2).foregroundStyle(.secondary)
            }
            .frame(height: compact ? 8 : 12)
            .accessibilityLabel("Apple Weather")
        } else {
            Text("Apple Weather")
                .font(compact ? .system(size: 8) : .caption2)
                .foregroundStyle(.secondary)
        }
    }
}

struct WeatherAttributionMark: View {
    var provider: WeatherProvider = .weatherKit
    var attribution: WeatherAttributionInfo? = nil
    var height: CGFloat = 8
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        switch provider {
        case .weatherKit:
            Group {
                if let image = cachedMarkImage {
                    image.resizable().scaledToFit()
                } else {
                    Text("Apple Weather")
                        .font(.system(size: max(6, height - 1)))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(height: height)
            .accessibilityLabel("Apple Weather")
        case .openMeteo:
            Text("Open-Meteo")
                .font(.system(size: max(6, height - 1)))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(height: height)
                .accessibilityLabel("Weather by Open-Meteo")
        case .sample:
            EmptyView()
        }
    }

    private var cachedMarkImage: Image? {
        guard let data = attribution?.markData(forDarkScheme: colorScheme == .dark) else { return nil }
        #if canImport(UIKit)
        guard let image = UIImage(data: data) else { return nil }
        return Image(uiImage: image)
        #elseif canImport(AppKit)
        guard let image = NSImage(data: data) else { return nil }
        return Image(nsImage: image)
        #else
        return nil
        #endif
    }
}
