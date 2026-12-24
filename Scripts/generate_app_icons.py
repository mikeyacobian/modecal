#!/usr/bin/env python3
"""Render exact Watch/iPhone AppIcon slots from vector-source.json with CoreGraphics.

Requires Xcode + Python/Pillow. No bitmap master, upscaling, or resampling.
"""
import argparse
import json
import subprocess
from PIL import Image
from verify_app_icons import ROOT, verify
from generate_icon_composer import variant_names


def manifests():
    phone = []
    for size in [20, 29, 40, 60]:
        for scale in [2, 3]:
            phone.append(dict(idiom='iphone', size=f'{size}x{size}', scale=f'{scale}x',
                              filename=f'AppIcon-{size}@{scale}x.png'))
    phone.append(dict(idiom='ios-marketing', size='1024x1024', scale='1x', filename='AppIcon-1024-noalpha.png'))
    watch = []
    def add(size, role, subtype=None, scale=2):
        slot = dict(idiom='watch', size=f'{size}x{size}', scale=f'{scale}x', role=role,
                    filename=f'AppIcon-{role}-{subtype or "shared"}-{size}@{scale}x.png')
        if subtype:
            slot['subtype'] = subtype
        watch.append(slot)
    add(24, 'notificationCenter', '38mm')
    add(27.5, 'notificationCenter', '42mm')
    add(29, 'companionSettings', scale=2)
    add(29, 'companionSettings', scale=3)
    for size, subtype in [(40, '38mm'), (44, '40mm'), (46, '41mm'),
                          (50, '44mm'), (51, '45mm'), (54, '49mm')]:
        add(size, 'appLauncher', subtype)
    for size, subtype in [(86, '38mm'), (98, '42mm'), (108, '44mm'),
                          (117, '45mm'), (129, '49mm')]:
        add(size, 'quickLook', subtype)
    watch.append(dict(idiom='watch-marketing', size='1024x1024', scale='1x', filename='AppIcon-1024-noalpha.png'))
    return [('ModeCal', watch), ('ModeCalPhone', phone)]


def generate(variant):
    jobs = []
    for target, images in manifests():
        catalog = ROOT / target / 'Assets.xcassets/AppIcon.appiconset'
        (catalog / 'Contents.json').write_text(json.dumps({'images': images, 'info': {'author': 'xcode', 'version': 1}}, indent=2) + '\n')
        for slot in images:
            pixels = round(float(slot['size'].split('x')[0]) * int(slot['scale'][:-1]))
            jobs.append(dict(pixels=pixels, path=str(catalog / slot['filename'])))
    work = ROOT / 'build/icon-generator'
    work.mkdir(parents=True, exist_ok=True)
    (work / 'jobs.json').write_text(json.dumps(jobs))
    subprocess.run(['swift', str(ROOT / 'Scripts/render_vector_icons.swift'),
                    str(ROOT / 'Assets/IconVariants/vector-source.json'), variant, str(work / 'jobs.json')], check=True)
    for job in jobs:
        with Image.open(job['path']) as im:
            rgb = im.convert('RGB')
        rgb.save(job['path'])
    report = verify()
    (ROOT / 'Assets/IconVariants/fallback-manifest.json').write_text(json.dumps({
        'variant': variant,
        'geometry': json.loads((ROOT / 'Assets/IconVariants/vector-source.json').read_text())['variants'][variant]['geometry'],
        'renderer': 'CoreGraphics vector paths at exact slot dimensions',
        'slots': report}, indent=2) + '\n')
    print(f'Verified {len(report)} opaque RGB slots; variant {variant}')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--variant', choices=variant_names(), required=True)
    generate(parser.parse_args().variant)
