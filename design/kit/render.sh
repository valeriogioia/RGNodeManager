#!/bin/bash
# Render the design guide from the app's own components, without its launch or network tasks.
set -euo pipefail
cd "$(dirname "$0")/../.."
work="$(mktemp -d "${TMPDIR:-/tmp}/rgm-kit.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
sources=()
for file in Sources/RGNodeManager/*.swift; do
    [[ "$file" == */App.swift ]] || sources+=("$file")
done
xcrun swiftc -swift-version 6 -target arm64-apple-macosx14.0 -parse-as-library -j 4 \
    "${sources[@]}" design/kit/Render.swift -o "$work/Render"
"$work/Render" -AppleLanguages '(en)' -AppleLocale en_US
