#!/usr/bin/env python3
"""Compatibility entry point for current R23 native layout checks.

R23B intentionally replaces the old mode/date/weekday main header with clock-safe
pinned day sections. Keep the documented R23 command pointed at that current
contract; the old 148-assertion main-header geometry no longer describes this UI.
"""
from pathlib import Path
import runpy

runpy.run_path(str(Path(__file__).with_name('test_r23b_watch_layout.py')), run_name='__main__')
