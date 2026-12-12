#!/usr/bin/env bash
set -euo pipefail
version=1.22.0
directory=build/ai-runtime
if [[ -f "$directory/onnxruntime.xcframework/Info.plist" ]]; then exit 0; fi
mkdir -p "$directory"
archive=$(mktemp)
trap 'rm -f "$archive"' EXIT
curl --fail --location --silent --show-error --retry 3 \
  "https://download.onnxruntime.ai/pod-archive-onnxruntime-c-$version.zip" -o "$archive"
if [[ -n "${MOTIONSTUDIO_ONNX_ARCHIVE_SHA256:-}" ]]; then
  printf '%s  %s\n' "$MOTIONSTUDIO_ONNX_ARCHIVE_SHA256" "$archive" | shasum -a 256 -c -
fi
unzip -q -o "$archive" -d "$directory"
test -f "$directory/onnxruntime.xcframework/Info.plist"
