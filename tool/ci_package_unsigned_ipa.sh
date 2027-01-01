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
lipo "$app/Frameworks/JellumeDolbyMux.framework/JellumeDolbyMux" -verify_arch arm64
if [[ -e "$app/embedded.mobileprovision" || -e "$app/_CodeSignature" ]] || codesign -d "$app" 2>/dev/null; then
  echo "Expected an unsigned Runner.app without a provisioning profile" >&2
  exit 1
fi

scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
mkdir -p "$output" "$scratch/Payload"
ditto --norsrc "$app" "$scratch/Payload/Runner.app"
# A device build can include Xcode's temporary iOS 100.0 stubs for the
# static SwiftPM dependencies. Direct IPAs skip Xcode's archive/export step.
# Keep every resource bundle and every dynamically referenced framework.
python3 - "$scratch" <<'PY'
from pathlib import Path
import plistlib, re, subprocess, sys

root = Path(sys.argv[1])
app = root / 'Payload/Runner.app'
images = [app / 'Runner']
stubs = []
for fw in (app / 'Frameworks').glob('*.framework'):
    info = plistlib.loads((fw / 'Info.plist').read_bytes())
    image = fw / info['CFBundleExecutable']
    images.append(image)
    if (info.get('MinimumOSVersion') == '100.0'
            and info['CFBundleIdentifier'].startswith('com.mpvkit.')
            and set(fw.iterdir()) == {fw / 'Info.plist', image}
            and not subprocess.check_output(['nm', '-gU', image], stderr=subprocess.DEVNULL).strip()):
        stubs.append(fw)
if stubs:
    names = {fw.name for fw in stubs}
    for binary in images:
        linked = subprocess.check_output(['otool', '-L', binary], text=True)
        deps = set(re.findall(r'/([^/\s]+\.framework)/', linked)) - {binary.parent.name}
        if names & deps:
            raise SystemExit(f'Unexpected dependency on Xcode stub: {names & deps}')
for fw in stubs:
    fw.rename(root / fw.name)
print(f'Omitted {len(stubs)} unreferenced MPVKit stubs from the IPA')
PY
ditto -c -k --norsrc --keepParent "$scratch/Payload" "$output/$name"
(cd "$output" && unzip -tq "$name" && shasum -a 256 "$name" > "$name.sha256")
