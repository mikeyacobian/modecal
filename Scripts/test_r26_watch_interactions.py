#!/usr/bin/env python3
"""R26 Watch regressions, updated for R27 native Button and simultaneous holds.

The simulator-only action argument calls the same completion, selection,
editor, membership, and back handlers as the real UI. It does not inject finger
contacts. Logic/static checks cover the shipped hold thresholds; these captures
cannot measure finger momentum, tactile haptics, Crown hardware, or frame rate.
Completion callbacks are asserted with simulator haptic playback suppressed.
Build the Debug watchsimulator app first. No GUI application is launched.
"""
import argparse
from datetime import datetime
import hashlib
import json
import os
from pathlib import Path
import subprocess
import time
from zoneinfo import ZoneInfo
from PIL import Image
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('app', type=Path)
parser.add_argument('--output', type=Path, default=Path('/tmp/modecal-r26'))
parser.add_argument('--size', choices=['42mm', '49mm'])
parser.add_argument('--prefix', default='r26-mode', help='Artifact filename prefix; use r27-native-mode for R27')
parser.add_argument('--settle-seconds', type=float, default=1.0)
parser.add_argument('--tap-captures-only', action='store_true', help='Recapture three selected-mode screens and audit native date/clock pixels')
parser.add_argument('--main-captures-only', action='store_true', help='Recapture main agenda screens and audit native date/clock pixels')
parser.add_argument('--selector-bottom-only', action='store_true', help='Capture the actual native selector scrolled to Everything, in addition to the ordinary full-suite top captures')
args = parser.parse_args()
args.output.mkdir(parents=True, exist_ok=True)
bundle = 'com.mikeyacobian.modecal.codex'
devices = [('49mm', os.environ.get('MODECAL_SIM_49MM', '')), ('42mm', os.environ.get('MODECAL_SIM_42MM', ''))]
if args.size:
    devices = [(size, device) for (size, device) in devices if size == args.size]
checks = 0
scenarios = []

def check(condition, message):
    global checks
    assert condition, message
    checks += 1

def sim(*parts):
    command = ['xcrun', 'simctl', *map(str, parts)]
    screenshot = parts[0] == 'io' and 'screenshot' in parts
    for attempt in range(2 if screenshot else 1):
        try:
            return subprocess.check_output(command, text=True, env={**os.environ, 'SIMCTL_CHILD_TZ': 'America/New_York'}, stderr=subprocess.PIPE, timeout=45).strip()
        except subprocess.CalledProcessError as error:
            print(error.stderr or 'simctl failed without stderr', flush=True)
            raise
        except subprocess.TimeoutExpired:
            if not screenshot or attempt == 1:
                raise
            print('RETRY: task-owned simctl screenshot timed out; one bounded native retry', flush=True)

def ensure_booted(device):
    boot = subprocess.run(['xcrun', 'simctl', 'boot', device], stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True, timeout=45)
    if boot.returncode != 0:
        err = boot.stderr or ''
        if 'current state: Booted' not in err and 'Unable to boot device in current state: Booted' not in err:
            print(err or 'simctl boot returned a non-booted error; waiting on bootstatus', flush=True)
    subprocess.run(['xcrun', 'simctl', 'bootstatus', device, '-b'], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=45)

def install_app(device):
    ensure_booted(device)
    last = None
    for _ in range(3):
        try:
            result = sim('install', device, args.app.resolve())
            return result
        except subprocess.CalledProcessError as error:
            last = error
            time.sleep(2)
            ensure_booted(device)
    raise last

def reference_date(value):
    parsed = datetime.fromisoformat(value.replace('Z', '+00:00'))
    if parsed.tzinfo is None:
        parsed = parsed.replace(tzinfo=ZoneInfo('America/New_York'))
    return parsed.timestamp() - 978307200
