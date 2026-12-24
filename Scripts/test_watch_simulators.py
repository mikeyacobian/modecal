#!/usr/bin/env python3
"""Native simulator frame regression checks and reproducible R21 captures.

Uses only explicitly named watchOS simulators, never physical devices.
Build ModeCal for watchsimulator first and pass its .app path.
"""
import os
import argparse
import itertools
import json
from pathlib import Path
import subprocess
import time

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("app", type=Path)
parser.add_argument("--output", type=Path, default=Path("/tmp/modecal-r21"))
args = parser.parse_args()
args.output.mkdir(parents=True, exist_ok=True)
bundle = "com.mikeyacobian.modecal.codex"
devices = {
    "49mm": os.environ.get('MODECAL_SIM_49MM', ''),
    "41mm": os.environ.get('MODECAL_SIM_42MM', ''),  # Series 12 42mm stand-in
    "46mm": os.environ.get('MODECAL_SIM_46MM', ''),
}


def sim(*parts):
    return subprocess.check_output(["xcrun", "simctl", *map(str, parts)], text=True).strip()


count = 0
report = []
for size, device in devices.items():
    sim("install", device, args.app)
    sim("privacy", device, "grant", "location", bundle)
    container = Path(sim("get_app_container", device, bundle, "data"))
    for scenario in ["normal", "large-type", "wednesday-large-type", "aod", "detail", "agenda", "groups", "picker", "empty"]:
        name = f"r21-{scenario}-{size}"
        frame_file = container / "Documents" / f"{name}.json"
        frame_file.unlink(missing_ok=True)
        date = "2026-11-25T23:15:00Z" if scenario == "wednesday-large-type" else "2026-11-23T23:15:00Z"
        flags = ["--debug-clock-off", "--debug-date", date, "--demo-data", "--display-group", "everything",
                 "--debug-frame-report", frame_file.name]
        flags += ["--debug-lane-fixture", "empty"] if scenario == "empty" else ["--debug-haircut"]
        if scenario != "agenda": flags += ["--agenda-top"]
        if "large-type" in scenario or scenario in ["detail", "groups", "picker", "empty"]:
            flags += ["--debug-large-type"]
        if scenario == "aod": flags += ["--debug-aod", "--debug-system-privacy"]
        if scenario == "detail": flags += ["--open-event-detail"]
        if scenario == "groups": flags += ["--open-mode-picker"]
        if scenario == "picker": flags += ["--picker-group", "everything"]
        sim("launch", "--terminate-running-process", device, bundle, *flags)
        time.sleep(2)  # Allow watchOS launch/navigation transitions to finish before capturing.
        frames = {}
        for _ in range(30):
            time.sleep(0.1)
            if frame_file.exists():
                frames = json.loads(frame_file.read_text())
                if all(key in frames for key in ["mode", "date", "day", "selected"]): break
            if scenario in ["detail", "groups", "picker"]: break
        time.sleep(0.25)
        if frame_file.exists():
            frames = json.loads(frame_file.read_text())
            (args.output / frame_file.name).write_text(json.dumps(frames, indent=2))
        if scenario in ["normal", "large-type", "wednesday-large-type", "aod", "empty"]:
            assert all(key in frames for key in ["mode", "date", "day", "selected"]), (name, frames)
            count += 1
            for a, b in itertools.combinations(frames, 2):
                x, y = frames[a], frames[b]
                assert (x["x"] + x["width"] <= y["x"] or y["x"] + y["width"] <= x["x"]
                        or x["y"] + x["height"] <= y["y"] or y["y"] + y["height"] <= x["y"]), (name, a, b, frames)
                count += 1
            assert frames["selected"]["y"] > frames["day"]["y"] + frames["day"]["height"] + 64, (name, frames)
            count += 1
        if scenario == "normal": screenshot = f"r21-header-{size}.png"
        elif scenario == "large-type": screenshot = f"r21-header-{size}-large-type.png"
        elif scenario == "aod": screenshot = f"r21-aod-after-{'42mm' if size == '41mm' else size}.png"
        else: screenshot = f"{name}.png"
        sim("io", device, "screenshot", args.output / screenshot)
        if scenario == "normal":
            from PIL import Image
            with Image.open(args.output / screenshot) as image:
                assert frames["selected"]["y"] + frames["selected"]["height"] <= image.height / 2 - 3, (name, frames)
            count += 1
        if scenario == "normal" and size == "49mm":
            (args.output / "r21-aod-after-49mm-full.png").write_bytes((args.output / screenshot).read_bytes())
        report.append(dict(device=device, size=size, scenario=scenario, screenshot=screenshot, frames=frames))
        print(f"PASS: {name}", flush=True)
(args.output / "simulator-frame-checks.json").write_text(json.dumps(dict(checks=count, scenarios=report), indent=2))
print(f"All {count} native watchOS frame assertions passed across {len(report)} scenarios.")
