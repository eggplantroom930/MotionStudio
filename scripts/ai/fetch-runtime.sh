#!/usr/bin/env bash
set -euo pipefail
version=1.24.2
directory=build/ai-runtime
checksum=f7100a992d2a8135168c8afd831e6a58b465349101982aa58b3e11d36e600b54
mkdir -p "$directory" build/ai-models build/privacy-test-models
if [[ -f "$directory/$checksum" ]]; then exit 0; fi
archive=$(mktemp)
trap 'rm -f "$archive"' EXIT
name="pod-archive-onnxruntime-c-$version.zip"
# Microsoft's pod publisher uploads to this Azure account. If that endpoint
# is unavailable, fetch the byte-identical artifact and verify the original
# Microsoft Package.swift checksum before opening it.
if ! curl --fail --location --silent --show-error --max-time 25 \
  "https://onnxruntimepackages.blob.core.windows.net/\$web/$name" -o "$archive"; then
    curl --fail --location --silent --show-error --retry 2 \
      "https://github.com/pinweb/onnxruntime-swift-package-manager/releases/download/1.24.3/$name" -o "$archive"
fi
printf '%s  %s\n' "$checksum" "$archive" | shasum -a 256 -c -
unzip -q -o "$archive" -d "$directory"
test -f "$directory/onnxruntime.xcframework/Info.plist"
touch "$directory/$checksum"
