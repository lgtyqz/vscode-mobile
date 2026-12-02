#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
version=1.9.7
digest=1a4fbe7589e814777ae76b64734ad80f4ecad22cd33a22682a2aaea4ae5375e7
build="$PWD/.build/libgit2"
mkdir -p "$build"
archive="${LIBGIT2_ARCHIVE:-$build/libgit2-$version.tar.gz}"
if [[ ! -f "$archive" ]]; then
    curl -fL --retry 2 -o "$archive.download" "https://codeload.github.com/libgit2/libgit2/tar.gz/refs/tags/v$version"
    mv "$archive.download" "$archive"
fi
actual="$(shasum -a 256 "$archive" | awk '{print $1}')"
[[ "$actual" == "$digest" ]] || { echo "libgit2 archive checksum mismatch" >&2; exit 1; }
if [[ ! -f "$build/libgit2-$version/CMakeLists.txt" ]]; then
    tar -xzf "$archive" -C "$build"
fi
src="$build/libgit2-$version"
python3 scripts/prepare-libgit2.py "$src"
for sdk in iphoneos iphonesimulator; do
    arch=arm64
    if [[ "$sdk" == iphonesimulator ]]; then arch='arm64;x86_64'; fi
    cmake -S "$src" -B "$build/$sdk" \
        -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT="$(xcrun --sdk "$sdk" --show-sdk-path)" \
        -DCMAKE_OSX_ARCHITECTURES="$arch" -DCMAKE_OSX_DEPLOYMENT_TARGET=16.0 \
        -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF -DBUILD_TESTS=OFF \
        -DBUILD_CLI=OFF -DUSE_SSH=OFF -DUSE_HTTPS=SecureTransport
    cmake --build "$build/$sdk" --parallel "$(sysctl -n hw.ncpu)"
    cmake --install "$build/$sdk" --prefix "$build/$sdk/install"
done
cp "$src/COPYING" "$build/libgit2-LICENSE.txt"