calendar_prefix = 'modecal.r26.calendar.'
calendar_ids = dict(work=calendar_prefix + 'work', family=calendar_prefix + 'family', everything=calendar_prefix + 'meetings', excluded=calendar_prefix + 'shared')
colors = [dict(red=0.05, green=0.65, blue=0.68), dict(red=0.95, green=0.57, blue=0.15), dict(red=0.3, green=0.45, blue=0.92), dict(red=0.8, green=0.35, blue=0.7)]
fixture = [dict(id='r26-mode-' + group, title={'work': 'Work sync', 'family': 'Family time', 'everything': 'Project review', 'excluded': 'Excluded calendar'}[group], start=reference_date('2026-11-24T12:00:00'), end=reference_date('2026-11-24T13:00:00'), set='family' if group == 'family' else 'work', calendarID=calendar_ids[group], calendarName=group.title(), calendarColor=colors[index]) for (index, group) in enumerate(calendar_ids)]
selection = dict(workIDs=[calendar_ids['work']], familyIDs=[calendar_ids['family']], everythingIDs=[calendar_ids['everything']], demoEnabled=False)
catalog = [dict(id=calendar_ids[group], title={'work': 'Office', 'family': 'Home', 'everything': 'Projects', 'excluded': 'Excluded'}[group], source='R26 calendar catalog', color=colors[index]) for (index, group) in enumerate(calendar_ids)]
expected_dots = dict(automatic=[calendar_ids['work'], calendar_ids['family'], calendar_ids['everything']], work=[calendar_ids['work']], family=[calendar_ids['family']], everything=[calendar_ids['everything']])
expected_colors = {item['id']: item['color'] for item in catalog}
expected = dict(automatic=['r26-mode-work', 'r26-mode-family', 'r26-mode-everything'], work=['r26-mode-work'], family=['r26-mode-family'], everything=['r26-mode-everything'])
agenda_source = Path('ModeCal/AgendaView.swift').read_text()
content_source = Path('ModeCal/ContentView.swift').read_text()
watch_source = '\n'.join((p.read_text() for p in Path('ModeCal').glob('*.swift')))

def declaration_source(source, declaration):
    """Read one Swift declaration so neighboring title text cannot mask dot text."""
    start = source.index(declaration)
    opening = source.index('{', start)
    depth = 1
    cursor = opening + 1
    while depth:
        if source[cursor] == '{':
            depth += 1
        elif source[cursor] == '}':
            depth -= 1
        cursor += 1
    return source[start:cursor]
