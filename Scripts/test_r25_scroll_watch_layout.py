#!/usr/bin/env python3
"""R25 native horizontal-scroll headless checks and original simulator captures.

Build the Debug watchsimulator app first. Debug start/Now hooks position the real
native ScrollView; these captures are not synthetic finger swipes and do not
measure finger momentum, edge deformation, or frame rate. No GUI app is launched.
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
args = parser.parse_args()
args.output.mkdir(parents=True, exist_ok=True)
bundle = 'com.mikeyacobian.modecal.codex'
devices = [('49mm', os.environ.get('MODECAL_SIM_49MM', '')),
           ('42mm', os.environ.get('MODECAL_SIM_42MM', ''))]
checks = 0
scenarios = []


def check(condition, message):
    global checks
    assert condition, message
    checks += 1


def sim(*parts):
    return subprocess.check_output(['xcrun', 'simctl', *map(str, parts)], text=True,
        env={**os.environ, 'SIMCTL_CHILD_TZ': 'America/New_York'},
        stderr=subprocess.DEVNULL).strip()


def reference_date(value):
    parsed = datetime.fromisoformat(value.replace('Z', '+00:00'))
    if parsed.tzinfo is None:
        parsed = parsed.replace(tzinfo=ZoneInfo('America/New_York'))
    return parsed.timestamp() - 978307200


def event(identifier, title, start, end, color):
    return dict(id=identifier, title=title, start=reference_date(start), end=reference_date(end),
        set='work', calendarID='modecal.demo.calendar.work', calendarName='Work', calendarColor=color)


colors = [dict(red=0.05, green=0.65, blue=0.68), dict(red=0.30, green=0.45, blue=0.92),
          dict(red=0.80, green=0.35, blue=0.70), dict(red=0.95, green=0.65, blue=0.20)]
fixture = [event('r25-scroll-solo', 'Work sync', '2026-11-24T12:00:00', '2026-11-24T13:00:00', colors[0])]
fixture += [event(f'r25-scroll-four-{i}', f'Overlap {i+1}', '2026-11-24T18:00:00', '2026-11-24T19:00:00', color)
            for i, color in enumerate(colors)]
fixture += [event('r25-scroll-tomorrow', 'Tomorrow sync', '2026-11-25T01:00:00', '2026-11-25T02:00:00', colors[1])]
now = '2026-11-24T17:15:00Z'
now_start = reference_date('2026-11-24T12:00:00')
base = ['--demo-data', '--debug-clock-off', '--debug-date', now, '--debug-focus-clear',
        '--display-group', 'automatic', '--debug-watch-override', 'automatic',
        '--debug-default-ids', '*', '--debug-events-payload', json.dumps(fixture)]

# Vision reads the original screenshot and stores observations separately.
ocr_source = args.output / 'r25-scroll-vision-ocr.swift'
ocr_source.write_text('''import Foundation
import Vision
let request = VNRecognizeTextRequest()
request.recognitionLevel = .accurate
request.usesLanguageCorrection = false
try VNImageRequestHandler(url: URL(fileURLWithPath: CommandLine.arguments[1])).perform([request])
let rows: [[String: Any]] = (request.results ?? []).compactMap { row in
    guard let text = row.topCandidates(1).first?.string else { return nil }
    return ["text": text, "x": row.boundingBox.minX, "y": row.boundingBox.minY,
            "width": row.boundingBox.width, "height": row.boundingBox.height]
}
print(String(data: try JSONSerialization.data(withJSONObject: rows), encoding: .utf8)!)
''')
ocr = args.output / 'r25-scroll-vision-ocr'
subprocess.run(['swiftc', str(ocr_source), '-o', str(ocr)], check=True)

source = Path('ModeCal/AgendaView.swift').read_text()
check('ScrollView(.horizontal' in source, 'App chart uses native horizontal ScrollView')
check('DragGesture(' not in source, 'Agenda chart has no custom DragGesture time scrub')
check('.paging' not in source and '.viewAligned' not in source,
      'Native browse view has no paging or interval snap target behavior')
check('.scrollBounceBehavior(.always' in source, 'Native horizontal scroll explicitly enables bounce')
check('pinnedViews: [.sectionHeaders]' in source, 'Agenda retains native pinned date sections')
check('.digitalCrownRotation(' not in source, 'Horizontal chart does not capture the Digital Crown')


def capture(size, device, stem, start=None, lane_count=1, returned=False, boundary=None):
    name = f'r25-scroll-{stem}-{size}'
    container = Path(sim('get_app_container', device, bundle, 'data'))
    frame_report = container / 'Documents' / f'{name}-frames.json'
    state_report = container / 'Documents' / f'{name}-state.json'
    frame_report.unlink(missing_ok=True)
    state_report.unlink(missing_ok=True)
    flags = ['--agenda-top', '--debug-mode-peek-disable']
    if start:
        flags += ['--debug-timeline-start', start]
    if returned:
        flags += ['--debug-timeline-return-now']
    if boundary:
        flags += ['--debug-boundary', boundary]
    sim('launch', '--terminate-running-process', device, bundle, *base, *flags,
        '--debug-frame-report', frame_report.name, '--debug-timeline-report', state_report.name)
    deadline = time.monotonic() + 12
    while time.monotonic() < deadline:
        if frame_report.exists() and (state_report.exists() or boundary):
            break
        time.sleep(0.1)
    # Allow native scroll coordinate application and the existing sticky-boundary hook to settle.
    time.sleep(2)
    check(frame_report.exists(), (name, 'actual SwiftUI frame report exists'))
    frames = json.loads(frame_report.read_text())
    check(state_report.exists(), (name, 'actual native scroll state report exists'))
    state = json.loads(state_report.read_text())
    shot = args.output / f'{name}.png'
    sim('io', device, 'screenshot', shot)
    try:
        observations = json.loads(subprocess.check_output([str(ocr), str(shot)], text=True, timeout=30))
    except subprocess.TimeoutExpired:
        observations = []
        print('OCR timed out; original screenshot, geometry, and scroll state saved:', name, flush=True)
    text = '\n'.join(row['text'] for row in observations)
    # The native scroller aligns coordinates to physical pixels (0.5pt at 2x).
    position_tolerance = 4*3600 / frames['plot']['width'] * 0.51 + 1 if 'plot' in frames else 60
    check('mode' not in frames, (name, 'union fallback reserves no mode label row'))
    if text:
        check('no focus' not in text.lower() and 'swipe to browse' not in text.lower(),
              (name, 'no retired labels', text))
    if not boundary:
        check(state['laneCount'] == lane_count, (name, 'visible-window overlap drives row count', state))
        check(state['followingNow'] == (start is None or returned), (name, 'Now tracking state', state))
        expected_start = now_start if start is None or returned else min(state['maximumStart'], max(state['minimumStart'], reference_date(start)))
        check(abs(state['start'] - expected_start) < position_tolerance, (name, 'actual visible native scroll start', state, expected_start))
        check(state['minimumStart'] - position_tolerance <= state['start'] <= state['maximumStart'] + position_tolerance,
              (name, 'resting viewport remains in browse range', state))
        check(abs(state['minimumStart'] - reference_date('2026-11-24T00:00:00')) < 1,
              (name, 'browse starts at today midnight', state))
        check(abs(state['maximumStart'] + 4*3600 - reference_date(now) - 48*3600) < 1,
              (name, 'browse end retains existing 48-hour horizon', state))
    if not boundary:
        check('plot' in frames and abs(frames['plot']['height'] - 69) < 0.5,
              (name, 'compact plot retains 69pt height', frames))
        check('browse-controls' in frames and frames['plot']['y']+frames['plot']['height'] <= frames['browse-controls']['y']+0.5,
              (name, 'Now controls remain below compact plot'))
        check('mode-picker-control' not in frames, (name, 'removed Mode control stays absent'))
    check('clock-reserved' in frames, (name, 'system clock reservation remains'))
    headers = [frame for key, frame in frames.items() if key.startswith('sticky-')]
    check(bool(headers), (name, 'actual sticky date text remains'))
    reserved = frames['clock-reserved']
    check(all(frame['x']+frame['width'] <= reserved['x']+0.5 for frame in headers),
          (name, 'date text ends before reserved clock strip'))
    with Image.open(shot) as image:
        check(image.format == 'PNG' and image.width > 300 and image.height > 350,
              (name, 'unaltered native screenshot PNG dimensions', image.size))
        dimensions = image.size
        rgb = image.convert('RGB')
        reserved = frames['clock-reserved']
        headers = [frame for key, frame in frames.items() if key.startswith('sticky-')]
        header = min(headers, key=lambda frame: abs(frame['y']-reserved['y']))
        visible_controls = [('sticky date', header)]
        for label, frame in visible_controls:
            box = tuple(round(value*2) for value in
                (frame['x'], frame['y'], frame['x']+frame['width'], frame['y']+frame['height']))
            ink = sum(min(pixel)>100 for pixel in rgb.crop(box).getdata())
            check(ink > 30, (name, label, 'measured frame contains actual visible native text pixels', box, ink))
        if not boundary:
            plot = frames['plot']
            full_columns = [frame for key, frame in frames.items() if key.startswith('weather-row-')
                and frame['x'] >= plot['x']-0.5 and frame['x']+frame['width'] <= plot['x']+plot['width']+0.5]
            check(len(full_columns) >= 3, (name, 'at least three complete native weather columns in four-hour viewport'))
            rgb = image.convert('RGB')
            for frame in full_columns:
                box = tuple(round(value*2) for value in
                    (frame['x']+1, frame['y'], frame['x']+frame['width']-1, frame['y']+frame['height']-1))
                region = rgb.crop(box)
                ink = sum(min(pixel)>100 for pixel in region.getdata())
                check(ink > 35, (name, 'weather column has visible hour/icon/temperature ink, not only measured offscreen layout', box, ink))
    result = dict(name=name, device=device, size=size,
        requestedStart=start, requestedStartReferenceSeconds=reference_date(start) if start else None, returnedToNow=returned, boundary=boundary,
        frames=frames, state=state, nativePixelPositionToleranceSeconds=position_tolerance, ocr=observations, screenshot=str(shot.resolve()),
        pngDimensions=dimensions, sha256=hashlib.sha256(shot.read_bytes()).hexdigest())
    (args.output / f'{name}.json').write_text(json.dumps(result, indent=2)+'\n')
    scenarios.append(result)
    print('PASS:', name, 'laneCount=', state.get('laneCount'), 'start=', state.get('start'), flush=True)
    return result


for size, device in devices:
    sim('install', device, args.app.resolve())
    at_now = capture(size, device, 'agenda-now')
    before = capture(size, device, 'agenda-before-overlap', '2026-11-24T19:00:00Z')  # 14:00 Eastern
    overlap = capture(size, device, 'agenda-four-overlap', '2026-11-24T20:00:00Z', lane_count=4)
    midbrowse = capture(size, device, 'agenda-midbrowse', '2026-11-24T20:07:13Z', lane_count=4)
    after = capture(size, device, 'agenda-after-overlap', '2026-11-25T00:00:00Z')
    restored = capture(size, device, 'agenda-returned-now', '2026-11-24T20:07:13Z', returned=True)
    check(before['state']['laneCount'] == 1 and overlap['state']['laneCount'] == 4 and after['state']['laneCount'] == 1,
          (size, 'same cached day grows from one to four rows and shrinks after busy region leaves'))
    check(abs(midbrowse['state']['start'] - reference_date('2026-11-24T20:07:13Z')) < midbrowse['nativePixelPositionToleranceSeconds'],
          (size, 'native pixel-aligned browse position has no 30-minute interval quantization'))
    check(restored['state']['followingNow'] and abs(restored['state']['start'] - at_now['state']['start']) < 1,
          (size, 'same Now action restores original live 4-hour window'))
    if size == '49mm':
        capture(size, device, 'agenda-earlier-edge', '2026-11-23T05:00:00Z')
        capture(size, device, 'agenda-later-edge', '2026-11-28T05:00:00Z')
    capture(size, device, 'sticky-boundary', boundary='after')

report = dict(checks=checks, scenarios=scenarios, fixture=fixture, injectedDateUTC=now,
    timezone='America/New_York', smallestRuntime='Series 12 42mm; no 41mm runtime used',
    scope='Original simctl screenshots and actual native ScrollViewReader coordinate fixtures. No GUI; no physical-device operations.',
    limits='Programmatic start/Now fixtures verify layout, range at rest, visible lanes, and return to live tracking. They do not synthesize finger-up, prove momentum/rubber-band shape, exercise Crown hardware, or measure 60 fps.',
    frameMeasurement='No new frame-time claim in this pass. The earlier R25 attempt in /tmp/modecal-r25/r25-scroll-frame-measurement-attempt.txt recorded that Animation Hitches was unsupported on this simulator platform.')
(args.output / 'r25-scroll-native-checks.json').write_text(json.dumps(report, indent=2)+'\n')
print(f'All {checks} native R25 scroll assertions passed across {len(scenarios)} scenarios.', flush=True)
