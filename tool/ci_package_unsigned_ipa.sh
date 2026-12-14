#!/usr/bin/env bash
set -euo pipefail

: "${VERSION_NAME:?}" "${VERSION_CODE:?}"
output=${1:?Expected output directory}
app=build/ios/iphoneos/Runner.app
plist="$app/Info.plist"
name="Jellume-$VERSION_NAME-ios-unsigned.ipa"

check_field() {
  local actual
  actual=$(plutil -extract "$1" raw "$plist")
  if [[ "$actual" != "$2" ]]; then
    echo "Unexpected $1: $actual (expected $2)" >&2
    exit 1
  fi
}

check_field CFBundleIdentifier app.altriayu.jellume
check_field CFBundleSupportedPlatforms.0 iPhoneOS
check_field CFBundleShortVersionString "$VERSION_NAME"
check_field CFBundleVersion "$VERSION_CODE"
lipo "$app/Runner" -verify_arch arm64
lipo "$app/Frameworks/App.framework/App" -verify_arch arm64
if [[ -e "$app/embedded.mobileprovision" || -e "$app/_CodeSignature" ]] || codesign -d "$app" 2>/dev/null; then
  echo "Expected an unsigned Runner.app without a provisioning profile" >&2
  exit 1
fi

scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
mkdir -p "$output" "$scratch/Payload"
ditto --norsrc "$app" "$scratch/Payload/Runner.app"
ditto -c -k --norsrc --keepParent "$scratch/Payload" "$output/$name"
(cd "$output" && unzip -tq "$name" && shasum -a 256 "$name" > "$name.sha256")
