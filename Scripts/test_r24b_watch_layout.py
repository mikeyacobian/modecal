#!/usr/bin/env python3
"""Round 24B headless native Watch layout and rolling-midnight captures."""
import argparse
import json
import shutil
import subprocess
import time
from datetime import datetime
from zoneinfo import ZoneInfo
import os
from pathlib import Path
from PIL import Image

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('app', type=Path)
parser.add_argument('--output', type=Path, default=Path('/tmp/modecal-r24b'))
parser.add_argument('--midnight-only', action='store_true')
args = parser.parse_args()
args.output.mkdir(parents=True, exist_ok=True)
checks = 0
scenarios = []

def check(condition, message):
    global checks
    assert condition, message
    checks += 1

def sim(*values):
    return subprocess.check_output(['xcrun', 'simctl', *map(str, values)], text=True, stderr=subprocess.DEVNULL, env={**os.environ, 'SIMCTL_CHILD_TZ': 'America/New_York'}).strip()

def intersects(a, b):
    return a['x'] < b['x'] + b['width'] and b['x'] < a['x'] + a['width'] and a['y'] < b['y'] + b['height'] and b['y'] < a['y'] + a['height']

bundle = 'com.mikeyacobian.modecal.codex'
for size, device in [('49mm', os.environ.get('MODECAL_SIM_49MM', '')), ('42mm', os.environ.get('MODECAL_SIM_42MM', ''))]:
    sim('install', device, args.app.resolve())
    container = Path(sim('get_app_container', device, bundle, 'data'))
    base = ['--demo-data', '--debug-clock-off', '--debug-date', '2026-11-23T23:15:00Z', '--debug-focus-clear', '--debug-default-ids', '*']
    rows = [('sticky-header', []), ('sticky-header-at-rest', ['--agenda-top']),
            ('sticky-header-before-boundary', ['--agenda-top', '--debug-boundary', 'before']),
            ('sticky-header-mid-boundary', ['--agenda-top', '--debug-boundary', 'mid']),
            ('sticky-header-after-boundary', ['--agenda-top', '--debug-boundary', 'after']),
            ('large-type', ['--agenda-top', '--debug-large-type']),
            ('aod', ['--agenda-top', '--debug-aod', '--debug-system-privacy']),
            ('notes', ['--debug-notes', '--open-event-detail']),
            ('mode-picker', ['--open-mode-picker']), ('widget-preview', ['--widget-preview'])]
    if args.midnight_only: rows = []
    for stem, flags in rows:
        name = f'r24b-{stem}-{size}'
        if 'boundary' in stem:
            name = f'r24b-sticky-header-{size}-{stem.removeprefix("sticky-header-")}'
        report = container / 'Documents' / f'{name}.json'
        report.unlink(missing_ok=True)
        sim('launch', '--terminate-running-process', device, bundle, *base, *flags, '--debug-frame-report', report.name)
        time.sleep(2)
        frames = json.loads(report.read_text()) if report.exists() else {}
        shot = args.output / f'{name}.png'
        sim('io', device, 'screenshot', shot)
        clock_box = None
        if stem.startswith('sticky-header') or stem in ['large-type', 'aod']:
            with Image.open(shot) as raw:
                im = raw.convert('RGB')
                width, height = im.width / 2, im.height / 2
                # Only the system-clock slot: no date or event text can satisfy this check.
                region = (im.width - 170, 12, im.width - 16, 84)
                # The gray Now control can sit below the clock in this crop;
                # measure only the system clock's bright foreground.
                lit = [(x, y) for y in range(region[1], region[3]) for x in range(region[0], region[2]) if min(im.getpixel((x, y))) > 200]
                # The taller weather strip can place hour labels at the bottom
                # of this broad crop. Isolate the largest contiguous text band.
                bands = []
                for y in sorted({y for _, y in lit}):
                    if bands and y == bands[-1][-1] + 1:
                        bands[-1].append(y)
                    else:
                        bands.append([y])
                check(bool(bands), (name, 'native system clock band is present'))
                clock_band = max(bands, key=lambda band: sum(band[0] <= y <= band[-1] for _, y in lit))
                lit = [(x, y) for x, y in lit if clock_band[0] <= y <= clock_band[-1]]
                check(len(lit) > 100, (name, 'native system clock must remain visible'))
                clock_box = dict(x=min(x for x, y in lit)/2, y=min(y for x, y in lit)/2,
                                 width=(max(x for x, y in lit)-min(x for x, y in lit)+1)/2,
                                 height=(max(y for x, y in lit)-min(y for x, y in lit)+1)/2)
                reserved = frames['clock-reserved']
                check(reserved['y'] <= clock_box['y'] and clock_box['y'] + clock_box['height'] <= reserved['y'] + reserved['height'], (name, 'clock occupies the measured top strip', clock_box, reserved))
                crop = im.crop(tuple(round(v*2) for v in (reserved['x'], reserved['y'], reserved['x']+reserved['width'], reserved['y']+reserved['height'])))
                check(sum(max(p) == 0 for p in crop.getdata()) > crop.width*crop.height*0.70, (name, 'solid black clock strip without a blur capsule'))
            headers = sorted((int(k.removeprefix('sticky-')), f) for k, f in frames.items() if k.startswith('sticky-'))
            check(bool(headers), (name, 'measured actual SwiftUI header text frames'))
            for key, frame in headers:
                check(frame['x'] >= 0 and frame['x'] + frame['width'] <= reserved['x'] + 0.5, (name, key, 'text stops before clock reservation', frame, reserved))
                check(not intersects(frame, reserved), (name, key, 'text and reserved clock frames do not intersect'))
            in_strip = [f for _, f in headers if f['y'] + f['height'] > reserved['y'] and f['y'] < reserved['y'] + reserved['height']]
            check(bool(in_strip), (name, 'a day label shares the clock vertical band'))
            clock_mid = clock_box['y'] + clock_box['height']/2
            delta = min(abs(f['y'] + f['height']/2 - clock_mid) for f in in_strip)
            check(delta <= (10 if stem.endswith('mid-boundary') else 2), (name, 'date and native clock mid-Y alignment', delta))
            check(all(a[1]['y'] < b[1]['y'] for a, b in zip(headers, headers[1:])), (name, 'day headers stay in chronological push-off order'))
            if stem.endswith('mid-boundary'):
                check(headers[0][1]['y'] < reserved['y'] < headers[1][1]['y'] < reserved['y'] + reserved['height'], (name, 'incoming header physically pushes previous header off the top strip', headers))
                check(abs(headers[1][1]['y'] - headers[0][1]['y'] - reserved['height']) < 0.5, (name, 'push-off has one compact header height, no internal spacer gap'))
            if stem.endswith('after-boundary'):
                check(abs(headers[1][1]['y'] - reserved['y']) < 0.5, (name, 'next day replaces old day on the same clock line'))
            if stem in ['sticky-header-at-rest', 'large-type', 'aod']:
                check('mode' not in frames, (name, 'R24C union fallback has no mode-label row'))
                for key in ['plot', 'browse-controls']:
                    check(key in frames, (name, key))
                check(frames['plot']['y'] + frames['plot']['height'] <= frames['browse-controls']['y'], (name, 'functional Now control below plot'))
        (args.output / report.name).write_text(json.dumps(frames, indent=2)+'\n')
        scenarios.append(dict(name=name, device=device, frames=frames, nativeClockPixels=clock_box, screenshot=str(shot.resolve())))
        if stem == 'sticky-header-at-rest':
            shutil.copy2(shot, args.output / f'r24b-no-swipe-hint-{size}.png')
            if size == '49mm':
                shutil.copy2(shot, args.output / 'r24b-calendar-colors-49mm.png')
        print('PASS:', name, flush=True)
