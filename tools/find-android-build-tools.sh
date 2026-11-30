#!/usr/bin/env bash
set -euo pipefail

sdk_root="${ANDROID_SDK_ROOT:-${ANDROID_HOME:-}}"
if [[ -z "$sdk_root" && -f android/local.properties ]]; then
  sdk_root="$(sed -n 's/^sdk.dir=//p' android/local.properties | head -n 1)"
fi
if [[ -z "$sdk_root" || ! -d "$sdk_root/build-tools" ]]; then
  echo "Android SDK build tools were not found." >&2
  exit 1
fi
if (( $# == 0 )); then
  echo "Specify the Android build tools you need." >&2
  exit 1
fi
while IFS= read -r directory; do
  usable=true
  for tool in "$@"; do
    if [[ ! -x "$directory/$tool" ]]; then
      usable=false
      break
    fi
  done
  if "$usable"; then
    printf '%s\n' "$directory"
    exit 0
  fi
done < <(find "$sdk_root/build-tools" -mindepth 1 -maxdepth 1 -type d | LC_ALL=C sort -Vr)
echo "No installed Android build-tools directory contains: $*" >&2
exit 1
