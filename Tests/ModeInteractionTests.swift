import Foundation

@main
struct ModeInteractionTests {
    @MainActor
    static func main() async {
        var count = 0
        func check(_ condition: @autoclosure () -> Bool, _ message: String) {
            precondition(condition(), message)
            count += 1
            print("PASS: \(message)")
        }

        check(ModeHoldPolicy.minimumDuration == 0.5, "Shipped hold threshold is 0.5 seconds")
        check(ModeHoldPolicy.maximumDistance == 8, "Shipped movement tolerance is 8 points")
        check(ModeHoldPolicy.shrunkScale == 0.72, "Completion keeps the existing shrink scale")
        var hold = ModeHoldAttempt()
        check(!hold.complete(at: 1), "An absent touch cannot complete a hold")
        hold.start(at: 0)
        check(!hold.complete(at: 0.499), "A touch released before 0.5 seconds does not open the selector")
        hold.start(at: 0)
        check(hold.complete(at: 0.5), "A still hold succeeds at exactly 0.5 seconds")
        check(!hold.complete(at: 0.7), "A completed hold cannot open the selector twice")
        hold.start(at: 0)
        hold.recordMovement(distance: 8)
        check(hold.complete(at: 0.5), "Movement at exactly 8 points remains within hold tolerance")
        hold.start(at: 0)
        hold.recordMovement(distance: 8.001)
        hold.recordMovement(distance: 0)
        check(hold.isCancelled && !hold.complete(at: 2),
              "Moving beyond 8 points permanently cancels the hold even after returning")
        hold.start(at: 0)
        hold.recordMovement(distance: 80)
        check(!hold.complete(at: 0.12), "A quick 80-point horizontal flick never becomes a hold")
        hold.start(at: 0)
        check(!hold.isCancelled && hold.complete(at: 0.8), "A new still touch can succeed after a cancelled flick")

        // These contracts inspect the actual SwiftUI view, rather than accepting
        // a --debug-mode-action request as evidence that short touch is wired.
        let watchSource = try! String(contentsOfFile: "ModeCal/ContentView.swift", encoding: .utf8)
        let rowSource = String(watchSource.components(separatedBy: "private struct ModePickerRow: View {")[1]
            .components(separatedBy: "private struct ModeCalendarDots: View {")[0])
        let holdSurface = String(watchSource.components(separatedBy: "struct ModeHoldSurface: ViewModifier {")[1]
            .components(separatedBy: "struct CalendarPickerView: View {")[0])
        let agendaSource = try! String(contentsOfFile: "ModeCal/AgendaView.swift", encoding: .utf8)
        check(rowSource.contains("Button(action: activateFromShortTouch) { label }")
              && rowSource.contains("touchState.buttonActivated()")
              && rowSource.contains(".buttonStyle(.plain)"),
              "The shipped whole-row label has a direct native Button short-touch action")
        check(rowSource.contains(".simultaneousGesture(") && !rowSource.contains(".exclusively(")
              && !rowSource.contains(".gesture(") && !rowSource.contains(".highPriorityGesture("),
              "A simultaneous hold leaves the native List Button tap independently reachable")
        check(rowSource.contains("if group == .automatic {\n                button\n            } else {")
              && rowSource.contains(".contentShape(Rectangle())")
              && rowSource.contains("ModeCalendarDots(group: group, calendars: calendars)"),
              "All is a plain tap-only Button; editable mode Buttons include the full row and color dots")
        check(rowSource.contains("touchState.holdSucceeded(allowsEditor: true)")
              && rowSource.contains(".onDisappear { touchState.reset() }"),
              "Successful native row holds latch release suppression and reset when navigating away")
        check(holdSurface.contains(".simultaneousGesture(")
              && holdSurface.contains("LongPressGesture(minimumDuration: ModeHoldPolicy.minimumDuration")
              && holdSurface.contains("maximumDistance: ModeHoldPolicy.maximumDistance)")
              && holdSurface.contains(".onEnded { _ in completed() }"),
              "Timeline uses the movement-limited simultaneous system hold success callback")
        check(!holdSurface.contains("@GestureState") && !holdSurface.contains(".updating(")
              && !holdSurface.contains("onPressingChanged") && !holdSurface.contains("scaleEffect")
              && !agendaSource.contains("timelinePressing")
              && !watchSource.contains("debugTimelinePressing"),
              "Finger-down and moving touches have no timeline press scale or press-state side effect")
        check(watchSource.contains("controller.setGroup(group)\n        path = []"),
              "The shipped native tap selection returns to the agenda")

        for mode in ["All", "Work", "Family", "Everything"] {
            var touch = ModeRowTouchState()
            var shortContact = ModeHoldAttempt()
            shortContact.start(at: 0)
            check(!shortContact.complete(at: 0.08), "An 80ms \(mode) touch fails the long-press recognizer")
            let buttonAction = touch.buttonActivated()
            var route = ["modePicker"]
            var selected: String?
            if let buttonAction {
                ModeRowInteraction.perform(buttonAction, allowsEditor: mode != "All", choose: {
                    selected = mode
                    route = []
                }, openEditor: { route.append("editor") })
            }
            check(selected == mode && route.isEmpty,
                  "The independent \(mode) Button short-touch path selects and returns to the agenda")
        }

        for mode in ["Work", "Family", "Everything"] {
            var touch = ModeRowTouchState()
            check(touch.holdSucceeded(allowsEditor: true) == .hold,
                  "A successful \(mode) native hold requests the editor action")
            check(touch.holdSucceeded(allowsEditor: true) == nil,
                  "A \(mode) contact cannot request its editor twice")
            check(touch.buttonActivated() == nil,
                  "Releasing a successful \(mode) hold cannot also tap-select the mode")
            check(touch.buttonActivated() == .tap,
                  "The next \(mode) short touch is not blocked by a previous hold")
            _ = touch.holdSucceeded(allowsEditor: true)
            touch.reset()
            check(touch.buttonActivated() == .tap,
                  "Returning from the \(mode) editor leaves its native Button ready for a tap")
        }
        var allTouch = ModeRowTouchState()
        check(allTouch.holdSucceeded(allowsEditor: false) == nil && !allTouch.completedHold,
              "All cannot latch or open an editor hold")

        var completionEvents: [String] = []
        var allCallbacksOnMainThread = true
        let holdSources = ["timeline", "Work", "Family", "Everything"]
        for source in holdSources {
            ModeHoldCompletion.perform(haptic: {
                allCallbacksOnMainThread = allCallbacksOnMainThread && Thread.isMainThread
                completionEvents.append("\(source):haptic")
            }, transition: {
                allCallbacksOnMainThread = allCallbacksOnMainThread && Thread.isMainThread
                completionEvents.append("\(source):transition")
            })
        }
        let expectedEvents = holdSources.flatMap { ["\($0):haptic", "\($0):transition"] }
        check(completionEvents == expectedEvents,
              "Each successful timeline and mode hold requests one mocked haptic before its transition")
        check(allCallbacksOnMainThread, "Both successful-hold callbacks execute on the main thread")

        for mode in ["Work", "Family", "Everything"] {
            var rowEvents: [String] = []
            ModeRowInteraction.perform(.hold, allowsEditor: true,
                                       choose: { rowEvents.append("choose") },
                                       openEditor: { rowEvents.append("editor") })
            check(rowEvents == ["editor"], "A \(mode) row hold opens its editor without tap-selecting the mode")
            rowEvents = []
            ModeRowInteraction.perform(.tap, allowsEditor: true,
                                       choose: { rowEvents.append("choose") },
                                       openEditor: { rowEvents.append("editor") })
            check(rowEvents == ["choose"], "A \(mode) row tap selects the mode without opening an editor")
        }
        var allRowEvents: [String] = []
        ModeRowInteraction.perform(.hold, allowsEditor: false,
                                   choose: { allRowEvents.append("choose") },
                                   openEditor: { allRowEvents.append("editor") })
        check(allRowEvents.isEmpty, "All has no editor hold and a hold cannot become a mode selection")
        ModeRowInteraction.perform(.tap, allowsEditor: false,
                                   choose: { allRowEvents.append("choose") },
                                   openEditor: { allRowEvents.append("editor") })
        check(allRowEvents == ["choose"], "All remains selectable with a normal tap")

        var peek = ModePeekState(learned: false)
        check(peek.shouldPeek, "An unset AppStorage flag permits the silent peek")
        peek.completePeek()
        check(peek.didCompletePeek && !peek.learned, "Peek completion alone never marks the hold learned")
        check(ModePeekState(learned: peek.learned).shouldPeek,
              "A later launch can peek again until a real hold succeeds")
        peek.realHoldSucceeded()
        check(peek.learned && !peek.shouldPeek, "A successful real hold marks learned and suppresses the peek")
        check(!ModePeekState(learned: peek.learned).shouldPeek, "The learned flag suppresses subsequent launches")
        var forced = ModePeekState(learned: true, arguments: [ModePeekPolicy.forceArgument])
        check(forced.shouldPeek && forced.learned, "The force argument permits a peek without clearing learned")
        forced.completePeek()
        check(forced.learned, "Completing a forced peek preserves the learned flag")
        let reset = ModePeekState(learned: true, arguments: [ModePeekPolicy.resetArgument])
        check(reset.shouldPeek && !reset.learned, "The reset argument clears learning for a test launch")

        let suite = "ModeInteractionTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: ModePeekPolicy.learnedKey)
        ModePeekPolicy.applyReset(arguments: [], defaults: defaults)
        check(defaults.bool(forKey: ModePeekPolicy.learnedKey), "Normal launch leaves stored learning intact")
        ModePeekPolicy.applyReset(arguments: [ModePeekPolicy.forceArgument], defaults: defaults)
        check(defaults.bool(forKey: ModePeekPolicy.learnedKey), "Force launch does not erase stored learning")
        ModePeekPolicy.applyReset(arguments: [ModePeekPolicy.resetArgument], defaults: defaults)
        check(defaults.object(forKey: ModePeekPolicy.learnedKey) == nil,
              "Reset launch removes the actual AppStorage defaults key")
        check(ModePeekPolicy.learnedKey == "watchModeHoldLearned.v1", "Learning uses the versioned Watch defaults key")

        // An already-cancelled caller still runs the synchronous shipped path.
        // There is no suspension or cancellation check between its two effects.
        let cancelledCompletion = Task { @MainActor in
            var events: [String] = []
            var callbacksOnMainThread = true
            let wasCancelled = Task.isCancelled
            ModeHoldCompletion.perform(haptic: {
                callbacksOnMainThread = callbacksOnMainThread && Thread.isMainThread
                events.append("haptic")
            }, transition: {
                callbacksOnMainThread = callbacksOnMainThread && Thread.isMainThread
                events.append("transition")
            })
            return (wasCancelled, events, callbacksOnMainThread)
        }
        cancelledCompletion.cancel()
        let cancelledResult = await cancelledCompletion.value
        check(cancelledResult.0, "The cancellation regression exercises an already-cancelled completion caller")
        check(cancelledResult.1 == ["haptic", "transition"] && cancelledResult.2,
              "Cancellation cannot skip or reorder successful-hold haptic and transition on the main thread")

        // VoiceOver actions must sit outside .accessibilityElement(children: .ignore) so SwiftUI does not strip them.
        if let ignoreRange = rowSource.range(of: ".accessibilityElement(children: .ignore)"),
           let editRange = rowSource.range(of: ".accessibilityAction(named: Text(\"Edit calendars\"))") {
            check(editRange.lowerBound > ignoreRange.upperBound,
                  "ModePickerRow attaches Edit calendars accessibilityAction after accessibilityElement(children: .ignore)")
        } else {
            check(false, "ModePickerRow must expose both accessibilityElement(children: .ignore) and Edit calendars action")
        }
        let canvasSource = String(agendaSource.components(separatedBy: "private struct TimelineLaneCanvas: View {")[1]
            .components(separatedBy: "struct AgendaRow: View {")[0])
        if let canvasIgnore = canvasSource.range(of: ".accessibilityElement(children: .ignore)"),
           let changeMode = canvasSource.range(of: ".accessibilityAction(named: Text(\"Change mode\"), openModes)") {
            check(changeMode.lowerBound > canvasIgnore.upperBound,
                  "TimelineLaneCanvas exposes Change mode accessibilityAction outside ignored children")
        } else {
            check(false, "TimelineLaneCanvas must expose a VoiceOver Change mode action wired to openModes")
        }
        check(agendaSource.contains("NativeScrollingTimeline(date: date, controller: controller, widget: widget, openModes: openModes)"),
              "AgendaListView wires openModes into the main timeline for VoiceOver users even when no events exist")

        print("ModeInteractionTests: \(count) checks passed")
    }
}
