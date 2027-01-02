#!/usr/bin/env python3
"""Frozen-clock screenshot capture helper for Phase 0 golden screenshots.

Uses adb `exec-out screencap -p` to save a deterministic PNG of the current screen. It does NOT
fabricate a screenshot when no device is attached: it exits 2 with an explicit "no device" note.
A dumped UI hierarchy (`uiautomator dump`) is saved alongside for state evidence.

Usage:
  python3 tools/perf/frozen_frame_capture.py --out docs/perf/golden/light/regular_1x.png --serial SERIAL
  python3 tools/perf/frozen_frame_capture.py --list-devices
"""
from __future__ import annotations

import argparse
import os
import shutil
import subprocess
import sys
from pathlib import Path


def adb_path() -> str:
    from_env = os.environ.get("ADB")
    if from_env and Path(from_env).is_file():
        return from_env
    sdk = os.environ.get("ANDROID_HOME")
    if sdk:
        candidate = Path(sdk) / "platform-tools" / "adb"
        if candidate.is_file():
            return str(candidate)
    return shutil.which("adb") or "adb"


def list_devices(adb: str) -> list[str]:
    try:
        output = subprocess.check_output([adb, "devices"], text=True, timeout=15)
    except Exception as exc:
        print(f"adb unavailable: {exc}", file=sys.stderr)
        return []
    serials = []
    for line in output.splitlines()[1:]:
        parts = line.split()
        if len(parts) >= 2 and parts[1] == "device":
            serials.append(parts[0])
    return serials


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", help="output PNG path")
    parser.add_argument("--serial", help="adb device serial")
    parser.add_argument("--ui-dump", action="store_true", help="also save uiautomator XML")
    parser.add_argument("--list-devices", action="store_true")
    args = parser.parse_args()
    adb = adb_path()
    devices = list_devices(adb)
    if args.list_devices:
        print("\n".join(devices) if devices else "NO_DEVICE")
        return 0 if devices else 2
    if not args.out:
        print("missing --out", file=sys.stderr)
        return 2
    if not devices:
        print("NO_DEVICE: no adb device attached; frozen-frame capture not run", file=sys.stderr)
        return 2
    serial = args.serial or devices[0]
    out = Path(args.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    cmd = [adb, "-s", serial, "exec-out", "screencap", "-p"]
    with out.open("wb") as handle:
        subprocess.run(cmd, stdout=handle, check=True, timeout=30)
    if out.stat().st_size == 0:
        print("screencap returned an empty file", file=sys.stderr)
        return 1
    print(f"captured {out} ({out.stat().st_size} bytes) from {serial}")
    if args.ui_dump:
        xml_path = out.with_suffix(".xml")
        remote = "/sdcard/window_dump.xml"
        subprocess.run([adb, "-s", serial, "shell", "uiautomator", "dump", remote], check=False, timeout=30)
        with xml_path.open("wb") as handle:
            subprocess.run([adb, "-s", serial, "exec-out", "cat", remote], stdout=handle, check=False, timeout=30)
        print(f"ui dump -> {xml_path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
