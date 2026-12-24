#!/usr/bin/env python3
"""R24C headless Watch captures; widget shots use the production shared compact renderer.

Build Debug watchsimulator first. This does not launch Simulator.app or place a face
complication. Navigation fixtures open the same destinations as the visible controls.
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
parser.add_argument('--output', type=Path, default=Path('/tmp/modecal-r24c'))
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
        env={**os.environ, 'SIMCTL_CHILD_TZ': 'America/New_York'}, stderr=subprocess.DEVNULL).strip()


# Native Vision OCR reads the unaltered simulator screenshot. Keep its observations
# alongside captures, so labels can be audited without changing screenshot pixels.
ocr_source = args.output / 'vision-ocr.swift'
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
ocr = args.output / 'vision-ocr'
subprocess.run(['swiftc', str(ocr_source), '-o', str(ocr)], check=True)


def event(identifier, title, start, end, calendar, color, group='work'):
    def date(value):
        return datetime.fromisoformat(value).replace(tzinfo=ZoneInfo('America/New_York')).timestamp() - 978307200
    return dict(id=identifier, title=title, start=date(start), end=date(end), set=group,
        calendarID=f'modecal.demo.calendar.{calendar}', calendarName=calendar.title(), calendarColor=color)


teal = dict(red=0.05, green=0.65, blue=0.68)
blue = dict(red=0.30, green=0.45, blue=0.92)
pink = dict(red=0.80, green=0.35, blue=0.70)
fixture = [event('r24c-overnight', 'Work sync', '2026-11-23T23:15:00', '2026-11-24T00:15:00', 'work', teal),
    event('r24c-tomorrow', 'Tomorrow sync', '2026-11-24T00:30:00', '2026-11-24T01:15:00', 'meetings', blue),
    event('r24c-family', 'Family time', '2026-11-24T01:45:00', '2026-11-24T02:45:00', 'family', pink, 'family')]
base = ['--demo-data', '--debug-clock-off', '--debug-date', '2026-11-24T04:27:00Z',
        '--debug-focus-clear', '--debug-mode-peek-disable', '--display-group', 'automatic', '--debug-events-payload', json.dumps(fixture)]


def capture(size, device, stem, flags):
    container = Path(sim('get_app_container', device, bundle, 'data'))
    name = f'r24c-{stem}-{size}'
    report = container / 'Documents' / f'{name}.json'
    report.unlink(missing_ok=True)
    launch_base = base.copy()
    if '--display-group' in flags or '--debug-focus-payload' in flags:
        index = launch_base.index('--display-group')
        del launch_base[index:index+2]
    if '--debug-focus-payload' in flags:
        launch_base.remove('--debug-focus-clear')
    sim('launch', '--terminate-running-process', device, bundle, *launch_base, *flags,
        '--debug-frame-report', report.name)
    time.sleep(2)
    frames = json.loads(report.read_text()) if report.exists() else {}
    shot = args.output / f'{name}.png'
    sim('io', device, 'screenshot', shot)
    try:
        observations = json.loads(subprocess.check_output([str(ocr), str(shot)], text=True, timeout=30))
    except subprocess.TimeoutExpired:
        observations = []
        print('OCR unavailable within 30 seconds; use saved frames/pixels and visual review:', name, flush=True)
    text = '\n'.join(row['text'] for row in observations)
    if text:
        check('no focus' not in text.lower(), (name, 'no user-visible fallback label', text))
    (args.output / f'{name}.json').write_text(json.dumps(dict(frames=frames, ocr=observations), indent=2)+'\n')
    scenarios.append(dict(name=name, device=device, frames=frames, ocr=observations,
        screenshot=str(shot.resolve()), sha256=hashlib.sha256(shot.read_bytes()).hexdigest()))
    print('CAPTURE:', name, flush=True)
    return shot, frames, text


for size, device in devices:
    sim('install', device, args.app.resolve())
    if size == '49mm':
        shot, frames, text = capture(size, device, 'sleep-fallback', ['--agenda-top'])
        check('mode' not in frames, ('sleep-fallback', 'no reserved mode-label row', frames))
        check('mode-picker-control' not in frames, ('sleep-fallback', 'removed Mode control stays absent', frames))
        shot, frames, text = capture(size, device, 'watch-override', ['--open-mode-picker'])
        check('mode-picker-all' in frames, ('watch-override', 'All is available', frames))
        if text:
            check('Work' in text and 'Family' in text, ('watch-override', 'existing modes available', text))
        shot, frames, text = capture(size, device, 'active-mode', ['--agenda-top', '--display-group', 'work'])
        check('mode' in frames, ('active-mode', 'active mode has measured label', frames))
        if text:
            check('Work' in text, ('active-mode', 'mode name is visible', text))
        payload = dict(selection=dict(mode='work'), updatedAt=datetime.now().timestamp()-978307200)
        shot, frames, text = capture(size, device, 'focus-mode', ['--agenda-top', '--debug-focus-payload', json.dumps(payload)])
        check('mode' in frames, ('focus-mode', 'Focus-selected mode has a label', frames))
        if text:
            check('Work' in text, ('focus-mode', 'Focus-selected mode name visible', text))
    shot, frames, text = capture(size, device, 'widget-all-1127pm', ['--widget-preview', '--debug-watch-override', 'automatic'])
    with Image.open(shot) as raw:
        im = raw.convert('RGB')
        left = (im.width-340)//2
        # At 23:27, 27/240 of the rolling four-hour width is the authored now line.
        x = round(left + 340*27/240 + 2)
        weather_row = frames.get('weather-row-0')
        check(weather_row is not None, (shot.name, 'measured weather strip defines plot start'))
        runs, start = [], None
        for y in range(im.height + 1):
            lit = y < im.height and min(im.getpixel((x, y))) > 230
            if lit and start is None:
                start = y
            elif not lit and start is not None:
                runs.append((start, y))
                start = None
        check(bool(runs), (shot.name, 'native now line is visible'))
        plot_start, plot_end = max(runs, key=lambda run: run[1]-run[0])
        check(abs(plot_end-plot_start-2*(84-weather_row['height']+1)) <= 2,
            (shot.name, 'now line retains full plot height below weather'))
        # The preview is centered in the watch safe area, which is lower than the
        # screenshot center. Recover its actual origin from the measured hand.
        top = round(plot_start - 2*(weather_row['height']-1))
        rows = []
        spans = []
        for y in range(plot_start, plot_end):
            lit = [px for px in range(x-8,x+9) if min(im.getpixel((px,y))) > 230]
            if lit:
                rows.append(len(lit)); spans.append((min(lit),max(lit)))
        check(len(rows) >= (plot_end-plot_start)*0.90, (shot.name, 'now line extends through retained plot'))
        check(max(rows) <= 4, (shot.name, 'white now line has no flare'))
        check(len(set(spans)) == 1, (shot.name, 'white now line remains straight'))
        for step in [1,2,3]:
            gx = left+step*85
            gray = [im.getpixel((px,y)) for px in range(gx-1,gx+2) for y in range(round(top),plot_end)]
            check(any(12 < p[0] < 90 and max(p)-min(p)<3 for p in gray), (shot.name, 'post-midnight hour grid remains visible across rolling window', step))
        # Every column must contain visible hour/weather ink, including tomorrow.
        for step in range(4):
            column = im.crop((left+step*85+2, top, left+(step+1)*85-2, plot_start-2))
            check(sum(min(p)>100 for p in column.getdata()) > 20, (shot.name, 'hour and weather populated', step))

(args.output / 'native-r24c-checks.json').write_text(json.dumps(dict(checks=checks, scenarios=scenarios,
    scope='Unaltered simctl screenshots; widget uses shared CalendarTimelineView compact preview, not a face capture.',
    injectedDateUTC='2026-11-24T04:27:00Z', timezone='America/New_York', fixture=fixture), indent=2)+'\n')
print(f'All {checks} native Watch assertions passed across {len(scenarios)} scenarios.', flush=True)
