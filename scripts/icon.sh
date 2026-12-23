#!/bin/bash
# Compiles Resources/AppIcon.icon, the Icon Composer document, into the two files the
# app ships: Assets.car (light, dark, clear, and tinted) and AppIcon.icns (the fallback).
#
# Run it after editing the icon. It needs Xcode 27; bundle.sh only copies the results,
# so building the app does not.
set -euo pipefail

cd "$(dirname "$0")/.."
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT

# Absolute paths: actool hands the work to a shared helper with its own working directory.
xcrun actool "$PWD/Resources/AppIcon.icon" --compile "$OUT" --app-icon AppIcon \
    --platform macosx --target-device mac --minimum-deployment-target 26.0 \
    --output-partial-info-plist "$OUT/partial.plist" \
    --errors --warnings --output-format human-readable-text

cp "$OUT/Assets.car" "$OUT/AppIcon.icns" Resources/
echo "Compiled Resources/Assets.car and Resources/AppIcon.icns"
