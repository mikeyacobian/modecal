#!/usr/bin/env python3
"""Validate every declared AppIcon slot, including an extension catalog if added."""
import json
import hashlib
from pathlib import Path
from PIL import Image

ROOT = Path(__file__).resolve().parent.parent


def verify():
    report = []
    for catalog in sorted(ROOT.glob("*/Assets.xcassets/*.appiconset")):
        manifest = json.loads((catalog / "Contents.json").read_text())
        declared = {slot["filename"] for slot in manifest["images"] if "filename" in slot}
        files = declared | {p.name for p in catalog.glob("*.png")}
        for name in sorted(files):
            path = catalog / name
            with Image.open(path) as image:
                corners = [image.getpixel(point) for point in
                           [(0, 0), (image.width - 1, 0), (0, image.height - 1), (image.width - 1, image.height - 1)]]
                assert image.mode == "RGB", f"{path}: must be RGB without an alpha channel"
                assert "transparency" not in image.info, f"{path}: transparency metadata"
                assert image.width == image.height, f"{path}: must be square"
                assert all(max(corner) <= 45 for corner in corners), f"{path}: expected opaque dark artwork corners"
                for slot in manifest["images"]:
                    if slot.get("filename") == name:
                        size = float(slot["size"].split("x")[0]) * float(slot.get("scale", "1x")[:-1])
                        assert image.width == round(size), f"{path}: incorrect slot dimensions"
                report.append(dict(file=str(path.relative_to(ROOT)), sha256=hashlib.sha256(path.read_bytes()).hexdigest(), size=list(image.size), mode=image.mode,
                                   alpha_channel=False, fully_transparent_pixels=0, corners=corners))
    assert report, "No AppIcon files found"
    return report


if __name__ == "__main__":
    print(json.dumps(verify(), indent=2))
