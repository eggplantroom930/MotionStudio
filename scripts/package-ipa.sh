#!/usr/bin/env bash
set -euo pipefail

app=${1:?Usage: package-ipa.sh path/to/MotionStudio.app path/to/MotionStudio.ipa}
ipa=${2:?Usage: package-ipa.sh path/to/MotionStudio.app path/to/MotionStudio.ipa}
[[ -f "$app/Info.plist" && -x "$app/MotionStudio" && "${app##*/}" == MotionStudio.app ]]

mkdir -p "$(dirname "$ipa")"
ipa="$(cd "$(dirname "$ipa")" && pwd)/$(basename "$ipa")"
staging="$(mktemp -d)"
trap 'rm -rf "$staging"' EXIT
mkdir "$staging/Payload"
cp -R "$app" "$staging/Payload/MotionStudio.app"
(
    cd "$staging"
    zip -q -r MotionStudio.ipa Payload
)
unzip -tq "$staging/MotionStudio.ipa"
mv -f "$staging/MotionStudio.ipa" "$ipa"
