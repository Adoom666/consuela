#!/bin/zsh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
APP="$ROOT/Consuela.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/sprites/kerry" "$APP/Contents/Resources/sprites/psychonaut" "$APP/Contents/Resources/audio"

swiftc -O \
  "$ROOT/ConsuelaViews.swift" \
  "$ROOT/ConsuelaStreamPlayer.swift" \
  "$ROOT/ConsuelaFlux.swift" \
  "$ROOT/ConsuelaSTT.swift" \
  "$ROOT/ConsuelaSSE.swift" \
  "$ROOT/ConsuelaPlugins.swift" \
  "$ROOT/ConsuelaSettingsStore.swift" \
  "$ROOT/ConsuelaSettings.swift" \
  "$ROOT/ConsuelaCharactersGallery.swift" \
  "$ROOT/ConsuelaCarnivoreAgents.swift" \
  "$ROOT/ConsuelaApp.swift" \
  -framework Cocoa \
  -framework SwiftUI \
  -framework Combine \
  -framework AVFoundation \
  -framework CoreAudio \
  -framework AudioToolbox \
  -framework Security \
  -framework Speech \
  -framework Carbon \
  -o "$APP/Contents/MacOS/Consuela"

cp "$ROOT/assets/sprites/"*.png "$APP/Contents/Resources/sprites/"
rm -f "$APP/Contents/Resources/sprites/_verify_dark_bg.png"
if [[ -d "$ROOT/assets/sprites/kerry" ]]; then
  cp "$ROOT/assets/sprites/kerry/"*.png "$APP/Contents/Resources/sprites/kerry/" 2>/dev/null || true
fi
if [[ -d "$ROOT/assets/sprites/psychonaut" ]]; then
  cp "$ROOT/assets/sprites/psychonaut/"*.png "$APP/Contents/Resources/sprites/psychonaut/" 2>/dev/null || true
fi
if [[ -d "$ROOT/assets/audio" ]]; then
  cp "$ROOT/assets/audio/"*.wav "$APP/Contents/Resources/audio/" 2>/dev/null || true
fi

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key>
  <string>Consuela</string>
  <key>CFBundleIdentifier</key>
  <string>com.consuela.desktop</string>
  <key>ConsuelaRepoDir</key>
  <string>__CONSUELA_REPO_DIR__</string>
  <key>CFBundleName</key>
  <string>Consuela</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>1.0</string>
  <key>LSUIElement</key>
  <true/>
  <key>NSMicrophoneUsageDescription</key>
  <string>Consuela listens for your voice commands to control Home Assistant.</string>
  <key>NSSpeechRecognitionUsageDescription</key>
  <string>Consuela uses on-device speech recognition to hear "Consuela" and your Home Assistant commands.</string>
</dict>
</plist>
PLIST

SIGN_ID="${CONSUELA_SIGN_ID:-}"
sed -i '' "s|__CONSUELA_REPO_DIR__|$ROOT|g" "$APP/Contents/Info.plist"
if [[ -n "$SIGN_ID" ]] && security find-identity -v -p codesigning 2>/dev/null | grep -q "$SIGN_ID"; then
  codesign --force --deep --sign "$SIGN_ID" "$APP"
else
  codesign --force --deep --sign - "$APP"
fi

# Keep /Applications/Consuela.app synced with identical signature & resources
rm -rf /Applications/Consuela.app
ditto "$APP" /Applications/Consuela.app
echo "Built $APP and synced to /Applications/Consuela.app successfully!"