if not args.midnight_only: (args.output / 'native-layout-checks.json').write_text(json.dumps(dict(checks=checks, scenarios=scenarios), indent=2)+'\n')
print(f'All {checks} native layout assertions passed across {len(scenarios)} scenarios.', flush=True)

# The same compact shared view used by the face widget, displayed by the existing
# headless app preview route. These are simulator screenshots, not face captures.
def fixture_event(identifier, title, start, end, color):
    def swift_date(value):
        return datetime.fromisoformat(value).replace(tzinfo=ZoneInfo('America/New_York')).timestamp() - 978307200
    return dict(id=identifier, title=title, start=swift_date(start), end=swift_date(end), set='work',
                calendarID='modecal.demo.calendar.work', calendarName='Work', calendarColor=color)

teal = dict(red=0.05, green=0.65, blue=0.68)
blue = dict(red=0.30, green=0.45, blue=0.92)
pink = dict(red=0.80, green=0.35, blue=0.70)
fixture = [fixture_event('r24b-overnight', 'Overnight', '2026-11-23T23:15:00', '2026-11-24T00:15:00', teal),
           fixture_event('r24b-tomorrow', 'Tomorrow sync', '2026-11-24T00:30:00', '2026-11-24T01:15:00', blue),
           fixture_event('r24b-later', 'Next-day work', '2026-11-24T01:45:00', '2026-11-24T02:45:00', pink)]
