#!/bin/bash
set -euo pipefail

if [[ "$(uname -s)" != Darwin ]]; then
    echo 'An Xcode-equipped Mac is needed for the native iPhoneOS build.' >&2
    exit 2
fi
if [[ "$#" != 1 ]]; then
    echo 'Usage: bash scripts/build-test-ipa.sh OUTPUT_DIRECTORY' >&2
    exit 2
fi

root="$(cd -- "$(dirname -- "$0")/.." && pwd -P)"
mkdir -p -- "$1"
output="$(cd -- "$1" && pwd -P)"
[[ ! -e "$output/LiveTranslateProbe-P0.ipa" && ! -L "$output/LiveTranslateProbe-P0.ipa" ]]
[[ ! -e "$output/SHA256SUMS.txt" && ! -L "$output/SHA256SUMS.txt" ]]
work="$(mktemp -d "${TMPDIR:-/tmp}/LiveTranslateProbe.XXXXXXXX")"
trap 'rm -rf -- "$work"' EXIT

# Apple/Xcode builds both targets; no Apple ID or provisioning in CI.
xcodebuild \
    -project "$root/LiveTranslateProbe.xcodeproj" \
    -scheme LiveTranslateProbe \
    -configuration Release \
    -sdk iphoneos \
    -destination 'generic/platform=iOS' \
    -derivedDataPath "$work/DerivedData" \
    ARCHS=arm64 ONLY_ACTIVE_ARCH=NO \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
    build

product="$work/DerivedData/Build/Products/Release-iphoneos/LiveTranslateProbe.app"
app="$work/LiveTranslateProbe.app"
extension="$app/PlugIns/LiveTranslateBroadcast.appex"
ditto "$product" "$app"
python3 "$root/scripts/pack_probe.py" check-app "$app"

for executable in "$app/LiveTranslateProbe" "$extension/LiveTranslateBroadcast"; do
    if [[ "$(xcrun lipo -archs "$executable")" != arm64 ]]; then
        echo 'Unexpected executable architecture; need exactly arm64.' >&2
        exit 1
    fi
done

# These are local ad-hoc signatures with no certificate or profile; their
# purpose is to carry the requested entitlement for AltStore to read.
for bundle in "$extension" "$app"; do
    codesign --force --sign - --timestamp=none --generate-entitlement-der \
        --entitlements "$root/Config/Probe.entitlements" "$bundle"
    codesign --verify --strict "$bundle"
done
codesign --verify --deep --strict "$app"

codesign --display --entitlements - --xml "$app" > "$work/host-entitlements.plist"
codesign --display --entitlements - --xml "$extension" > "$work/extension-entitlements.plist"
python3 "$root/scripts/pack_probe.py" check-entitlements \
    "$work/host-entitlements.plist" "$work/extension-entitlements.plist"
python3 "$root/scripts/pack_probe.py" pack "$app" "$output/LiveTranslateProbe-P0.ipa"

(
    cd -- "$output"
    shasum -a 256 LiveTranslateProbe-P0.ipa > SHA256SUMS.txt
)
printf 'Prepared package for local re-signing: %s\n' "$output/LiveTranslateProbe-P0.ipa"
