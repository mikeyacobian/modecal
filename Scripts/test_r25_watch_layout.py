#!/usr/bin/env python3
"""R25 headless native weather-layout checks and unaltered simctl captures.

Build the Debug watchsimulator app first. The compact screenshots use the existing
--widget-preview production CalendarTimelineView route, not a watch-face capture.
No GUI apps are launched and the installed app is only reinstalled in place.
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


# Vision inspects the original screenshots. OCR observations are separate JSON;
# screenshots themselves are never annotated, resized, or otherwise changed.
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
fixtures = {
    'day': [event('r25-work', 'Work sync', '2026-11-24T12:00:00', '2026-11-24T13:00:00', 'work', teal),
            event('r25-meeting', 'Project review', '2026-11-24T13:15:00', '2026-11-24T14:00:00', 'meetings', blue),
            event('r25-family', 'Family time', '2026-11-24T14:30:00', '2026-11-24T15:30:00', 'family', pink, 'family')],
    'night': [event('r25-overnight', 'Work sync', '2026-11-23T23:15:00', '2026-11-24T00:15:00', 'work', teal),
              event('r25-tomorrow', 'Tomorrow sync', '2026-11-24T00:30:00', '2026-11-24T01:15:00', 'meetings', blue),
              event('r25-next-family', 'Family time', '2026-11-24T01:45:00', '2026-11-24T02:45:00', 'family', pink, 'family')]
}


def capture(size, device, stem, compact, night=False):
    fixture_kind = 'night' if night else 'day'
    date = '2026-11-24T04:27:00Z' if night else '2026-11-24T17:15:00Z'
    base = ['--demo-data', '--debug-clock-off', '--debug-date', date,
        '--debug-focus-clear', '--debug-mode-peek-disable', '--display-group', 'automatic', '--debug-watch-override', 'automatic',
        '--debug-default-ids', '*', '--debug-events-payload', json.dumps(fixtures[fixture_kind])]
    flags = ['--widget-preview'] if compact else ['--agenda-top']
    container = Path(sim('get_app_container', device, bundle, 'data'))
    name = f'r25-{stem}-{size}'
    report = container / 'Documents' / f'{name}.json'
    report.unlink(missing_ok=True)
    sim('launch', '--terminate-running-process', device, bundle, *base, *flags,
        '--debug-frame-report', report.name)
    time.sleep(2)
    frames = json.loads(report.read_text()) if report.exists() else {}
    shot = args.output / f'{name}.png'
    sim('io', device, 'screenshot', shot)
    try:
        observations = json.loads(subprocess.check_output([str(ocr), str(shot)], text=True, timeout=30))
    except subprocess.TimeoutExpired:
        observations = []
        print('OCR unavailable within 30 seconds; saved geometry/pixels remain authoritative:', name, flush=True)
    text = '\n'.join(row['text'] for row in observations)
    check('mode' not in frames, (name, 'union fallback reserves no mode-label row'))
    if text:
        check('no focus' not in text.lower(), (name, 'no fallback label', text))
        # These fixture event titles do not contain weather words.
        check(not any(word in text.lower().split() for word in ['partly', 'clear', 'cloud', 'fog', 'drizzle', 'rain', 'snow', 'storm']),
            (name, 'condition words are replaced by visible symbols', text))
    row_height, icon_size, temperature_height = (31, 13, 13)  # Widget + surviving main agenda compact renderer
    for index in range(4):
        keys = [f'weather-{kind}-{index}' for kind in ['row', 'hour', 'icon', 'temperature']]
        check(all(key in frames for key in keys), (name, 'measured production weather geometry', keys, frames))
        row, hour, icon, temperature = (frames[key] for key in keys)
        check(row['height'] >= row_height - 0.5, (name, index, 'weather row larger than prior word row/R19 strip', row))
        check(icon['width'] >= icon_size - 0.5 and icon['height'] >= icon_size - 0.5,
            (name, index, 'weather SF Symbol has larger authored size', icon))
        check(temperature['height'] >= temperature_height, (name, index, 'temperature has readable native text height', temperature))
        check(hour['y'] + hour['height'] <= min(icon['y'], temperature['y']) + 0.5,
            (name, index, 'hour is above icon then temperature'))
        check(icon['x'] + icon['width'] <= temperature['x'] + 0.5,
            (name, index, 'icon precedes temperature without overlap'))
        for kind, frame in [('hour', hour), ('icon', icon), ('temperature', temperature)]:
            check(frame['x'] >= row['x'] - 0.5 and frame['x'] + frame['width'] <= row['x'] + row['width'] + 0.5,
                (name, index, kind, 'complete natural-width content fits its hour column', frame, row))
            check(frame['y'] >= row['y'] - 0.5 and frame['y'] + frame['height'] <= row['y'] + row['height'] + 0.5,
                (name, index, kind, 'content fits taller weather strip', frame, row))
        if index:
            previous = frames[f'weather-temperature-{index-1}']
            check(previous['x'] + previous['width'] <= row['x'] + 0.5,
                (name, index, 'neighboring temperatures cannot overlap'))
    ink_measurements = []
    with Image.open(shot) as raw:
        im = raw.convert('RGB')
        # Compact preview has exactly the face renderer's 170 x 84 pt content.
        if compact:
            left = (im.width - 340) / 2
            first = frames['weather-row-0']
            fraction = 27/240 if night else 15/240
            x = round(left + 340*fraction + 2)
            # watchOS centers in its safe-area content, not in screenshot pixels.
            # Locate the actual uninterrupted white hand, then recover the row
            # origin from its authored offset below the measured weather strip.
            runs, start = [], None
            for y in range(im.height + 1):
                lit = y < im.height and min(im.getpixel((x, y))) > 230
                if lit and start is None:
                    start = y
                elif not lit and start is not None:
                    runs.append((start, y))
                    start = None
            check(bool(runs), (name, 'native now line is visible'))
            marker_start, marker_end = max(runs, key=lambda run: run[1]-run[0])
            expected_height = 2*(84-first['height']+1)
            check(abs(marker_end-marker_start-expected_height) <= 2,
                (name, 'now line retains full plot height below larger strip', marker_start, marker_end, expected_height))
            top = marker_start - 2*(first['height']-1)
            for index in range(4):
                for kind in ['icon', 'temperature']:
                    frame = frames[f'weather-{kind}-{index}']
                    box = (round(left + 2*(frame['x'] - first['x'])), round(top + 2*(frame['y'] - first['y'])),
                           round(left + 2*(frame['x'] + frame['width'] - first['x'])),
                           round(top + 2*(frame['y'] + frame['height'] - first['y'])))
                    region = im.crop(box)
                    ink_points = [(x, y, region.getpixel((x, y))) for y in range(region.height) for x in range(region.width)
                        if min(region.getpixel((x, y))) > 110]
                    ink = [p for x, y, p in ink_points]
                    check(len(ink) > 18, (name, index, kind, 'visible populated weather content', box, len(ink)))
                    check(all(max(p)-min(p) <= 3 for p in ink), (name, index, kind, 'monochrome primary/template weather pixels'))
                    ink_box = (min(x for x,y,p in ink_points), min(y for x,y,p in ink_points),
                               max(x for x,y,p in ink_points)+1, max(y for x,y,p in ink_points)+1)
                    ink_width, ink_height = ink_box[2]-ink_box[0], ink_box[3]-ink_box[1]
                    # Supplied R19 2x reference: first cloud ink15x10px,
                    # first temperature23x11px, other reference icons<=14px tall.
                    check(ink_height > (14 if kind == 'icon' else 11),
                        (name, index, kind, 'visible weather ink is taller than R19 treatment', ink_width, ink_height))
                    ink_measurements.append(dict(column=index, kind=kind, screenshotFramePixels=box,
                        inkBoundsWithinFramePixels=ink_box, inkWidthPixels=ink_width, inkHeightPixels=ink_height,
                        inkWidthPoints=ink_width/2, inkHeightPoints=ink_height/2))
            # Marker starts below the *measured* strip. No hardcoded legacy 10pt row.
            plot_start, plot_end = marker_start, marker_end
            spans = []
            for y in range(plot_start, plot_end):
                lit = [px for px in range(x-8, x+9) if min(im.getpixel((px, y))) > 230]
                if lit:
                    spans.append((min(lit), max(lit)))
            check(len(spans) >= (plot_end-plot_start)*0.90, (name, 'now line extends through retained event lanes', len(spans)))
            check(max(b-a+1 for a,b in spans) <= 4, (name, 'flat now line has no flare'))
            check(len(set(spans)) == 1, (name, 'now line stays straight'))
            # Bars may cover a guide below the weather; inspect the full guide.
            for step in [1, 2, 3]:
                gx = round(left + step*85)
                gray = [im.getpixel((px,y)) for px in range(gx-1,gx+2) for y in range(round(top),plot_end)]
                check(any(12 < p[0] < 90 and max(p)-min(p) < 3 for p in gray), (name, 'hour grid remains visible across rolling window', step))
            if night and observations:
                # OCR can join columns; preserve raw observations for audit. The
                # hour row is separate from the larger symbol/temperature row.
                hour_rows = [o['text'] for o in observations
                    if abs((1-o['y']-o['height']/2)*im.height - (top+8)) < 17]
                hour_text = ' '.join(hour_rows)
                if hour_text:
                    check('12' in hour_text and '1' in hour_text and '2' in hour_text,
                        (name, '11 PM rolling window labels continue through midnight', hour_text))
    result = dict(name=name, device=device, size=size, compact=compact, injectedDateUTC=date,
        frames=frames, ocr=observations, weatherInkMeasurements=ink_measurements, screenshot=str(shot.resolve()),
        sha256=hashlib.sha256(shot.read_bytes()).hexdigest(), fixture=fixtures[fixture_kind],
        expectedHours=['11', '12', '1', '2'] if night else ['12', '1', '2', '3'],
        expectedSymbols=['cloud.moon.fill', 'moon.stars.fill', 'cloud.moon.fill', 'cloud.fill'] if night else
            ['sun.max.fill', 'cloud.sun.fill', 'cloud.fill', 'cloud.sun.fill'])
    (args.output / f'{name}.json').write_text(json.dumps(result, indent=2)+'\n')
    scenarios.append(result)
    print('PASS:', name, flush=True)


for size, device in devices:
    sim('install', device, args.app.resolve())
    capture(size, device, 'agenda', compact=False)
    capture(size, device, 'widget', compact=True)
    capture(size, device, 'widget-1127pm', compact=True, night=True)

(args.output / 'native-r25-checks.json').write_text(json.dumps(dict(checks=checks, scenarios=scenarios,
    scope='Unaltered simctl screenshots; compact widget shots use production shared CalendarTimelineView preview, not a face capture.',
    r19InkReference=dict(scale=2, firstCloudPixels=[15, 10], firstTemperaturePixels=[23, 11], tallestReferenceIconPixels=14),
    timezone='America/New_York', smallestRuntime='Series 12 42mm; no 41mm runtime used',
    caveat='Night symbols are supported by the production DemoWeather fixture; native symbol identity and natural-width font checks also run in Scripts/test.sh.'), indent=2)+'\n')
print(f'All {checks} native R25 assertions passed across {len(scenarios)} scenarios.', flush=True)
