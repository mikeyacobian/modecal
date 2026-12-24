#!/usr/bin/env python3
"""Headless native Watch geometry/pixel assertions and unaltered simctl captures."""
import os
import argparse
import json
import shutil
import subprocess
import time
from pathlib import Path
from PIL import Image

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('app', type=Path)
parser.add_argument('--output', type=Path, default=Path('/tmp/modecal-r24'))
args = parser.parse_args()
args.output.mkdir(parents=True, exist_ok=True)
checks = 0
scenarios = []

def check(condition, message):
    global checks
    assert condition, message
    checks += 1

def sim(*values):
    return subprocess.check_output(['xcrun', 'simctl', *map(str, values)], text=True, stderr=subprocess.DEVNULL).strip()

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
    for stem, flags in rows:
        name = f'r24-{stem}-{size}'
        if 'boundary' in stem:
            name = f'r24-sticky-header-{size}-{stem.removeprefix("sticky-header-")}'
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
                lit = [(x, y) for y in range(region[1], region[3]) for x in range(region[0], region[2]) if min(im.getpixel((x, y))) > 120]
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
                for key in ['mode', 'plot', 'browse-controls']:
                    check(key in frames, (name, key))
                check(frames['mode']['y'] + frames['mode']['height'] <= frames['plot']['y'], (name, 'mode above plot'))
                check(frames['plot']['y'] + frames['plot']['height'] <= frames['browse-controls']['y'], (name, 'functional Now control below plot'))
        (args.output / report.name).write_text(json.dumps(frames, indent=2)+'\n')
        scenarios.append(dict(name=name, device=device, frames=frames, nativeClockPixels=clock_box, screenshot=str(shot.resolve())))
        if stem == 'sticky-header-at-rest':
            shutil.copy2(shot, args.output / f'r24-no-swipe-hint-{size}.png')
            if size == '49mm':
                shutil.copy2(shot, args.output / 'r24-calendar-colors-49mm.png')
        print('PASS:', name, flush=True)
(args.output / 'native-layout-checks.json').write_text(json.dumps(dict(checks=checks, scenarios=scenarios), indent=2)+'\n')
print(f'All {checks} native layout assertions passed across {len(scenarios)} scenarios.', flush=True)
