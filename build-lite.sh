#!/bin/bash
# Builds "Verbaline Lite.app": the minimal version (fn to talk, Apple's built-in speech engine, AI cleanup, paste,
# music turned down). Full Verbaline (build.sh) is not touched. No Whisper, so no Homebrew libraries.
#   ./build-lite.sh            build only
#   ./build-lite.sh --install  build, copy to /Applications, and restart Verbaline Lite (ONLY from main)
# VERBALINE_TESTING=1 adds the --bench test mode.
set -euo pipefail
cd "$(dirname "$0")"
ENV_FILE=local.env
[[ -f "$ENV_FILE" ]] || ENV_FILE="$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)/../local.env"
setting() { [[ -f "$ENV_FILE" ]] && sed -n -E "s/^$1=\"?([^\"]*)\"?[[:space:]]*$/\1/p" "$ENV_FILE" | tail -1 || true; }
IDENTITY="$(setting VERBALINE_SIGN_IDENTITY)"
BUNDLE_ID=local.verbaline.lite
FLAGS=()
[[ "${VERBALINE_TESTING:-}" == 1 ]] && FLAGS+=(-D VERBALINE_TESTING)

OUT="${VERBALINE_BUILD_DIR:-$HOME/Library/Caches/Verbaline-lite-build.noindex}"
APP="$OUT/Verbaline Lite.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp lite/Info.plist "$APP/Contents/Info.plist"
cp resources/LiteIcon.icns "$APP/Contents/Resources/AppIcon.icns"   # icon C, drawn by scripts/render-lite-icon.swift
cp resources/LiteNothing.wav "$APP/Contents/Resources/LiteNothing.wav"   # "nothing went through" sound (#31, picked 2026-11-23)

# Only the parts Lite needs. Each of these is self-contained (no Whisper, meetings, stats or settings window).
SHARED=(src/FnKeyMonitor.swift src/AudioRecorder.swift src/MicCapture.swift src/MusicDucker.swift
        src/TextInserter.swift src/AXText.swift src/TextCleaner.swift src/PersonalDictionary.swift src/SpeechGate.swift src/SystemAudioTap.swift)
swiftc -swift-version 5 -O -target arm64-apple-macos26.0 -parse-as-library ${FLAGS[@]+"${FLAGS[@]}"} \
  "${SHARED[@]}" lite/*.swift -o "$APP/Contents/MacOS/Verbaline Lite"

xattr -cr "$APP"
SIGN=(--force --options runtime --entitlements lite/Lite.entitlements --identifier "$BUNDLE_ID")
if [[ -n "$IDENTITY" ]] && security find-certificate -c "$IDENTITY" >/dev/null 2>&1; then
  codesign "${SIGN[@]}" --sign "$IDENTITY" "$APP"
else
  echo "WARNING: no signing identity (local.env) — ad-hoc signing; macOS will ask for permissions again" >&2
  codesign "${SIGN[@]}" --sign - "$APP"
fi
echo "Built $APP"

if [[ "${1:-}" == "--install" ]]; then
  [[ "$(git branch --show-current)" == main ]] || { echo "Install only from main." >&2; exit 1; }
  osascript -e 'tell application id "local.verbaline.lite" to quit' >/dev/null 2>&1 || true
  sleep 1
  rm -rf "/Applications/Verbaline Lite.app"
  cp -R "$APP" "/Applications/Verbaline Lite.app"
  open "/Applications/Verbaline Lite.app"
  echo "Installed /Applications/Verbaline Lite.app and restarted it"
fi