check('ScrollView(.horizontal' in agenda_source, 'The chart retains native horizontal ScrollView')
check('DragGesture(' not in agenda_source, 'No custom chart DragGesture intercepts native momentum')
check('.scrollBounceBehavior(.always' in agenda_source, 'Native horizontal bounce remains enabled')
check('pinnedViews: [.sectionHeaders]' in agenda_source, 'Sticky date sections remain native')
check('.digitalCrownRotation(' not in agenda_source, 'Horizontal chart does not capture Crown input')
hold_surface = declaration_source(content_source, 'struct ModeHoldSurface:')
check('.simultaneousGesture(' in hold_surface and 'LongPressGesture(minimumDuration: ModeHoldPolicy.minimumDuration' in hold_surface and 'maximumDistance: ModeHoldPolicy.maximumDistance)' in hold_surface and '.onEnded { _ in completed() }' in hold_surface, 'Timeline hold observes native scrolling and acts only on successful system recognition')
check(not any(retired in hold_surface for retired in ['@GestureState', '.updating(', '.onChanged', 'onPressingChanged', 'scaleEffect', '.highPriorityGesture(', '.gesture(']) and 'timelinePressing' not in agenda_source and 'debugTimelinePressing' not in content_source, 'Finger-down has no press-state or scale side effect and never gates native scrolling')
check('matchedGeometryEffect' in watch_source and 'scaleEffect' in watch_source, 'Successful completion and silent peek retain shared-geometry shrink transitions')
check('ModeHoldCompletion.perform' in watch_source and '.play(.start)' in watch_source, 'Every shipped successful hold uses the shared stronger start-haptic completion')
check('if succeeded' not in watch_source, 'Successful LongPressGesture completion is not gated by its transient Bool value')
row_source = declaration_source(content_source, 'struct ModePickerRow:')
dot_source = declaration_source(content_source, 'struct ModeCalendarDots:')
row_dispatch = declaration_source(content_source, 'func handleModeRow(')
check('Button(action: activateFromShortTouch) { label }' in row_source and '.buttonStyle(.plain)' in row_source and 'touchState.buttonActivated()' in row_source, 'Native plain Button owns the independently reachable short-touch action')
check('.contentShape(Rectangle())' in row_source and 'ModeCalendarDots(group: group, calendars: calendars)' in row_source and '.simultaneousGesture(' in row_source and 'LongPressGesture(' in row_source and not any(retired in row_source for retired in ['.exclusively(', '.gesture(', '.highPriorityGesture(']), 'Full-row label including dots receives taps alongside a simultaneous hold')
check('if group == .automatic {\n                button\n            } else {' in row_source and 'touchState.holdSucceeded(allowsEditor: true)' in row_source and '.onDisappear { touchState.reset() }' in row_source and 'ModeRowInteraction.perform' in row_dispatch and 'allowsEditor: group != .automatic' in row_dispatch, 'Editable modes latch a successful hold to consume Button release; All is tap-only')
check('Text(' not in dot_source, 'Calendar dot row contains no title text')
check('LazyVGrid' in dot_source and '.adaptive(' in dot_source and ('Circle()' in dot_source), 'Calendar-color dots use a compact wrapping grid')
check('.contextMenu' not in watch_source, 'Mode presentation has no context menu')
for retired in ['ContentRoute.timeline', 'timelinePage', 'overview(at:', '--open-' + 'timeline']:
    check(retired not in content_source + agenda_source, ('Retired full-screen timeline API absent', retired))
check('NavigationLink("Timeline"' not in watch_source, 'Main screen has no Timeline control')
check('watch-mode-picker"' not in agenda_source and 'mode-picker-control' not in agenda_source, 'Main screen has no Mode button frame or accessibility control')
check('TipKit' not in watch_source and 'ProgressView' not in watch_source, 'Mode interaction introduces no TipKit or progress view')

def action_finished(state, action):
    """Do not accept completeHold's intermediate navigation report as final.

    A fixture may first open the selector, then tap/hold/back. The app reports
    both transitions, so report existence alone races the requested row action.
    """
    if not action or action in ['timeline-hold', 'timeline-flick']:
        return True
    if action.startswith('tap-'):
        group = action.removeprefix('tap-')
        return state['path'] == [] and state['rowActions'] == ['tap:' + group]
    if action.startswith('row-hold-'):
        group = action.removeprefix('row-hold-')
        path = ['modePicker'] + ([] if group == 'automatic' else ['picker:' + group])
        return state['path'] == path and state['rowActions'] == ['hold:' + group]
    if action == 'edit-work':
        return state['selectionWorkIDs'] != selection['workIDs']
    if action == 'back-editor':
        return state['path'] == ['modePicker'] and state['rowActions'] == ['hold:work']
    if action == 'back-selector':
        return state['path'] == []
    raise ValueError('Unknown fixture action: ' + action)

