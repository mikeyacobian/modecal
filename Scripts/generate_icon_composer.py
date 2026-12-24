#!/usr/bin/env python3
"""Generate all SVG Composer documents; --variant selects the live document.

The historical Assets/AppIcon-1024-noalpha.png is never read or overwritten.
Run generate_app_icons.py with the same variant for the exact-size catalogs.
"""
import argparse
import json
from pathlib import Path
import shutil

ROOT = Path(__file__).resolve().parent.parent
SOURCE = ROOT / 'Assets/IconVariants/vector-source.json'


def variant_names():
    return list(json.loads(SOURCE.read_text())['variants'])


def shapes_for(source, variant):
    overrides = source['geometry_options'][variant['geometry']].get('rects', {})
    return [dict(shape, rect=overrides.get(shape['name'], shape['rect']),
                 color=variant.get('colors', {}).get(shape['name'], shape['color']))
            for shape in source['shapes']]


def svg(body):
    return ('<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" '
            'viewBox="0 0 1024 1024">\n' + body + '\n</svg>\n')


def stadium(shape):
    x, y, w, h = shape['rect']
    r = min(w, h) / 2
    if w >= h:
        d = f'M {x+r} {y} H {x+w-r} A {r} {r} 0 0 1 {x+w-r} {y+h} H {x+r} A {r} {r} 0 0 1 {x+r} {y} Z'
    else:
        d = f'M {x} {y+r} A {r} {r} 0 0 1 {x+w} {y+r} V {y+h-r} A {r} {r} 0 0 1 {x} {y+h-r} Z'
    return f'<path fill="{shape["color"]}" d="{d}"/>'


def layer(name, glass=False):
    return {'name': name, 'image-name': name + '.svg', 'glass': glass,
            'position-specializations': [{'idiom': 'watchOS', 'value': {
                'scale': 1088 / 1024, 'translation-in-points': [0, 0]}}]}


def group(name, layers, glass=False):
    return {'name': name, 'layers': layers, 'lighting': 'individual',
            'specular': glass, 'specular-highlight-placement': 'automatic' if glass else 'none',
            'shadow': {'kind': 'neutral', 'opacity': 0},
            'translucency': {'enabled': False, 'value': 0},
            'refractivity': {'enabled': glass, 'strength': 0.1 if glass else 0,
                             'depth': 0.1 if glass else 0}}


def generate(selected=None, allow_live_replacement=False):
    # R23B: replacing an open .icon document may activate Icon Composer/save panels.
    # Never invoke Icon Composer executables (including ictool) from automation.
    if selected and not allow_live_replacement:
        raise RuntimeError("Live AppIcon.icon replacement blocked. Close document-owning GUI apps and explicitly opt in with --allow-live-replacement.")
    source = json.loads(SOURCE.read_text())
    for slug, variant in source['variants'].items():
        shapes = shapes_for(source, variant)
        dest = ROOT / f'Assets/IconVariants/{slug}/AppIcon.icon'
        assets = dest / 'Assets'
        assets.mkdir(parents=True, exist_ok=True)
        background = ('<defs><linearGradient id="field" x1="0" y1="0" x2="0" y2="1">'
                      f'<stop offset="0" stop-color="{variant["top"]}"/>'
                      f'<stop offset="1" stop-color="{variant["bottom"]}"/>'
                      '</linearGradient></defs><path fill="url(#field)" d="M0 0H1024V1024H0Z"/>')
        (assets / 'Background.svg').write_text(svg(background))
        for shape in shapes:
            (assets / (shape['name'] + '.svg')).write_text(svg(stadium(shape)))
        document = {
            'fill': {'solid': 'srgb:0.03922,0.03922,0.04706,1.00000'},
            # Composer's layer list is front-to-back, as displayed in its sidebar.
            'groups': [group('White now line', [layer('Now')]),
                       group('Vector timeline bars', [layer(s['name'], variant['glass'])
                                                     for s in shapes[:3]], variant['glass']),
                       group('Lifted dark background', [layer('Background')])],
            'supported-platforms': {'circles': ['watchOS'], 'squares': 'shared'}}
        (dest / 'icon.json').write_text(json.dumps(document, indent=2) + '\n')
        (dest.parent / 'AppIcon.svg').write_text(svg(background + '\n' + '\n'.join(map(stadium, shapes))))
    if selected:
        live = ROOT / 'Assets/AppIcon.icon'
        if live.exists():
            shutil.rmtree(live)
        shutil.copytree(ROOT / f'Assets/IconVariants/{selected}/AppIcon.icon', live)
        (ROOT / 'Assets/IconVariants/selected.json').write_text(json.dumps({'variant': selected}, indent=2) + '\n')
    print('Generated vector Composer variants' + (f'; live: {selected}' if selected else ''))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--variant', choices=variant_names())
    parser.add_argument("--allow-live-replacement", action="store_true")
    args = parser.parse_args()
    generate(args.variant, allow_live_replacement=args.allow_live_replacement)
