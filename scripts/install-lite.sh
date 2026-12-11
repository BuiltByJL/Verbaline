#!/bin/bash
# Installs Verbaline Lite, or updates it to the newest version. The same command does both:
#
#   /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/BuiltByJL/Verbaline/main/scripts/install-lite.sh)"
#
# Lite uses Apple's built-in speech engine, so there is no Homebrew step and no speech model to download.
# It downloads the newest code into a temporary folder, builds Lite, replaces /Applications/Verbaline Lite.app,
# then deletes the temporary folder. Your word list (shared with full Verbaline) lives in
# ~/Library/Application Support/Verbaline and is never touched. Full Verbaline, if you have it, is not touched.
set -euo pipefail

REPO="${VERBALINE_REPO:-https://github.com/BuiltByJL/Verbaline.git}"   # override only for testing
SUPPORT="$HOME/Library/Application Support/Verbaline"
SAVED_ENV="$SUPPORT/build.env"          # signing settings, shared with full Verbaline's installer

say()  { printf '\n==> %s\n' "$*"; }
stop() { printf '\nStopped: %s\n' "$*" >&2; exit 1; }

[[ "$(id -u)" != 0 ]] || stop "don't run this with sudo; run it as yourself."

say "Checking this Mac"
[[ "$(uname -m)" == arm64 ]] || stop "Verbaline Lite needs a Mac with an Apple chip (M1 or newer)."
MAC_MAJOR="$(sw_vers -productVersion | cut -d. -f1)"
(( MAC_MAJOR >= 26 )) || stop "Verbaline Lite needs macOS 26 or newer (this Mac has $(sw_vers -productVersion))."
xcode-select -p >/dev/null 2>&1 || stop "Apple's command line tools are missing. Run: xcode-select --install
then run this command again."

say "Downloading the newest Verbaline Lite code"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/verbaline-lite-install.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
git clone --quiet --depth 1 "$REPO" "$WORK/Verbaline"
cd "$WORK/Verbaline"
[[ -f build-lite.sh && -f lite/Info.plist ]] || stop "this copy of the code has no Verbaline Lite in it."
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' lite/Info.plist)"
echo "Newest version: $VERSION"

# Signing settings (local.env), kept from the last install of either app.
mkdir -p "$SUPPORT"
[[ -f "$SAVED_ENV" ]] && cp "$SAVED_ENV" local.env

# Keep macOS permissions across updates: make (or reuse) the "Verbaline Local Signing" certificate.
if ! grep -q '^VERBALINE_SIGN_IDENTITY=' local.env 2>/dev/null; then
  say "Setting up signing so macOS remembers Verbaline Lite's permissions"
  echo "If a keychain window asks about codesign, click \"Always Allow\"."
  scripts/make-signing-identity.sh
fi
cp local.env "$SAVED_ENV"

say "Building and installing Verbaline Lite $VERSION (this takes about a minute)"
if [[ "${VERBALINE_BUILD_ONLY:-}" == 1 ]]; then ./build-lite.sh; else ./build-lite.sh --install; fi   # BUILD_ONLY: testing

say "Done: Verbaline Lite $VERSION is installed in Applications and running."
echo "Allow the Microphone when asked, then turn on Verbaline Lite in System Settings > Privacy & Security >"
echo "Accessibility and Input Monitoring. Only run one dictation app at a time: quit full Verbaline while using Lite."
