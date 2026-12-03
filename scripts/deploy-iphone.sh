#!/bin/bash
set -euo pipefail

usage() {
    cat <<'HELP'
Usage: ./scripts/deploy-iphone.sh --udid <UDID> --team <TEAM_ID> --bundle-id <BUNDLE_ID>

Lists wired device IDs with: idevice_id --list
Requires Xcode, libimobiledevice, and ios-deploy on an iOS 16 device.
HELP
}

die() { echo "$*" >&2; exit 1; }
cd "$(dirname "$0")/.."
device='' team='' bundle=''
while [[ $# -gt 0 ]]; do
    case "$1" in
        --help|-h) usage; exit 0 ;;
        --udid|--team|--bundle-id)
            [[ $# -ge 2 && "$2" != --* ]] || die "Missing value for $1"
            case "$1" in
                --udid) device="$2" ;;
                --team) team="$2" ;;
                --bundle-id) bundle="$2" ;;
            esac
            shift 2 ;;
        *) usage >&2; die "Unknown argument: $1" ;;
    esac
done
[[ "$device" =~ ^[a-fA-F0-9]+(-[a-fA-F0-9]+)?$ && "${#device}" -ge 20 ]] || die "Pass an iPhone UDID with --udid."
[[ "$team" =~ ^[A-Z0-9]{10}$ ]] || die "Pass the 10-character Apple signing team ID with --team."
[[ "$bundle" =~ ^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$ ]] || die "Pass a reverse-DNS identifier with --bundle-id."
for tool in xcodebuild xcrun idevice_id ideviceinfo; do
    command -v "$tool" >/dev/null || die "Missing $tool. Install Xcode and libimobiledevice."
done

require_usb() {
    idevice_id --list | awk -v target="$device" 'tolower($0) == tolower(target) {found=1} END {exit !found}' ||
        die "iPhone $device is unavailable over USB. Connect it by cable, unlock it, and tap Trust."
}

require_usb
product="$(ideviceinfo --udid "$device" --key ProductType)" || die "Could not read the iPhone. Unlock it and trust the Mac."
[[ "$product" == iPhone* ]] || die "The selected USB device is not an iPhone."
os="$(ideviceinfo --udid "$device" --key ProductVersion)" || die "Could not determine the iPhone's iOS version."
major="${os%%.*}"
[[ "$major" =~ ^[0-9]+$ && "$major" -ge 16 ]] || die "This app requires iOS 16.0 or later."
if [[ "$major" -eq 16 ]]; then
    command -v ios-deploy >/dev/null || die "For iOS 16, install ios-deploy."
else
    xcrun --find devicectl >/dev/null || die "For iOS 17 or later, select an Xcode version with devicectl."
fi

if [[ ! -f .build/libgit2/iphoneos/install/lib/libgit2.a ]]; then ./scripts/build-libgit2.sh; fi
if [[ ! -f .build/workbench/out/vs/code/browser/workbench/workbench.js ]]; then ./scripts/build-workbench.sh; fi
linuxkit=.build/ios-linuxkit/iphoneos/libMobileLinuxKit.a
if [[ ! -f "$linuxkit" || ! -s .build/ios-linuxkit/resources/CodexCLI/codex ||
      App/Native/LinuxTerminalBridge.c -nt "$linuxkit" || App/Native/LinuxTerminalBridge.h -nt "$linuxkit" ||
      scripts/build-linuxkit.sh -nt "$linuxkit" || scripts/prepare-linuxkit.py -nt "$linuxkit" ]]; then
    ./scripts/build-linuxkit.sh iphoneos
fi

derived="$PWD/.build/DeviceBuild"
xcodebuild -project MobileWorkspace.xcodeproj -scheme MobileWorkspace -configuration Debug \
    -destination "platform=iOS,id=$device" -derivedDataPath "$derived" \
    -allowProvisioningUpdates -allowProvisioningDeviceRegistration \
    "DEVELOPMENT_TEAM=$team" "PRODUCT_BUNDLE_IDENTIFIER=$bundle" build
app="$derived/Build/Products/Debug-iphoneos/MobileWorkspace.app"
[[ -x "$app/MobileWorkspace" ]] || die "The built app bundle is missing: $app"
[[ -s "$app/CodexCLI/codex" ]] || die "The built app bundle is missing CodexCLI/codex: $app"
require_usb
if [[ "$major" -eq 16 ]]; then
    ios-deploy --id "$device" --no-wifi --bundle "$app" --justlaunch
else
    xcrun devicectl device install app --device "$device" "$app"
    require_usb
    xcrun devicectl device process launch --device "$device" "$bundle"
fi
