#!/usr/bin/env bash
set -euo pipefail

app=${1:?Usage: package-ipa.sh path/to/MotionStudio.app path/to/MotionStudio.ipa [display-name]}
ipa=${2:?Usage: package-ipa.sh path/to/MotionStudio.app path/to/MotionStudio.ipa [display-name]}
display_name=${3:-}
[[ -f "$app/Info.plist" && -x "$app/MotionStudio" && "${app##*/}" == MotionStudio.app ]]

mkdir -p "$(dirname "$ipa")"
ipa="$(cd "$(dirname "$ipa")" && pwd)/$(basename "$ipa")"
staging="$(mktemp -d)"
trap 'rm -rf "$staging"' EXIT
mkdir "$staging/Payload"
cp -R "$app" "$staging/Payload/MotionStudio.app"
if [[ -n "$display_name" ]]; then
    if [[ "$display_name" =~ [[:cntrl:]] || ! "$display_name" =~ [^[:space:]] || ${#display_name} -gt 32 ]]; then
        echo "The app display name must be 1–32 characters without line breaks or control characters." >&2
        exit 2
    fi
    plutil -replace CFBundleDisplayName -string "$display_name" "$staging/Payload/MotionStudio.app/Info.plist"
fi
(
    cd "$staging"
    zip -q -r MotionStudio.ipa Payload
)
unzip -tq "$staging/MotionStudio.ipa"
mv -f "$staging/MotionStudio.ipa" "$ipa"
