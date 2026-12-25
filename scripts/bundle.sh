#!/bin/bash
# Builds AgentIsland.app: a menu-bar-only app bundle with the hook forwarder inside, and
# the lid helper, ready to install.
#
#   scripts/bundle.sh [release|debug]     APP=/path/To.app builds it somewhere else
set -euo pipefail

cd "$(dirname "$0")/.."
CONFIGURATION="${1:-release}"
APP="${APP:-build/AgentIsland.app}"

echo "Building ($CONFIGURATION)..."
swift build -c "$CONFIGURATION" --product AgentIsland
swift build -c "$CONFIGURATION" --product agent-island-hook
swift build -c "$CONFIGURATION" --product agent-island-power
BIN_DIR="$(swift build -c "$CONFIGURATION" --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp "$BIN_DIR/AgentIsland" "$APP/Contents/MacOS/AgentIsland"
cp "$BIN_DIR/agent-island-hook" "$APP/Contents/MacOS/agent-island-hook"
cp "$BIN_DIR/agent-island-power" "$APP/Contents/MacOS/agent-island-power"
cp scripts/power-helper.sh "$APP/Contents/Resources/"

# Compiled from Resources/AppIcon.icon by scripts/icon.sh.
cp Resources/Assets.car Resources/AppIcon.icns "$APP/Contents/Resources/"
cp Resources/AgentIsland.sdef "$APP/Contents/Resources/"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>Agent Island</string>
    <key>CFBundleDisplayName</key>
    <string>Agent Island</string>
    <key>CFBundleIdentifier</key>
    <string>com.agentisland.app</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIconName</key>
    <string>AppIcon</string>
    <key>CFBundleExecutable</key>
    <string>AgentIsland</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>26.0</string>
    <!-- Menu bar only: no Dock icon or app switcher entry, except while the
         main window is open (the app switches itself to a regular app then). -->
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSAppleScriptEnabled</key>
    <true/>
    <key>OSAScriptingDefinition</key>
    <string>AgentIsland.sdef</string>
    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleURLName</key>
            <string>com.agentisland.app</string>
            <key>CFBundleURLSchemes</key>
            <array><string>agentisland</string></array>
        </dict>
    </array>
    <!-- Asked for only by a trigger that needs it. -->
    <key>NSLocationWhenInUseUsageDescription</key>
    <string>macOS only tells an app the name of your Wi-Fi network if it may know your location. A trigger you set up uses the name, and nothing else.</string>
    <key>NSBluetoothAlwaysUsageDescription</key>
    <string>A trigger can keep this Mac awake while a Bluetooth device you choose is connected.</string>
    <key>NSCalendarsFullAccessUsageDescription</key>
    <string>A trigger can keep this Mac awake while one of your meetings is on. Your events are never saved or sent anywhere.</string>
</dict>
</plist>
PLIST

# What Shortcuts, Spotlight, and the Focus settings read to find the app's actions. Only
# Xcode's own tools can make it; without them the app works, but those do not list it.
CONST_VALUES="$(mktemp)"
find -L .build -path "*/$([[ "$CONFIGURATION" == release ]] && echo Release || echo Debug)/AgentIsland-p.build/*" -name "*.swiftconstvalues" 2>/dev/null > "$CONST_VALUES" || true
if [[ -s "$CONST_VALUES" ]] && xcrun --find appintentsmetadataprocessor >/dev/null 2>&1; then
    SOURCES="$(mktemp)"
    find "$PWD/Sources/AgentIsland" -name "*.swift" > "$SOURCES"
    xcrun appintentsmetadataprocessor --output "$APP/Contents/Resources" --force --quiet-warnings \
        --toolchain-dir "$(xcode-select -p)/Toolchains/XcodeDefault.xctoolchain" --module-name AgentIsland \
        --sdk-root "$(xcrun --sdk macosx --show-sdk-path)" --xcode-version "$(xcodebuild -version | sed -n 's/Build version //p')" \
        --platform-family macOS --deployment-target 26.0 --target-triple "$(uname -m)-apple-macos26.0" \
        --source-file-list "$SOURCES" --swift-const-vals-list "$CONST_VALUES" >/dev/null 2>&1 \
        || echo "Could not make the Shortcuts metadata; everything else works" >&2
    rm -f "$SOURCES"
fi
rm -f "$CONST_VALUES"

# macOS ties permissions, such as the one for calendars, to the signature. An ad hoc one
# changes with every build, so use a developer's own certificate when there is one.
IDENTITY="${SIGN_AS:-$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*) \([0-9A-F]\{40\}\) "Apple Development.*/\1/p' | head -1)}"
IDENTITY="${IDENTITY:--}"
for part in Contents/MacOS/agent-island-hook Contents/MacOS/agent-island-power ""; do
    codesign --force --sign "$IDENTITY" --timestamp=none "$APP${part:+/$part}"
done

echo "Built $APP"
echo "Run it with:  open $APP"
[[ "$CONFIGURATION" == debug ]] && echo "Demo mode:    open $APP --args --demo" || true