def capture(size, device, stem, action=None, flags=(), expected_ids=None, focus=None):
    name = f'{args.prefix}-{stem}-{size}'
    container = Path(sim('get_app_container', device, bundle, 'data'))
    frame_file = container / 'Documents' / f'{name}-frames.json'
    state_file = container / 'Documents' / f'{name}-state.json'
    frame_file.unlink(missing_ok=True)
    state_file.unlink(missing_ok=True)
    payload = dict(selection=selection, calendars=catalog, updatedAt=time.time() - 978307200 + 1)
    base = ['--agenda-top', '--debug-clock-off', '--debug-suppress-haptic-playback', '--debug-date', '2026-11-24T17:15:00Z', '--debug-selection-payload', json.dumps(payload), '--debug-events-payload', json.dumps(fixture)]
    if focus is None:
        base += ['--debug-focus-clear']
    else:
        base += ['--debug-focus-payload', json.dumps(dict(selection=focus, updatedAt=time.time() - 978307200 + 2))]
    if action:
        base += ['--debug-mode-action', action]
    sim('launch', '--terminate-running-process', device, bundle, *base, *flags, '--debug-frame-report', frame_file.name, '--debug-mode-report', state_file.name)
    deadline = time.monotonic() + 15
    state = None
    while time.monotonic() < deadline:
        if state_file.exists():
            state = json.loads(state_file.read_text())
            if action_finished(state, action):
                break
        time.sleep(0.1)
    check(state_file.exists(), (name, 'Production in-app handler state report exists'))
    check(state is not None and action_finished(state, action), (name, 'Requested fixture reached its terminal state', state))
    if not state.get('peeking', False):
        time.sleep(args.settle_seconds)
    frames = json.loads(frame_file.read_text()) if frame_file.exists() else {}
    shot = args.output / f'{name}.png'
    sim('io', device, 'screenshot', shot)
    with Image.open(shot) as image:
        check(image.format == 'PNG' and image.size == ((422, 514) if size == '49mm' else (374, 446)), (name, 'Unaltered screenshot matches genuine simulator runtime size', image.size))
        dimensions = image.size
        header_ink = {}
        if args.tap_captures_only or args.main_captures_only:
            rgb = image.convert('RGB')
            reserved = frames.get('clock-reserved')
            dates = [frame for (key, frame) in frames.items() if key.startswith('sticky-')]
            date = min(dates, key=lambda frame: abs(frame['y'] - reserved['y'])) if dates and reserved else None
            for (label, frame) in [('clock', reserved), ('date', date)]:
                if frame:
                    box = tuple((round(value * 2) for value in (frame['x'], frame['y'], frame['x'] + frame['width'], frame['y'] + frame['height'])))
                    header_ink[label] = sum((min(pixel) > 100 for pixel in rgb.crop(box).getdata()))
    result = dict(name=name, device=device, size=size, action=action, flags=list(flags), focus=focus, state=state, frames=frames, screenshot=str(shot.resolve()), pngDimensions=dimensions, headerInkPixels=header_ink, screenshotSettleSeconds=args.settle_seconds, sha256=hashlib.sha256(shot.read_bytes()).hexdigest(), invocation='Simulator-only in-app handler fixture; no injected finger touch')
    (args.output / f'{name}.json').write_text(json.dumps(result, indent=2) + '\n')
    if args.tap_captures_only or args.main_captures_only:
        check(header_ink.get('clock', 0) > 60 and header_ink.get('date', 0) > 30, (name, 'Native date and system clock are visibly painted after settling', header_ink))
    check(state['minimumDuration'] == 0.5 and state['maximumDistance'] == 8, (name, 'Actual shipped hold thresholds are 0.5s and 8pt', state))
    check(state['completionEvents'] == ['haptic', 'transition'] * state['hapticCount'], (name, 'Every successful shared completion requests haptic before transition', state))
    check(state['completionOnMainThread'] is True, (name, 'All completion haptic and transition callbacks run on the main thread', state))
    check(state['hapticCount'] == state['shrinkCount'], (name, 'Every shrink transition has exactly one earlier haptic request', state))
    check(sorted(state['agendaCalendarIDs']) == sorted(state['timelineCalendarIDs']), (name, 'List and timeline resolve the identical calendar set', state))
    check(sorted(state['agendaOverlapEventIDs']) == sorted(state['timelineEventIDs']), (name, 'List and timeline have identical event IDs over the chart horizon', state))
    check('r26-mode-excluded' not in state['agendaEventIDs'] + state['timelineEventIDs'], (name, 'Calendar selected in no mode never appears', state))
    if expected_ids is not None:
        check(sorted(state['timelineEventIDs']) == sorted(expected_ids), (name, 'Expected filtered native timeline event IDs', state))
        check(sorted(state['agendaEventIDs']) == sorted(expected_ids), (name, 'Expected filtered native vertical event IDs', state))
    scenarios.append(result)
    print('PASS:', name, flush=True)
    return (state, frames)

