#!/usr/bin/env python3
"""Rebuild all vector variants and select one for both app targets.

Live replacement is blocked by default. After closing document-owning GUI apps,
--allow-live-replacement is the explicit opt-in. Never use Icon Composer executables.
Omit --variant to select the current selected.json choice.
"""
import argparse
import json
from generate_icon_composer import ROOT, generate as composer, variant_names
from generate_app_icons import generate as catalogs

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--variant', choices=variant_names())
parser.add_argument("--allow-live-replacement", action="store_true", help="Explicit opt-in after closing document-owning GUI apps; never uses ictool")
args = parser.parse_args()
selected = args.variant or json.loads((ROOT / 'Assets/IconVariants/selected.json').read_text())['variant']
composer(selected, allow_live_replacement=args.allow_live_replacement)
catalogs(selected)
