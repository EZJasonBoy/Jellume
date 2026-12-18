#!/usr/bin/env bash
set -euo pipefail

mode=${1:?Use verify or play}
if [[ "$mode" != verify && "$mode" != play ]]; then
  echo 'Use verify or play' >&2
  exit 1
fi

version=$(sed -nE 's/^version: ([^[:space:]]+)$/\1/p' pubspec.yaml)
if [[ ! "$version" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\+[1-9][0-9]*$ ]]; then
  echo 'Expected a semver and positive build number in pubspec.yaml' >&2
  exit 1
fi
version_name=${version%+*}
version_code=${version##*+}
if [[ "$mode" == play || -n "${RELEASE_TAG:-}" ]]; then
  if [[ "${RELEASE_TAG:-}" != "v$version_name" ]]; then
    echo "Select tag v$version_name for $version" >&2
    exit 1
  fi
  git fetch --no-tags origin "refs/tags/$RELEASE_TAG"
  if [[ "$(git rev-parse 'FETCH_HEAD^{commit}')" != "$(git rev-parse HEAD)" ]]; then
    echo 'The release tag must point to the workflow commit' >&2
    exit 1
  fi
fi

export ORG_GRADLE_PROJECT_unsignedRelease=true
flutter pub get --enforce-lockfile
if [[ "$mode" == verify ]]; then
  bash tool/ci_build_direct_apks.sh "${RUNNER_TEMP:-/tmp}/direct-verify" "$version_name" "$version_code"
fi

flutter build appbundle --release --flavor play --target-platform android-arm,android-arm64 \
  --dart-define="SENTRY_DSN=${SENTRY_DSN:-}"
aab=build/app/outputs/bundle/playRelease/app-play-release.aab
for abi in armeabi-v7a arm64-v8a; do
  python3 tool/verify_android_release.py --flavor play --aab "$aab" --abi "$abi"
done
bundletool=$(mktemp "${RUNNER_TEMP:-/tmp}/bundletool.XXXXXX")
trap 'rm -f "$bundletool"' EXIT
curl --fail --silent --show-error --location --retry 3 \
  https://github.com/google/bundletool/releases/download/1.18.3/bundletool-all-1.18.3.jar \
  --output "$bundletool"
echo "a099cfa1543f55593bc2ed16a70a7c67fe54b1747bb7301f37fdfd6d91028e29  $bundletool" | shasum -a 256 -c -
java -jar "$bundletool" validate --bundle="$aab" >/dev/null
play_manifest=$(java -jar "$bundletool" dump manifest --bundle="$aab")
for permission in USE_BIOMETRIC USE_FINGERPRINT REQUEST_INSTALL_PACKAGES; do
  if [[ "$play_manifest" == *"android.permission.$permission"* ]]; then
    echo "Unexpected permission in Play bundle: $permission" >&2
    exit 1
  fi
done
manifest() {
  java -jar "$bundletool" dump manifest --bundle="$aab" --xpath="$1"
}
[[ "$(manifest '/manifest/@package')" == app.altriayu.jellume.play ]]
[[ "$(manifest '/manifest/@android:versionName')" == "$version_name" ]]
[[ "$(manifest '/manifest/@android:versionCode')" == "$version_code" ]]
python3 - "$aab" <<'PY'
import sys
from zipfile import ZipFile

with ZipFile(sys.argv[1]) as archive:
    abis = {name.split('/')[2] for name in archive.namelist()
            if name.startswith('base/lib/') and name.endswith('.so')}
if abis != {'armeabi-v7a', 'arm64-v8a'}:
    raise SystemExit(f'Unexpected AAB ABIs: {sorted(abis)}')
PY

if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  printf 'version_code=%s\n' "$version_code" >> "$GITHUB_OUTPUT"
fi
