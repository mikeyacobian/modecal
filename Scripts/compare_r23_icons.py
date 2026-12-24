#!/usr/bin/env python3
"""Make R23 native grid crops and a labeled 4x nearest-neighbor comparison.

Input PNGs must be actual simctl full grids after a fresh install of each option.
No sharpening, brightness changes, or interpolated image scaling are applied.
"""
import argparse
import hashlib
import json
from pathlib import Path
from PIL import Image, ImageDraw, ImageFont

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--directory', type=Path, default=Path('/tmp/modecal-r23'))
parser.add_argument('--recommended', choices=['thick-a', 'thick-b', 'final-apple'], default='final-apple')
args = parser.parse_args()
root = args.directory
boxes = {'49mm': (277, 270, 397, 390), '42mm': (245, 233, 354, 342)}
options = {'current': 'Thin neon · 71px', 'thick-a': 'Previous live neon · 114px',
           'thick-b': 'B neon · 128px', 'final-apple': 'Apple colors · 136px + 28px tick'}
manifest = []
for slug in options:
    for size, box in boxes.items():
        path = root / f'r23-icon-{slug}-{size}.png'
        with Image.open(path) as original:
            crop = original.convert('RGB').crop(box)
        crop_path = root / f'r23-icon-{slug}-{size}-crop.png'
        zoom_path = root / f'r23-icon-{slug}-{size}-crop-4x.png'
        crop.save(crop_path)
        crop.resize((crop.width * 4, crop.height * 4), Image.Resampling.NEAREST).save(zoom_path)
        manifest.append(dict(option=slug, watch=size, full_grid=path.name,
                             full_grid_sha256=hashlib.sha256(path.read_bytes()).hexdigest(),
                             crop=crop_path.name, bounds=list(box), native_size=list(crop.size),
                             zoom=zoom_path.name, scale=4, resampling='nearest-neighbor'))

for size, box in {'49mm': (151, 343, 271, 463), '42mm': (132, 300, 241, 409)}.items():
    original = Image.open(root / f'r23-icon-final-apple-{size}.png').convert('RGB')
    crop = original.crop(box)
    crop.save(root / f'r23-icon-apple-launcher-{size}-crop.png')
    crop.resize((crop.width * 4, crop.height * 4), Image.Resampling.NEAREST).save(root / f'r23-icon-apple-launcher-{size}-crop-4x.png')
    manifest.append(dict(option='apple-launcher', watch=size,
                         full_grid=f'r23-icon-final-apple-{size}.png',
                         crop=f'r23-icon-apple-launcher-{size}-crop.png', bounds=list(box),
                         native_size=list(crop.size), zoom=f'r23-icon-apple-launcher-{size}-crop-4x.png',
                         scale=4, resampling='nearest-neighbor'))
options['apple-launcher'] = 'Apple dark launcher'

font_root = Path('/System/Library/Fonts/Supplemental')
font = ImageFont.truetype(str(font_root / 'Arial.ttf'), 25)
bold = ImageFont.truetype(str(font_root / 'Arial Bold.ttf'), 26)
small = ImageFont.truetype(str(font_root / 'Arial.ttf'), 22)
out = Image.new('RGB', (2624, 1250), '#151517')
draw = ImageDraw.Draw(out)
draw.text((24, 18), 'ModeCal R23 · Actual watchOS 27.2 home grids · Native pixels enlarged 4×', font=bold, fill='white')
draw.text((24, 58), 'Nearest-neighbor only. No sharpening, brightness boost, or interpolation.', font=small, fill='#C8C8CE')
for column, (slug, label) in enumerate(options.items()):
    x = 24 + column * 520
    draw.text((x, 108), label, font=small, fill='white')
    if slug == args.recommended:
        draw.text((x, 146), 'LIVE' if slug == 'final-apple' else 'REFERENCE', font=bold, fill='#A8F830')
    for size, y in [('49mm', 224), ('42mm', 760)]:
        draw.text((x, y - 36), f'{size} · native crop ×4', font=font, fill='#C8C8CE')
        path = root / (f'r23-icon-apple-launcher-{size}-crop-4x.png' if slug == 'apple-launcher' else f'r23-icon-{slug}-{size}-crop-4x.png')
        with Image.open(path) as zoom:
            out.paste(zoom, (x, y))
out.save(root / 'r23-icon-thicker-compare.png')
(root / 'followup-screenshot-manifest.json').write_text(json.dumps({
    'recommended': args.recommended, 'cells': manifest,
    'comparison': 'r23-icon-thicker-compare.png'}, indent=2) + '\n')
print(root / 'r23-icon-thicker-compare.png')
