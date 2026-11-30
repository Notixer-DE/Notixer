#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ -z "${FLUTTER_BIN:-}" ]]; then
  if [[ -x .tooling/flutter/bin/flutter ]]; then
    FLUTTER_BIN="$PWD/.tooling/flutter/bin/flutter"
  else
    FLUTTER_BIN=flutter
  fi
fi
if [[ -z "${GRADLE_USER_HOME:-}" && -d .tooling/gradle ]]; then
  export GRADLE_USER_HOME="$PWD/.tooling/gradle"
fi
# The existing locally installed preview was signed with this XDG key. Preserve
# it when available; otherwise retain Gradle's standard Android debug key.
if [[ -z "${NOTER_DEBUG_KEYSTORE:-}" && -f "${XDG_CONFIG_HOME:-$HOME/.config}/.android/debug.keystore" ]]; then
  export NOTER_DEBUG_KEYSTORE="${XDG_CONFIG_HOME:-$HOME/.config}/.android/debug.keystore"
fi
export FLUTTER_SUPPRESS_ANALYTICS=true
"$FLUTTER_BIN" pub get --enforce-lockfile
"$FLUTTER_BIN" build apk --release --no-pub
app_version="$(awk '/^version:/ {sub(/[+].*/, "", $2); print $2}' pubspec.yaml)"
if [[ ! "$app_version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "Invalid package version: $app_version" >&2
  exit 1
fi
build_tools="$(bash tools/find-android-build-tools.sh apksigner)"
source_apk="build/app/outputs/flutter-apk/app-release.apk"
"$build_tools/apksigner" verify --print-certs "$source_apk"
mkdir -p dist
artifact="dist/notixer_${app_version}_preview.apk"
cp "$source_apk" "$artifact"
sha256sum "$artifact"
echo "Android-Preview created: $artifact"
