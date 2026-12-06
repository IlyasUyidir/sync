#!/usr/bin/env python3
"""Writes image digests into docs/build/STACK.md.

Usage: python3 scripts/pin_images.py [--refresh]

For each `name:tag@<pending>` (or every pinned image with --refresh),
asks the registry for the multi-platform index digest and writes it back.
Needs Docker running. Exit 1 if any image tag cannot be resolved.
"""
import json
import re
import subprocess
import sys
from pathlib import Path

STACK = Path(__file__).resolve().parent.parent / "docs/build/STACK.md"
REF = re.compile(r"`([a-z0-9./_-]+:[A-Za-z0-9._-]+)@(<pending>|sha256:[0-9a-f]{64})`")


def index_digest(ref):
    out = subprocess.run(
        ["docker", "buildx", "imagetools", "inspect", ref, "--format", "{{json .Manifest}}"],
        capture_output=True, text=True)
    if out.returncode != 0:
        raise RuntimeError(out.stderr.strip() or "inspect failed")
    manifest = json.loads(out.stdout)
    platforms = {f"{m['platform']['os']}/{m['platform']['architecture']}"
                 for m in manifest.get("manifests", []) if "platform" in m}
    if "linux/arm64" not in platforms:
        raise RuntimeError(f"no linux/arm64 image (has {sorted(platforms) or 'single-platform'})")
    return manifest["digest"]


def main():
    refresh = "--refresh" in sys.argv
    text = STACK.read_text()
    failed = 0

    def pin(m):
        nonlocal failed
        ref, current = m.group(1), m.group(2)
        if current != "<pending>" and not refresh:
            return m.group(0)
        try:
            digest = index_digest(ref)
        except RuntimeError as e:
            failed += 1
            print(f"FAIL {ref}: {e}")
            return m.group(0)
        print(f"ok   {ref}@{digest}")
        return f"`{ref}@{digest}`"

    text = REF.sub(pin, text)
    STACK.write_text(text)
    print("ok" if not failed else f"{failed} image(s) not resolved")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
