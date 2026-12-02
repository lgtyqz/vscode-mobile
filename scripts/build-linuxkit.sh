#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

build="$PWD/.build/ios-linuxkit"
src="$build/source"
revision=23800b819ad66794dabe4aa3831397f39b34baab
alpine=alpine-minirootfs-3.24.2-aarch64.tar.gz
digest=9bf70a7f18ea44094cbb5f70c58f9af129c8214745743db0e68e5502cc2ce773
mkdir -p "$build"

if ! command -v meson >/dev/null || ! command -v ninja >/dev/null; then
    echo "Install Meson and Ninja before building ios-linuxkit (brew install meson ninja)." >&2
    exit 1
fi
if [[ ! -d "$src/.git" ]]; then
    git clone --depth 1 --branch v2.5.2 https://github.com/rcarmo/ios-linuxkit.git "$src"
fi
[[ "$(git -C "$src" rev-parse HEAD)" == "$revision" ]] || { echo "Unexpected ios-linuxkit source revision." >&2; exit 1; }
if [[ ! -f "$src/deps/libarchive/libarchive/archive.h" ]]; then
    git -C "$src" submodule update --init --depth 1 deps/libarchive
fi
if [[ ! -f "$build/$alpine" ]]; then
    curl -fL --retry 2 -o "$build/$alpine.download" "https://dl-cdn.alpinelinux.org/alpine/v3.24/releases/aarch64/$alpine"
    mv "$build/$alpine.download" "$build/$alpine"
fi
actual="$(shasum -a 256 "$build/$alpine" | awk '{print $1}')"
[[ "$actual" == "$digest" ]] || { echo "Alpine root filesystem checksum mismatch." >&2; exit 1; }
python3 scripts/prepare-linuxkit.py "$src"

if [[ $# == 0 ]]; then set -- iphoneos iphonesimulator; fi
for sdk in "$@"; do
    case "$sdk" in
        iphoneos) target=arm64-apple-ios16.0 ;;
        iphonesimulator) target=arm64-apple-ios16.0-simulator ;;
        macosx) target=arm64-apple-macos13.0 ;;
        *) echo "Unsupported ios-linuxkit SDK $sdk." >&2; exit 1 ;;
    esac
    out="$build/$sdk"
    mkdir -p "$out"
    cross="$out/cross.ini"
    cat > "$cross" <<EOF
[binaries]
c = ['xcrun', '--sdk', '$sdk', 'clang']
ar = ['xcrun', '--sdk', '$sdk', 'ar']

[host_machine]
system = 'darwin'
cpu_family = 'aarch64'
cpu = 'aarch64'
endian = 'little'

[built-in options]
c_args = ['-target', '$target']
c_link_args = ['-target', '$target']

[properties]
needs_exe_wrapper = true
EOF
    if [[ ! -f "$out/build.ninja" ]]; then
        meson setup "$out" "$src" --cross-file "$cross" --buildtype=release \
            -Dguest_arch=arm64 -Djit=false -Djit_emit=false
    fi
    ninja -C "$out" libish.a libish_emu.a libfakefs.a
    xcrun --sdk "$sdk" clang -target "$target" -std=gnu11 -O2 -DGUEST_ARM64=1 \
        -I "$src" -I "$src/vdso/arm64" -I "$out" \
        -c App/Native/LinuxTerminalBridge.c -o "$out/LinuxTerminalBridge.o"
    xcrun --sdk "$sdk" clang -target "$target" -std=gnu11 -O2 \
        -I "$src" -I "$src/deps/libarchive/libarchive" \
        -c "$src/tools/fakefs.c" -o "$out/fakefs-import.o"
    xcrun --sdk "$sdk" libtool -static -o "$out/libMobileLinuxKit.a" \
        "$out/LinuxTerminalBridge.o" "$out/fakefs-import.o" \
        "$out/libish.a" "$out/libish_emu.a" "$out/libfakefs.a"
done

mkdir -p "$build/resources"
cp "$build/$alpine" "$build/resources/Alpine-rootfs.tar.gz"
cp "$src/LICENSE.md" "$build/resources/ios-linuxkit-LICENSE.md"
cp "$src/LICENSE.IOS" "$build/resources/ios-linuxkit-LICENSE.IOS"
