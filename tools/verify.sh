#!/bin/bash
# Test the deliverable after extraction, including the native-to-Reticulum bridge.
set -euo pipefail
cd "$(dirname "$0")/.."
stage="$(mktemp -d .build/verify.XXXXXX)"
ditto -x -k dist/RGNode-Manager.zip "$stage"
app="$stage/RGNode Manager.app"
radio="$app/Contents/Resources/Radio"
codesign --verify --deep --strict "$app"
codesign --verify --strict "$radio/Radio"
plutil -lint "$app/Contents/Info.plist"
.build/venv/bin/python tools/notices.py --verify "$app/Contents/Resources"
.build/venv/bin/python - "$app" <<'PY'
"""Reject binaries requiring a newer OS or libraries outside the system and bundle."""
import plistlib
import re
import subprocess
import sys
from pathlib import Path

contents = Path(sys.argv[1]) / "Contents"
private_paths = tuple(str(path).encode() + b"/" for path in (Path.home(), Path.cwd()) if path != Path("/"))
for path in contents.rglob("*"):
    if path.is_file() and not path.is_symlink():
        data = path.read_bytes()
        if any(prefix in data for prefix in private_paths):
            raise SystemExit(f"Local build path in {path.relative_to(contents)}")
print("Checked bundle for local build paths")
with (contents / "Info.plist").open("rb") as file:
    minimum = tuple(map(int, plistlib.load(file)["LSMinimumSystemVersion"].split(".")))
items = [str(path) for path in contents.rglob("*")
         if path.is_file() and (path.suffix in {".dylib", ".so"} or path.name in {"Radio", "RGNodeManager"})]
tool = ["otool", "-arch", "arm64"]
metadata = subprocess.check_output(tool + ["-l", *items], text=True)
for version in re.findall(r"^\s*minos ([0-9.]+)", metadata, re.MULTILINE):
    if tuple(map(int, version.split(".")[:2])) > minimum:
        raise SystemExit(f"A bundled binary requires macOS {version}")
dependencies = subprocess.check_output(tool + ["-L", *items], text=True)
for line in dependencies.splitlines():
    if line.startswith("\t") and not line.strip().startswith(("@", "/usr/lib/", "/System/Library/")):
        raise SystemExit(f"Unexpected library dependency {line.strip()}")
print(f"Inspected {len(items)} Mach-O files")
PY
swift build
RGNODE_TEST_ENGINE="$PWD/$radio/Radio" swift test
.build/venv/bin/python -m unittest discover -s Engine -v
.build/venv/bin/python -m unittest discover -s tools -p 'test_*.py' -v
echo "Archive checks passed"
