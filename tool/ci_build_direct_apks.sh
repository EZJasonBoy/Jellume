#!/usr/bin/env bash
set -euo pipefail

output_dir=${1:?Provide an APK output directory}
version_name=${2:?Provide the app version}
version_code=${3:?Provide the Android build number}
aapt="${ANDROID_HOME:?Install Android build tools}/build-tools/36.0.0/aapt"
export ORG_GRADLE_PROJECT_unsignedRelease=true
mkdir -p "$output_dir"

for arch in arm64 armv7; do
  case "$arch" in
    arm64) platform=android-arm64; abi=arm64-v8a ;;
    armv7) platform=android-arm; abi=armeabi-v7a ;;
  esac
  flutter build apk --release --flavor direct --target-platform "$platform" \
    --dart-define="SENTRY_DSN=${SENTRY_DSN:-}"
  apk=build/app/outputs/flutter-apk/app-direct-release.apk
  python3 tool/verify_android_release.py --abi "$abi" --apk "$apk"
  badging=$("$aapt" dump badging "$apk")
  if [[ "$badging" == *android.permission.USE_BIOMETRIC* || "$badging" == *android.permission.USE_FINGERPRINT* ]]; then
    echo "Unexpected biometric permission in $apk ($abi)" >&2
    exit 1
  fi
  [[ "$badging" == *"package: name='app.altriayu.jellume' versionCode='$version_code' versionName='$version_name'"* ]]
  [[ "$(awk '/^native-code:/ {print}' <<< "$badging")" == "native-code: '$abi'" ]]

  # Flutter writes both builds to the same path. Save each APK before the next build.
  cp "$apk" "$output_dir/unsigned-$arch.apk"
  if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
    aot_sha256=$(unzip -p "$apk" "lib/$abi/libapp.so" | sha256sum | cut -d' ' -f1)
    printf 'aot_sha256_%s=%s\n' "$arch" "$aot_sha256" >> "$GITHUB_OUTPUT"
  fi
done