def check_dots(size, state, frames):
    dots = state['modeCalendarDots']
    for (group, ids) in expected_dots.items():
        actual = dots[group]
        check(sorted((item['id'] for item in actual)) == sorted(ids), (size, group, 'Dots show exactly the mode membership, with All showing its union', actual))
        for item in actual:
            check(item['color'] == expected_colors[item['id']], (size, group, item['id'], 'Dot uses the shared catalog calendar RGB color'))
        title = frames.get('mode-title-' + group)
        grid = frames.get('mode-dots-' + group)
        check(title is not None and grid is not None, (size, group, 'Native mode title and dot-grid geometry is reported'))
        check(title['y'] + title['height'] <= grid['y'] + 0.5, (size, group, 'Dots are below the mode title', title, grid))
        for item in actual:
            dot = frames.get('mode-dot-' + group + '-' + item['id'])
            check(dot is not None, (size, group, item['id'], 'Each native dot has a frame'))
            check(7.5 <= dot['width'] <= 8.5 and 7.5 <= dot['height'] <= 8.5, (size, group, 'Calendar dot remains 8pt and readable', dot))
            check(dot['x'] >= grid['x'] - 0.5 and dot['y'] >= grid['y'] - 0.5 and (dot['x'] + dot['width'] <= grid['x'] + grid['width'] + 0.5) and (dot['y'] + dot['height'] <= grid['y'] + grid['height'] + 0.5), (size, group, 'Dot is contained in its native wrapping grid', dot, grid))

def check_everything_visible(size, frames):
    (width, height) = (211, 257) if size == '49mm' else (187, 223)
    keys = ['mode-title-everything'] + ['mode-dot-everything-' + item for item in expected_dots['everything']]
    for key in keys:
        frame = frames.get(key)
        check(frame is not None and frame['x'] >= 0 and (frame['y'] >= 0) and (frame['x'] + frame['width'] <= width + 0.5) and (frame['y'] + frame['height'] <= height + 0.5), (size, key, 'Everything name and calendar dots are visibly within the native screen after scrolling', frame))
no_peek = ['--debug-mode-peek-disable']
if args.main_captures_only:
    for (size, device) in devices:
        install_app(device)
        (state, _) = capture(size, device, 'main', flags=[*no_peek, '--reset-mode-peek'], expected_ids=expected['automatic'])
        check(state['path'] == [] and not state['learned'] and state['peekCount'] == 0, (size, 'Main recapture remains on undiscovered agenda without peek'))
    (args.output / f'{args.prefix}-main-recapture-checks.json').write_text(json.dumps(dict(checks=checks, scenarios=scenarios, scope='Original main agenda native screenshots after longer settling; includes date and system-clock pixel audits.'), indent=2) + '\n')
    print(f'All {checks} main recapture assertions passed across {len(scenarios)} scenarios.', flush=True)
    raise SystemExit(0)
if args.selector_bottom_only:
    for (size, device) in devices:
        install_app(device)
        (bottom, frames) = capture(size, device, 'selector-bottom', action='timeline-hold', flags=[*no_peek, '--debug-mode-selector-bottom'], expected_ids=expected['automatic'])
        check(bottom['path'] == ['modePicker'], (size, 'Scrolled selector remains on native selector route'))
        check_dots(size, bottom, frames)
        check_everything_visible(size, frames)
    (args.output / f'{args.prefix}-selector-bottom-checks.json').write_text(json.dumps(dict(checks=checks, scenarios=scenarios, scope='Native ScrollViewReader moves the same selector List to Everything; unaltered native captures and visible dot geometry.'), indent=2) + '\n')
    print(f'All {checks} selector-bottom assertions passed across {len(scenarios)} scenarios.', flush=True)
    raise SystemExit(0)
