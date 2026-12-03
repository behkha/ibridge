#!/usr/bin/env bash
# Renders the app icon sets into the asset catalog (or the folder given) and checks them. Run from anywhere.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
out="${1:-$root/ios/iBridge/Resources/Assets.xcassets}"
mkdir -p "$root/tools/app-icons/build"
swiftc -O -o "$root/tools/app-icons/build/app-icons" "$root/ios/iBridge/App/IconArt.swift" "$root/tools/app-icons/main.swift"
"$root/tools/app-icons/build/app-icons" "$out"