native_checks = checks
midnight_scenarios = []
for size, device in [('49mm', os.environ.get('MODECAL_SIM_49MM', '')), ('42mm', os.environ.get('MODECAL_SIM_42MM', ''))]:
    for clock, date in [('1127pm', '2026-11-24T04:27:00Z'), ('1159pm', '2026-11-24T04:59:00Z'), ('1200am', '2026-11-24T05:00:00Z')]:
        flags = ['--demo-data', '--debug-clock-off', '--debug-date', date,
                 '--debug-focus-clear', '--debug-default-ids', '*',
                 '--debug-events-payload', json.dumps(fixture), '--widget-preview']
        container = Path(sim('get_app_container', device, bundle, 'data'))
        frame_report = container / 'Documents' / f'r24b-midnight-{clock}-{size}.json'
        frame_report.unlink(missing_ok=True)
        sim('launch', '--terminate-running-process', device, bundle, *flags, '--debug-frame-report', frame_report.name)
        time.sleep(2)
        frames = json.loads(frame_report.read_text()) if frame_report.exists() else {}
        shot = args.output / f'r24-widget-{clock}-{size}.png'
        sim('io', device, 'screenshot', shot)
        with Image.open(shot) as raw:
            im = raw.convert('RGB')
            # Preview is 170 x 84 pt, centered in the native watch screen.
            left = (im.width - 340) // 2
            marker_x = left + (38.25 if clock == '1127pm' else 83.58 if clock == '1159pm' else 2)
            # Find the actual white hand: watchOS centers in the safe area rather
            # than in the screenshot's geometric center.
            weather_row = frames.get('weather-row-0')
            check(weather_row is not None, (shot.name, 'measured weather strip defines plot start'))
            x = round(marker_x + 2)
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
            top = round(plot_start - 2*(weather_row['height']-1))
            row_counts = []
            spans = []
            for y in range(plot_start, plot_end):
                lit = [px for px in range(max(0,x-8), min(im.width,x+9)) if min(im.getpixel((px,y))) > 230]
                if lit:
                    row_counts.append(len(lit)); spans.append((min(lit),max(lit)))
            check(len(row_counts) >= (plot_end-plot_start)*0.90, (shot.name, 'plain now marker extends through retained plot'))
            check(max(row_counts) <= 4, (shot.name, 'now marker never flares wider than 2pt'))
            check(len(set(spans)) == 1, (shot.name, 'now marker remains straight with constant width'))
            # All post-start hour guides remain visible; event bars may cover their plot section.
            for step in [1,2,3]:
                gx=left+step*85
                gray = [im.getpixel((px,y)) for px in range(gx-1,gx+2) for y in range(round(top), plot_end)]
                check(any(12 < p[0] < 90 and max(p)-min(p)<3 for p in gray), (shot.name, 'hour grid remains visible across rolling window', step))
        if clock == '1127pm':
            shutil.copy2(shot, args.output / f'r24-now-line-clean-{size}.png')
            sim('launch', '--terminate-running-process', device, bundle, *flags[:-1], '--agenda-top')
            time.sleep(2)
            sim('io', device, 'screenshot', args.output / f'r24b-app-timeline-1127pm-{size}.png')
        midnight_scenarios.append(dict(size=size, clock=clock, dateUTC=date, timezone='America/New_York',
                                        screenshot=str(shot.resolve()), fixture=fixture,
                                        renderer='Shared CalendarTimelineView compact app preview', frames=frames))
        print('PASS:', shot.name, flush=True)
(args.output / 'midnight-native-checks.json').write_text(json.dumps(dict(checks=checks-native_checks, scenarios=midnight_scenarios), indent=2)+'\n')
print(f'All {checks} native layout/midnight assertions passed across {len(scenarios)+len(midnight_scenarios)} scenarios.', flush=True)