if args.tap_captures_only:
    for (size, device) in devices:
        install_app(device)
        for group in ['work', 'family', 'everything']:
            (selected, _) = capture(size, device, 'selected-' + group, action='tap-' + group, flags=no_peek, expected_ids=expected[group])
            check(selected['path'] == [], (size, group, 'Tap returns to main agenda'))
    (args.output / f'{args.prefix}-tap-recapture-checks.json').write_text(json.dumps(dict(checks=checks, scenarios=scenarios, scope='Original selected-mode native screenshots after longer settling; includes date and system-clock pixel audits.'), indent=2) + '\n')
    print(f'All {checks} selected-mode recapture assertions passed across {len(scenarios)} scenarios.', flush=True)
    raise SystemExit(0)
for (size, device) in devices:
    install_app(device)
    (state, frames) = capture(size, device, 'main', flags=[*no_peek, '--reset-mode-peek'], expected_ids=expected['automatic'])
    check(state['path'] == [] and (not state['learned']), (size, 'Reset argument restores undiscovered main agenda'))
    check(state['peekCount'] == 0, (size, 'Disable argument suppresses peek for deterministic checks'))
    check('plot' in frames and 'mode-picker-control' not in frames, (size, 'Main chart remains without Mode button'))
    (peek, _) = capture(size, device, 'peek', flags=['--reset-mode-peek', '--debug-mode-peek-capture'], expected_ids=expected['automatic'])
    check(peek['peekCount'] == 1 and peek['peeking'] and (not peek['learned']), (size, 'Silent peek runs while discovery flag is unset'))
    check(peek['hapticCount'] == 0, (size, 'The peek stays silent'))
    (completed, _) = capture(size, device, 'peek-completed', flags=['--reset-mode-peek'], expected_ids=expected['automatic'])
    check(completed['peekCount'] == 1 and (not completed['peeking']) and (not completed['learned']), (size, 'Peek completion alone leaves AppStorage flag unset'))
    (flick, _) = capture(size, device, 'flick', action='timeline-flick', flags=no_peek, expected_ids=expected['automatic'])
    check(flick['path'] == [] and (not flick['learned']) and (flick['hapticCount'] == 0), (size, 'Movement 9pt beyond shipped 8pt cancels hold without opening selector'))
    (hold, selector_frames) = capture(size, device, 'selector', action='timeline-hold', flags=no_peek, expected_ids=expected['automatic'])
    check(hold['path'] == ['modePicker'] and hold['learned'], (size, 'A still 0.5s hold opens selector and records discovery'))
    check(hold['shrinkCount'] == 1 and hold['hapticCount'] == 1, (size, 'Timeline completion uses exactly one shrink and haptic request; no touch-down effect is needed'))
    check(hold['rowActions'] == [], (size, 'Timeline hold does not invoke a row action'))
    check_dots(size, hold, selector_frames)
    (learned, _) = capture(size, device, 'learned-main', expected_ids=expected['automatic'])
    check(learned['learned'] and learned['peekCount'] == 0, (size, 'Discovery persists across relaunch and suppresses peek'))
    (forced, _) = capture(size, device, 'forced-peek', flags=['--force-mode-peek', '--debug-mode-peek-capture'], expected_ids=expected['automatic'])
    check(forced['learned'] and forced['peekCount'] == 1 and forced['peeking'], (size, 'Force argument replays animation without erasing learned flag'))
    for group in ['automatic', 'work', 'family', 'everything']:
        (selected, _) = capture(size, device, 'selected-' + group, action='tap-' + group, flags=no_peek, expected_ids=expected[group])
        check(selected['path'] == [], (size, group, 'Tap selection dismisses to main agenda'))
        check(selected['rowActions'] == ['tap:' + group] and selected['selectedGroup'] == group, (size, group, 'Normal tap invokes exactly one shared choose action'))
    for group in ['work', 'family', 'everything']:
        (editor, _) = capture(size, device, 'editor-' + group, action='row-hold-' + group, flags=no_peek, expected_ids=expected['automatic'])
        check(editor['path'] == ['modePicker', 'picker:' + group], (size, group, 'Mode row hold pushes calendar editor on native navigation stack'))
        check(editor['shrinkCount'] == 2 and editor['hapticCount'] == 2, (size, group, 'Row hold reuses the successful completion shrink and haptic request'))
        check(editor['rowActions'] == ['hold:' + group] and editor['selectedGroup'] == 'none', (size, group, 'Shared row hold path has no tap-select or release dismissal'))
    (all_hold, _) = capture(size, device, 'all-no-editor', action='row-hold-automatic', flags=no_peek, expected_ids=expected['automatic'])
    check(all_hold['path'] == ['modePicker'] and all_hold['hapticCount'] == 1, (size, 'All row has no calendar editor hold or extra haptic'))
    check(all_hold['rowActions'] == ['hold:automatic'], (size, 'An attempted All hold does not also invoke a tap-select'))
    (edited, _) = capture(size, device, 'membership-saved', action='edit-work', flags=no_peek)
    check(edited['selectionWorkIDs'] != selection['workIDs'], (size, 'Actual membership controller update changed Work checklist'))
    check(sorted(edited['selectionWorkIDs']) == sorted(edited['selectionPayloadWorkIDs']), (size, 'Membership change saved through existing shared selection payload'))
    check(sorted((item['id'] for item in edited['modeCalendarDots']['work'])) == sorted(edited['selectionPayloadWorkIDs']), (size, 'Editor membership updates immediately feed the selector dots from the shared store'))
    (back_editor, _) = capture(size, device, 'back-editor', action='back-editor', flags=no_peek, expected_ids=expected['automatic'])
    check(back_editor['path'] == ['modePicker'], (size, 'Native back from editor returns to selector'))
    (back_main, _) = capture(size, device, 'back-main', action='back-selector', flags=no_peek, expected_ids=expected['automatic'])
    check(back_main['path'] == [], (size, 'Native back from selector returns to main agenda'))
    (focus_mode, _) = capture(size, device, 'focus-work', flags=no_peek, focus=dict(mode='work'), expected_ids=expected['work'])
    (union, _) = capture(size, device, 'focus-union', flags=no_peek, focus=dict(), expected_ids=expected['automatic'])
    (bottom, bottom_frames) = capture(size, device, 'selector-bottom', action='timeline-hold', flags=[*no_peek, '--debug-mode-selector-bottom'], expected_ids=expected['automatic'])
    check_dots(size, bottom, bottom_frames)
    check_everything_visible(size, bottom_frames)
report = dict(checks=checks, scenarios=scenarios, fixture=fixture, selection=selection, catalog=catalog, timezone='America/New_York', injectedDateUTC='2026-11-24T17:15:00Z', smallestRuntime='Series 12 42mm; no 41mm runtime used', scope='Unaltered simctl native screenshots plus simulator-only fixtures invoking production interaction handlers and shared selection APIs.', limits='No synthetic contacts are injected. Handler fixtures and threshold logic cannot prove live finger momentum, deceleration, tactile haptics, edge rubber-band appearance, Crown hardware, or frame timing. Native scroll regression harness covers resting geometry and source contracts.')
(args.output / f'{args.prefix}-native-checks.json').write_text(json.dumps(report, indent=2) + '\n')
print(f'All {checks} native R26 mode assertions passed across {len(scenarios)} scenarios.', flush=True)
