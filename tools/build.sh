#!/bin/bash
# Build the native window and a private, redistributable Reticulum runtime.
set -euo pipefail
cd "$(dirname "$0")/.."
export MACOSX_DEPLOYMENT_TARGET=14.0
if [[ "$(uname -m)" != arm64 ]]; then
    echo "This build currently targets Apple Silicon." >&2
    exit 1
fi
# Use a relocatable CPython with a deployment target below the app minimum.
# An interpreter built for a newer OS may run here but fail on another Mac.
mkdir -p .build
if [[ ! -x .build/python/bin/python3.12 ]]; then
    curl -fsSL --retry 2 'https://github.com/astral-sh/python-build-standalone/releases/download/20261215/cpython-3.12.16%2B20261215-aarch64-apple-darwin-install_only_stripped.tar.gz' -o .build/portable.tar.gz
    echo "608715a9847420a9928bdf8d2fb8138b85fdd688880a5f957c25513160597255  .build/portable.tar.gz" | shasum -a 256 -c -
    tar -C .build -xzf .build/portable.tar.gz
fi
if [[ ! -x .build/venv/bin/python ]]; then
    .build/python/bin/python3.12 -m venv .build/venv
fi
python=.build/venv/bin/python
"$python" -m pip install --disable-pip-version-check -q -r tools/requirements.txt
"$python" -m pip check

mkdir -p .build/Icon.iconset dist
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" Art/Icon.png --out ".build/Icon.iconset/icon_${size}x${size}.png" >/dev/null
    sips -z "$((size*2))" "$((size*2))" Art/Icon.png --out ".build/Icon.iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns .build/Icon.iconset -o .build/Icon.icns

# RNS discovers interface classes by enumerating the module directory at runtime.
"$python" -m PyInstaller --noconfirm --clean --log-level WARN --onedir --name Radio \
    --distpath .build/runtime --workpath .build/freeze --specpath .build \
    --collect-all RNS.Interfaces --hidden-import RNS.vendor.configobj \
    --hidden-import serial --hidden-import serial.tools.list_ports --hidden-import LXMF \
    --exclude-module tkinter --exclude-module unittest --exclude-module pydoc Engine/launcher.py
swift build -c release -Xswiftc -file-prefix-map -Xswiftc "$PWD=."
binary="$(swift build -c release --show-bin-path)/RGNodeManager"
stage="$(mktemp -d .build/bundle.XXXXXX)"
bundle="$stage/RGNode Manager.app"
resources="$bundle/Contents/Resources"
mkdir -p "$resources" "$bundle/Contents/MacOS"
# Drop linker debug maps containing absolute build paths before sealing the app.
xcrun strip -S -o "$bundle/Contents/MacOS/RGNodeManager" "$binary"
# A publishing Mac pins the update public key before the app's signature seals the plist.
"$python" - "$bundle/Contents/Info.plist" <<'PY'
import sys
from pathlib import Path
from tools.release import bundle_plist

try:
    bundle_plist(Path(sys.argv[1]))
except (OSError, ValueError) as error:
    sys.exit(f"Bundle stopped. {error}")
PY
cp Art/Mast.png .build/Icon.icns LICENSE NOTICE "$resources/"
ditto .build/runtime/Radio "$resources/Radio"
"$python" tools/notices.py "$resources"
# Sign nested code before sealing its enclosing bundle.
signing=(--force --sign -)
if [[ -n "${SIGN_IDENTITY:-}" ]]; then
    signing=(--force --options runtime --timestamp --sign "$SIGN_IDENTITY")
    while IFS= read -r -d '' library; do
        codesign "${signing[@]}" "$library"
    done < <(find "$resources/Radio" -type f \( -name '*.dylib' -o -name '*.so' \) -print0)
fi
codesign "${signing[@]}" "$resources/Radio/Radio"
codesign "${signing[@]}" "$bundle"
codesign --verify --strict "$resources/Radio/Radio"
codesign --verify --deep --strict "$bundle"
ditto -c -k --keepParent "$bundle" "$stage/RGNode-Manager.zip"
mv -f "$stage/RGNode-Manager.zip" dist/RGNode-Manager.zip
if [[ -d "dist/RGNode Manager.app" ]]; then
    mv "dist/RGNode Manager.app" "$stage/previous.app"
fi
mv "$bundle" dist/
echo "Built dist/RGNode Manager.app and dist/RGNode-Manager.zip"
