import AppIntents
import WidgetKit

// Kept as a decoding type for existing widget installations. Runtime routing follows Focus or All.
extension CalendarGroup: AppEnum {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Calendars" }
    static var caseDisplayRepresentations: [CalendarGroup: DisplayRepresentation] {
        [.automatic: "Automatic", .work: "Work", .family: "Family", .everything: "Everything"]
    }
}

#if os(watchOS)
struct CalendarGroupIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Calendars"
    static let description = IntentDescription("Follows the active mode, or all calendars selected in Modes.")
    var group: CalendarGroup { .automatic }
    init() {}
    init(group: CalendarGroup) {}
}
#endif

#if os(iOS)
/// References the existing Modes memberships; Focus never stores another calendar list.
struct ModeEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Mode"
    static let defaultQuery = ModeQuery()
    let id: String
    var group: CalendarGroup? {
        CalendarGroup.modes.first { $0.rawValue == id }
    }
    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(group?.title ?? "Mode")")
    }
    init(_ group: CalendarGroup) { id = group.rawValue }
}

struct ModeQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [ModeEntity] {
        identifiers.compactMap { id in CalendarGroup.modes.first { $0.rawValue == id }.map(ModeEntity.init) }
    }
    func suggestedEntities() async throws -> [ModeEntity] {
        CalendarGroup.modes.map(ModeEntity.init)
    }
}

/// Available to every system Focus, including custom modes. Apps never enumerate Focus modes.
struct CalendarFocusFilter: SetFocusFilterIntent {
    static let title: LocalizedStringResource = "Calendars"
    static let description = IntentDescription("Choose a ModeCal mode for this Focus.")
    @Parameter(title: "Mode") var mode: ModeEntity?
    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(mode?.group?.title ?? "ModeCal")")
    }
    var selection: FocusCalendarSet? { mode?.group.map { FocusCalendarSet(mode: $0) } }
    static var parameterSummary: some ParameterSummary {
        Summary("Show \(\.$mode)")
    }
    init() {}
    func perform() async throws -> some IntentResult {
        await PhoneFocusSync.shared.apply(selection)
        return .result()
    }
}

enum SystemFocus {
    static func refresh() async {
        do {
            let current = try await CalendarFocusFilter.current
            await PhoneFocusSync.shared.reconcile(current.selection)
        } catch SetFocusFilterIntentError.notFound {
            await PhoneFocusSync.shared.reconcile(nil)
        } catch SetFocusFilterIntentError.missingParameterValue {
            await PhoneFocusSync.shared.reconcile(nil)
        } catch {
            // A transient system error must not erase a filter delivered by perform().
        }
    }
}
#endif
