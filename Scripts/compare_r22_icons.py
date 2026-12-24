#!/usr/bin/env python3
"""Crop unmodified simctl screenshots and label a nearest-neighbor comparison.

No brightness/contrast/sharpening applied. Full grids must already be captured.
"""
import argparse
from pathlib import Path
from PIL import Image, ImageDraw, ImageFont

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--directory', type=Path, default=Path('/tmp/modecal-r22'))
parser.add_argument('--recommended', choices=['flat', 'glass', 'charcoal'], default='flat')
args = parser.parse_args()
root = args.directory
boxes = {'49mm': (277, 270, 397, 390), '42mm': (245, 233, 354, 342)}
launcher = {'49mm': (151, 343, 271, 463), '42mm': (132, 300, 241, 409)}
slugs = ['current', 'flat', 'glass', 'charcoal']
for slug in slugs:
    for size, box in boxes.items():
        original = Image.open(root / f'r22-icon-{slug}-{size}.png').convert('RGB')
        crop = original.crop(box)
        crop.save(root / f'r22-icon-{slug}-{size}-crop.png')
        if size == '49mm':
            crop.resize((crop.width*4, crop.height*4), Image.Resampling.NEAREST).save(root / f'r22-icon-{slug}-{size}-crop-4x.png')
for size, box in launcher.items():
    Image.open(root / f'r22-icon-{args.recommended}-{size}.png').convert('RGB').crop(box).save(root / f'r22-icon-apple-launcher-{size}-crop.png')

font = ImageFont.truetype('/System/Library/Fonts/Supplemental/Arial.ttf', 24)
bold = ImageFont.truetype('/System/Library/Fonts/Supplemental/Arial Bold.ttf', 25)
small = ImageFont.truetype('/System/Library/Fonts/Supplemental/Arial.ttf', 21)
ordered = [args.recommended, 'current'] + [x for x in ['flat', 'glass', 'charcoal'] if x != args.recommended] + ['apple']
labels = {'current': 'CURRENT — raster + glow', 'flat': 'FLAT — crisp / subtle gradient',
          'glass': 'GLASS — specular + depth', 'charcoal': 'CHARCOAL — lighter gradient',
          'apple': 'APPLE — dark launcher button'}
width = 5 * 504 + 24
out = Image.new('RGB', (width, 1168), '#151517')
draw = ImageDraw.Draw(out)
draw.text((24, 16), 'ModeCal R22 • Actual watchOS 27.2 home-grid pixels • 4× nearest-neighbor', font=bold, fill='white')
draw.text((24, 53), 'No sharpening, brightness boost, or interpolated scaling. Same icon placement and crop on each Watch.', font=small, fill='#C8C8CE')
for column, slug in enumerate(ordered):
    x = 24 + column * 504
    draw.text((x, 92), labels[slug], font=font, fill='white')
    if slug == args.recommended:
        draw.text((x, 126), 'RECOMMENDED', font=bold, fill='#A8F830')
    for size, y in [('49mm', 190), ('42mm', 706)]:
        path = root / (f'r22-icon-apple-launcher-{size}-crop.png' if slug == 'apple' else f'r22-icon-{slug}-{size}-crop.png')
        crop = Image.open(path).convert('RGB')
        draw.text((x, y-32), size + ' • native crop ×4', font=small, fill='#C8C8CE')
        out.paste(crop.resize((crop.width*4, crop.height*4), Image.Resampling.NEAREST), (x, y))
out.save(root / 'r22-icon-compare.png')
print(root / 'r22-icon-compare.png')
