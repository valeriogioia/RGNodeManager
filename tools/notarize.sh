#!/bin/bash
# Submit a Developer ID build only on an explicit request.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $# != 2 || "$1" != "--submit" || -z "$2" ]]; then
    echo "Usage: tools/notarize.sh --submit <keychain-profile>" >&2
    exit 2
fi
app="dist/RGNode Manager.app"
archive="dist/RGNode-Manager.zip"
codesign --verify --deep --strict "$app"
if ! codesign -dv --verbose=4 "$app" 2>&1 | grep 'Authority=Developer ID Application:' >/dev/null; then
    echo "Rebuild with SIGN_IDENTITY set to your Developer ID Application certificate." >&2
    exit 1
fi
stage="$(mktemp -d .build/notary.XXXXXX)"
ditto -c -k --keepParent "$app" "$stage/submission.zip"
xcrun notarytool submit "$stage/submission.zip" --keychain-profile "$2" --wait
xcrun stapler staple "$app"
xcrun stapler validate "$app"
spctl --assess --type execute --verbose=2 "$app"
ditto -c -k --keepParent "$app" "$stage/release.zip"
mv -f "$stage/release.zip" "$archive"
echo "Notarized archive created in $archive"
