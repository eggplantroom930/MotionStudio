#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
source "$root/ThirdParty/opencv.version"
sdk="${1:?Usage: build-opencv.sh iphoneos|iphonesimulator|macosx|linux}"
arch="${2:-arm64}"
source_dir="$root/build/opencv-source"
output="$root/build/opencv/$sdk"
build_dir="$root/build/opencv-build/$sdk"
source_archive="$source_dir/opencv.tar.gz"
configuration="${OPENCV_COMMIT}:$sdk:$arch:$(shasum -a 256 "$root/scripts/build-opencv.sh" | cut -d' ' -f1)"

if [[ -f "$output/.motionstudio-build" && -f "$output/lib/libopencv_video.a" ]] &&
   [[ "$(cat "$output/.motionstudio-build")" == "$configuration" ]]; then
    exit 0
fi

platform=()
case "$sdk" in
    iphoneos|iphonesimulator)
        platform=(-DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT="$sdk"
                  -DCMAKE_OSX_ARCHITECTURES="$arch" -DCMAKE_OSX_DEPLOYMENT_TARGET=17.0
                  -DCMAKE_XCODE_ATTRIBUTE_CODE_SIGNING_ALLOWED=NO)
        ;;
    macosx)
        platform=(-DCMAKE_OSX_SYSROOT=macosx -DCMAKE_OSX_ARCHITECTURES="$arch"
                  -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0)
        ;;
    linux) ;;
    *) echo "Unsupported build SDK: $sdk" >&2; exit 2 ;;
esac

mkdir -p "$source_dir"
if [[ ! -f "$source_archive" ]]; then
    curl --fail --silent --show-error --location --retry 3 \
        "https://codeload.github.com/opencv/opencv/tar.gz/$OPENCV_COMMIT" \
        --output "$source_archive.partial"
    mv "$source_archive.partial" "$source_archive"
fi
printf '%s  %s\n' "$OPENCV_ARCHIVE_SHA256" "$source_archive" | shasum -a 256 -c -
if [[ ! -d "$source_dir/opencv-$OPENCV_COMMIT" ]]; then
    tar -xzf "$source_archive" -C "$source_dir"
fi

cmake -S "$source_dir/opencv-$OPENCV_COMMIT" -B "$build_dir" -G Ninja \
    "${platform[@]}" -DCMAKE_INSTALL_PREFIX="$output" -DCMAKE_BUILD_TYPE=Release \
    -DOPENCV_LIB_INSTALL_PATH=lib -DOPENCV_INCLUDE_INSTALL_PATH=include/opencv4 \
    -DBUILD_SHARED_LIBS=OFF -DBUILD_LIST=core,imgproc,video,calib3d,features2d,flann \
    -DBUILD_opencv_world=OFF -DBUILD_TESTS=OFF -DBUILD_PERF_TESTS=OFF -DBUILD_EXAMPLES=OFF \
    -DBUILD_opencv_apps=OFF -DBUILD_opencv_objc=OFF -DBUILD_opencv_java=OFF \
    -DBUILD_opencv_python2=OFF -DBUILD_opencv_python3=OFF -DBUILD_DOCS=OFF \
    -DWITH_IPP=OFF -DWITH_ITT=OFF -DWITH_OPENCL=OFF -DWITH_ADE=OFF -DWITH_TBB=OFF \
    -DWITH_LAPACK=OFF -DWITH_EIGEN=OFF -DWITH_FFMPEG=OFF -DWITH_GSTREAMER=OFF \
    -DWITH_PROTOBUF=OFF -DWITH_OPENJPEG=OFF -DWITH_JPEG=OFF -DWITH_PNG=OFF \
    -DWITH_TIFF=OFF -DWITH_WEBP=OFF -DWITH_OPENEXR=OFF -DWITH_QUIRC=OFF \
    -DWITH_AVFOUNDATION=OFF -DWITH_V4L=OFF -DWITH_VTK=OFF -DWITH_OPENGL=OFF \
    -DWITH_GTK=OFF -DWITH_QT=OFF -DOPENCV_ENABLE_CCACHE=OFF \
    -DCPU_DISPATCH= -DENABLE_PRECOMPILED_HEADERS=OFF
cmake --build "$build_dir" --parallel "${MOTIONSTUDIO_BUILD_JOBS:-$(getconf _NPROCESSORS_ONLN)}"
cmake --install "$build_dir"
test -f "$output/lib/libopencv_video.a"
printf '%s\n' "$configuration" > "$output/.motionstudio-build"
