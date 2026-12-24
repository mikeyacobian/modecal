#!/usr/bin/env python3
"""R25 mode regressions updated for R27 native Button and simultaneous holds.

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
parser.add_argument('--output', type=Path, default=Path('/tmp/modecal-r25'))
parser.add_argument('--size', choices=['42mm', '49mm'])
parser.add_argument('--prefix', default='r25-mode', help='Artifact filename prefix')
parser.add_argument('--settle-seconds', type=float, default=1.0)
parser.add_argument('--tap-captures-only', action='store_true', help='Recapture three selected-mode screens and audit native date/clock pixels')
args = parser.parse_args()
args.output.mkdir(parents=True, exist_ok=True)
bundle = 'com.mikeyacobian.modecal.codex'
devices = [('49mm', os.environ.get('MODECAL_SIM_49MM', '')),
           ('42mm', os.environ.get('MODECAL_SIM_42MM', ''))]
if args.size:
    devices = [(size, device) for size, device in devices if size == args.size]
checks = 0
scenarios = []


def check(condition, message):
    global checks
    assert condition, message
    checks += 1


def sim(*parts):
    return subprocess.check_output(['xcrun', 'simctl', *map(str, parts)], text=True,
        env={**os.environ, 'SIMCTL_CHILD_TZ': 'America/New_York'},
        stderr=subprocess.DEVNULL, timeout=45).strip()


def reference_date(value):
    parsed = datetime.fromisoformat(value.replace('Z', '+00:00'))
    if parsed.tzinfo is None:
        parsed = parsed.replace(tzinfo=ZoneInfo('America/New_York'))
    return parsed.timestamp() - 978307200


calendar_prefix = 'modecal.demo.calendar.'
calendar_ids = dict(work=calendar_prefix+'work', family=calendar_prefix+'family',
                    everything=calendar_prefix+'meetings', excluded=calendar_prefix+'shared')
colors = [dict(red=0.05, green=0.65, blue=0.68), dict(red=0.95, green=0.57, blue=0.15),
          dict(red=0.30, green=0.45, blue=0.92), dict(red=0.80, green=0.35, blue=0.70)]
fixture = [dict(id='r25-mode-'+group, title={'work':'Work sync', 'family':'Family time',
    'everything':'Project review', 'excluded':'Excluded calendar'}[group],
    start=reference_date('2026-11-24T12:00:00'), end=reference_date('2026-11-24T13:00:00'),
    set='family' if group == 'family' else 'work', calendarID=calendar_ids[group],
    calendarName=group.title(), calendarColor=colors[index])
    for index, group in enumerate(calendar_ids)]
selection = dict(workIDs=[], familyIDs=[], demoEnabled=False, demoWorkIDs=[calendar_ids['work']],
                 demoFamilyIDs=[calendar_ids['family']], demoEverythingIDs=[calendar_ids['everything']])
expected = dict(automatic=['r25-mode-work', 'r25-mode-family', 'r25-mode-everything'],
                work=['r25-mode-work'], family=['r25-mode-family'], everything=['r25-mode-everything'])

# Source assertions complement actual in-app state and unaltered screenshots.
agenda_source = Path('ModeCal/AgendaView.swift').read_text()
content_source = Path('ModeCal/ContentView.swift').read_text()
watch_source = '\n'.join(p.read_text() for p in Path('ModeCal').glob('*.swift'))
check('ScrollView(.horizontal' in agenda_source, 'The chart retains native horizontal ScrollView')
check('DragGesture(' not in agenda_source, 'No custom chart DragGesture intercepts native momentum')
check('.scrollBounceBehavior(.always' in agenda_source, 'Native horizontal bounce remains enabled')
check('pinnedViews: [.sectionHeaders]' in agenda_source, 'Sticky date sections remain native')
check('.digitalCrownRotation(' not in agenda_source, 'Horizontal chart does not capture Crown input')
hold_surface = content_source.split('struct ModeHoldSurface: ViewModifier {', 1)[1].split('struct CalendarPickerView:', 1)[0]
row_source = content_source.split('private struct ModePickerRow: View {', 1)[1].split('private struct ModeCalendarDots:', 1)[0]
check('.simultaneousGesture(' in hold_surface and '.onEnded { _ in completed() }' in hold_surface
      and 'maximumDistance: ModeHoldPolicy.maximumDistance)' in hold_surface,
      'Timeline acts only on a successful movement-limited simultaneous hold')
check(not any(retired in hold_surface for retired in ['@GestureState', '.updating(', '.onChanged', 'scaleEffect', '.gesture(', '.highPriorityGesture('])
      and 'timelinePressing' not in agenda_source,
      'Finger-down and scroll motion have no press scale or state side effect')
check('Button(action: activateFromShortTouch) { label }' in row_source
      and '.buttonStyle(.plain)' in row_source and '.simultaneousGesture(' in row_source
      and 'touchState.buttonActivated()' in row_source and 'touchState.holdSucceeded(allowsEditor: true)' in row_source
      and '.exclusively(' not in row_source,
      'Native mode Button taps are independently reachable; successful holds consume release')
check('matchedGeometryEffect' in watch_source and 'scaleEffect' in watch_source,
      'Successful completion and silent peek retain shared-geometry shrink transitions')
check('ModeHoldCompletion.perform' in watch_source and '.play(.start)' in watch_source,
      'The shared successful completion requests a stronger start haptic')
check('.contextMenu' not in watch_source, 'Mode presentation has no context menu')
for retired in ['ContentRoute.timeline', 'timelinePage', 'overview(at:', '--open-'+'timeline']:
    check(retired not in content_source+agenda_source, ('Retired full-screen timeline API absent', retired))
check('NavigationLink("Timeline"' not in watch_source, 'Main screen has no Timeline control')
check('watch-mode-picker"' not in agenda_source and 'mode-picker-control' not in agenda_source,
      'Main screen has no Mode button frame or accessibility control')
check('TipKit' not in watch_source and 'ProgressView' not in watch_source,
      'Mode interaction introduces no TipKit or progress view')

def action_finished(state, action):
    """Wait for the requested action after any intermediate selector report."""
    if not action or action in ['timeline-hold', 'timeline-flick']:
        return True
    if action.startswith('tap-'):
        return state['path'] == [] and state['rowActions'] == ['tap:' + action.removeprefix('tap-')]
    if action.startswith('row-hold-'):
        group = action.removeprefix('row-hold-')
        path = ['modePicker'] + ([] if group == 'automatic' else ['picker:' + group])
        return state['path'] == path and state['rowActions'] == ['hold:' + group]
    if action == 'edit-work':
        return state['selectionWorkIDs'] != selection['demoWorkIDs']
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
    payload = dict(selection=selection, calendars=[], updatedAt=time.time()-978307200+1)
    base = ['--demo-data', '--agenda-top', '--debug-clock-off', '--debug-suppress-haptic-playback', '--debug-date', '2026-11-24T17:15:00Z',
        '--debug-selection-payload', json.dumps(payload), '--debug-default-ids', calendar_ids['everything'],
        '--debug-events-payload', json.dumps(fixture)]
    if focus is None:
        base += ['--debug-focus-clear']
    else:
        base += ['--debug-focus-payload', json.dumps(dict(selection=focus,
                                                       updatedAt=time.time()-978307200+2))]
    if action:
        base += ['--debug-mode-action', action]
    sim('launch', '--terminate-running-process', device, bundle, *base, *flags,
        '--debug-frame-report', frame_file.name, '--debug-mode-report', state_file.name)
    deadline = time.monotonic()+15
    state = None
    while time.monotonic() < deadline:
        if state_file.exists():
            state = json.loads(state_file.read_text())
            if action_finished(state, action):
                break
        time.sleep(0.1)
    check(state_file.exists(), (name, 'Production in-app handler state report exists'))
    check(state is not None and action_finished(state, action), (name, 'Requested fixture reached its terminal state', state))
    # Native push/pop can still be rendering after its handler has finished.
    # Capture the intentional debug-slowed peek immediately; settle ordinary routes.
    if not state.get('peeking', False):
        time.sleep(args.settle_seconds)
    frames = json.loads(frame_file.read_text()) if frame_file.exists() else {}
    shot = args.output / f'{name}.png'
    sim('io', device, 'screenshot', shot)
    with Image.open(shot) as image:
        check(image.format == 'PNG' and image.size == ((422, 514) if size == '49mm' else (374, 446)),
              (name, 'Unaltered screenshot matches genuine simulator runtime size', image.size))
        dimensions = image.size
        header_ink = {}
        if args.tap_captures_only:
            rgb = image.convert('RGB')
            reserved = frames.get('clock-reserved')
            dates = [frame for key, frame in frames.items() if key.startswith('sticky-')]
            date = min(dates, key=lambda frame: abs(frame['y']-reserved['y'])) if dates and reserved else None
            for label, frame in [('clock', reserved), ('date', date)]:
                if frame:
                    box = tuple(round(value*2) for value in
                        (frame['x'], frame['y'], frame['x']+frame['width'], frame['y']+frame['height']))
                    header_ink[label] = sum(min(pixel)>100 for pixel in rgb.crop(box).getdata())
    result = dict(name=name, device=device, size=size, action=action,
        flags=list(flags), focus=focus, state=state, frames=frames, screenshot=str(shot.resolve()),
        pngDimensions=dimensions, headerInkPixels=header_ink, screenshotSettleSeconds=args.settle_seconds, sha256=hashlib.sha256(shot.read_bytes()).hexdigest(),
        invocation='Simulator-only in-app handler fixture; no injected finger touch')
    (args.output / f'{name}.json').write_text(json.dumps(result, indent=2)+'\n')
    if args.tap_captures_only:
        check(header_ink.get('clock', 0) > 60 and header_ink.get('date', 0) > 30,
              (name, 'Native date and system clock are visibly painted after selection', header_ink))
    check(state['minimumDuration'] == 0.5 and state['maximumDistance'] == 8,
          (name, 'Actual shipped hold thresholds are 0.5s and 8pt', state))
    check(sorted(state['agendaCalendarIDs']) == sorted(state['timelineCalendarIDs']),
          (name, 'List and timeline resolve the identical calendar set', state))
    check(sorted(state['agendaOverlapEventIDs']) == sorted(state['timelineEventIDs']),
          (name, 'List and timeline have identical event IDs over the chart horizon', state))
    check('r25-mode-excluded' not in state['agendaEventIDs']+state['timelineEventIDs'],
          (name, 'Calendar selected in no mode never appears', state))
    if expected_ids is not None:
        check(sorted(state['timelineEventIDs']) == sorted(expected_ids),
              (name, 'Expected filtered native timeline event IDs', state))
        check(sorted(state['agendaEventIDs']) == sorted(expected_ids),
              (name, 'Expected filtered native vertical event IDs', state))
    scenarios.append(result)
    print('PASS:', name, flush=True)
    return state, frames


no_peek = ['--debug-mode-peek-disable']
if args.tap_captures_only:
    for size, device in devices:
        sim('install', device, args.app.resolve())
        for group in ['work', 'family', 'everything']:
            selected, _ = capture(size, device, 'selected-'+group, action='tap-'+group,
                                  flags=no_peek, expected_ids=expected[group])
            check(selected['path'] == [], (size, group, 'Tap returns to main agenda'))
    (args.output / f'{args.prefix}-tap-recapture-checks.json').write_text(json.dumps(dict(
        checks=checks, scenarios=scenarios,
        scope='Original selected-mode native screenshots after longer settling; includes date and system-clock pixel audits.'), indent=2)+'\n')
    print(f'All {checks} selected-mode recapture assertions passed across {len(scenarios)} scenarios.', flush=True)
    raise SystemExit(0)
for size, device in devices:
    sim('install', device, args.app.resolve())
    state, frames = capture(size, device, 'main', flags=[*no_peek, '--reset-mode-peek'], expected_ids=expected['automatic'])
    check(state['path'] == [] and not state['learned'], (size, 'Reset argument restores undiscovered main agenda'))
    check(state['peekCount'] == 0, (size, 'Disable argument suppresses peek for deterministic checks'))
    check('plot' in frames and 'mode-picker-control' not in frames, (size, 'Main chart remains without Mode button'))
    peek, _ = capture(size, device, 'peek', flags=['--reset-mode-peek', '--debug-mode-peek-capture'],
                      expected_ids=expected['automatic'])
    check(peek['peekCount'] == 1 and peek['peeking'] and not peek['learned'], (size, 'Silent peek runs while discovery flag is unset'))
    check(peek['hapticCount'] == 0, (size, 'The peek stays silent'))
    completed, _ = capture(size, device, 'peek-completed', flags=['--reset-mode-peek'], expected_ids=expected['automatic'])
    check(completed['peekCount'] == 1 and not completed['peeking'] and not completed['learned'], (size, 'Peek completion alone leaves AppStorage flag unset'))
    flick, _ = capture(size, device, 'flick', action='timeline-flick', flags=no_peek, expected_ids=expected['automatic'])
    check(flick['path'] == [] and not flick['learned'] and flick['hapticCount'] == 0,
          (size, 'Movement 9pt beyond shipped 8pt cancels hold without opening selector'))
    hold, _ = capture(size, device, 'selector', action='timeline-hold', flags=no_peek, expected_ids=expected['automatic'])
    check(hold['path'] == ['modePicker'] and hold['learned'], (size, 'A still 0.5s hold opens selector and records discovery'))
    check(hold['shrinkCount'] == 1 and hold['hapticCount'] == 1,
          (size, 'Timeline completion uses exactly one shrink and haptic request'))
    learned, _ = capture(size, device, 'learned-main', expected_ids=expected['automatic'])
    check(learned['learned'] and learned['peekCount'] == 0, (size, 'Discovery persists across relaunch and suppresses peek'))
    forced, _ = capture(size, device, 'forced-peek', flags=['--force-mode-peek', '--debug-mode-peek-capture'],
                        expected_ids=expected['automatic'])
    check(forced['learned'] and forced['peekCount'] == 1 and forced['peeking'], (size, 'Force argument replays animation without erasing learned flag'))
    for group in ['automatic', 'work', 'family', 'everything']:
        selected, _ = capture(size, device, 'selected-'+group, action='tap-'+group, flags=no_peek, expected_ids=expected[group])
        check(selected['path'] == [], (size, group, 'Tap selection dismisses to main agenda'))
    for group in ['work', 'family', 'everything']:
        editor, _ = capture(size, device, 'editor-'+group, action='row-hold-'+group, flags=no_peek, expected_ids=expected['automatic'])
        check(editor['path'] == ['modePicker', 'picker:'+group], (size, group, 'Mode row hold pushes calendar editor on native navigation stack'))
        check(editor['shrinkCount'] == 2 and editor['hapticCount'] == 2,
              (size, group, 'Row hold reuses timeline completion shrink and haptic request'))
    all_hold, _ = capture(size, device, 'all-no-editor', action='row-hold-automatic', flags=no_peek, expected_ids=expected['automatic'])
    check(all_hold['path'] == ['modePicker'] and all_hold['hapticCount'] == 1,
          (size, 'All row has no calendar editor hold or extra haptic'))
    edited, _ = capture(size, device, 'membership-saved', action='edit-work', flags=no_peek)
    check(edited['selectionWorkIDs'] != selection['demoWorkIDs'], (size, 'Actual membership controller update changed Work checklist'))
    check(sorted(edited['selectionWorkIDs']) == sorted(edited['selectionPayloadWorkIDs']),
          (size, 'Membership change saved through existing shared selection payload'))
    back_editor, _ = capture(size, device, 'back-editor', action='back-editor', flags=no_peek, expected_ids=expected['automatic'])
    check(back_editor['path'] == ['modePicker'], (size, 'Native back from editor returns to selector'))
    back_main, _ = capture(size, device, 'back-main', action='back-selector', flags=no_peek, expected_ids=expected['automatic'])
    check(back_main['path'] == [], (size, 'Native back from selector returns to main agenda'))
    focus_mode, _ = capture(size, device, 'focus-work', flags=no_peek, focus=dict(mode='work'), expected_ids=expected['work'])
    union, _ = capture(size, device, 'focus-union', flags=no_peek, focus=dict(), expected_ids=expected['automatic'])

report = dict(checks=checks, scenarios=scenarios, fixture=fixture, selection=selection,
    timezone='America/New_York', injectedDateUTC='2026-11-24T17:15:00Z',
    smallestRuntime='Series 12 42mm; no 41mm runtime used',
    scope='Unaltered simctl native screenshots plus simulator-only fixtures invoking production interaction handlers and shared selection APIs.',
    limits='No synthetic contacts are injected. Handler fixtures and threshold logic cannot prove live finger momentum, deceleration, tactile haptics, edge rubber-band appearance, Crown hardware, or frame timing. Native scroll regression harness covers resting geometry and source contracts.')
(args.output / f'{args.prefix}-native-checks.json').write_text(json.dumps(report, indent=2)+'\n')
print(f'All {checks} native R25 mode assertions passed across {len(scenarios)} scenarios.', flush=True)
