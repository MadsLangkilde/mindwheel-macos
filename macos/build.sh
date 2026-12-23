#!/bin/bash
# Builds MindWheel.app into macos/build. With --release, also packs it into build/MindWheel-<version>.dmg to hand out;
# with --install, also copies it to ~/Applications. The two can be combined.
#
# Signing and notarizing, driven by the environment (all optional):
#   MINDWHEEL_SIGN_IDENTITY   a "Developer ID Application: …" certificate in the keychain (KB_SIGN_IDENTITY works too).
#                             Signs with the hardened runtime. Without it the app is signed ad hoc, as before.
#   MINDWHEEL_NOTARY_PROFILE  with --release: a notarytool keychain profile, made once with
#                             `xcrun notarytool store-credentials <name> --apple-id <id> --team-id <team>`. The app and
#                             the disk image are notarized by Apple and stapled, so macOS opens them without asking.
#   MINDWHEEL_NO_PYTHON=1     leave out the bundled Python (the app then uses the Mac's own python3).
set -euo pipefail
cd "$(dirname "$0")"

INSTALL=0
RELEASE=0
for arg in "$@"; do
  case "$arg" in
    --install) INSTALL=1 ;;
    --release) RELEASE=1 ;;
    *) echo "usage: $0 [--release] [--install]" >&2; exit 2 ;;
  esac
done

swift build -c release
BIN="$(swift build -c release --show-bin-path)/KB"

APP=build/MindWheel.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/MindWheel"
# Debug symbols name the folders of the Mac that built it: not in a build to hand out.
if [ "$RELEASE" = 1 ]; then strip -S "$APP/Contents/MacOS/MindWheel"; fi

ICON=build/AppIcon.icns
ICONS=../branding/app-icons/macos/AppIcon.appiconset
if [ ! -f "$ICON" ] || [ -n "$(find "$ICONS" -newer "$ICON")" ]; then
  rm -rf build/AppIcon.iconset
  mkdir -p build/AppIcon.iconset
  cp "$ICONS"/icon_*.png build/AppIcon.iconset/
  iconutil -c icns build/AppIcon.iconset -o "$ICON"
fi
cp "$ICON" "$APP/Contents/Resources/AppIcon.icns"

# The plugin goes inside the app, so a new Mac needs nothing else: sessions load it with --plugin-dir.
PLUGIN="$APP/Contents/Resources/plugin"
mkdir -p "$PLUGIN"
for part in .claude-plugin scripts skills hooks bin strategies docs README.md; do
  [ -e "../$part" ] && cp -R "../$part" "$PLUGIN/"
done
find "$PLUGIN" -name __pycache__ -type d -prune -exec rm -rf {} +
find "$PLUGIN" -name .DS_Store -delete

# Python 3 for the kb command line, so a new Mac needs no Python of its own: a pinned python-build-standalone build,
# checked against its SHA-256, trimmed, and tried with kb before it goes in. Any failure leaves it out with a warning;
# the app then uses the Mac's python3 as before.
PY_RELEASE=20261211
PY_VERSION=3.13.18
case "$(uname -m)" in
  arm64) PY_ARCH=aarch64; PY_SHA256=20f92cc152f5aa46ea47acace237833feb7c1b2a538e7845cca186aa69f99041 ;;
  x86_64) PY_ARCH=x86_64; PY_SHA256=55b6910ea46be6277d7076bae8a837f941907af146cba5327076a6d3e22d63ae ;;
  *) PY_ARCH= ;;
esac
bundle_python() {
  local name="cpython-$PY_VERSION+$PY_RELEASE-$PY_ARCH-apple-darwin-install_only_stripped.tar.gz"
  local cache="build/cache/$name"
  mkdir -p build/cache
  if [ ! -f "$cache" ] || [ "$(shasum -a 256 "$cache" | cut -d' ' -f1)" != "$PY_SHA256" ]; then
    rm -f "$cache"
    curl -fsSL --retry 2 -o "$cache.part" \
      "https://github.com/astral-sh/python-build-standalone/releases/download/$PY_RELEASE/$name" || { rm -f "$cache.part"; return 1; }
    mv "$cache.part" "$cache"
  fi
  if [ "$(shasum -a 256 "$cache" | cut -d' ' -f1)" != "$PY_SHA256" ]; then
    echo "warning: $name doesn't match its SHA-256" >&2
    rm -f "$cache"
    return 1
  fi
  local dest="$APP/Contents/Resources/python"
  rm -rf "$dest" build/python-unpack
  mkdir -p build/python-unpack
  tar -xzf "$cache" -C build/python-unpack || return 1
  mv build/python-unpack/python "$dest"
  rm -rf build/python-unpack
  local lib="$dest/lib/python${PY_VERSION%.*}"
  rm -rf "$dest/include" "$dest/share" "$lib/test" "$lib/idlelib" "$lib/tkinter" "$lib/turtledemo" "$lib/ensurepip" \
         "$lib/lib2to3" "$lib/pydoc_data" "$lib/site-packages"/pip* "$lib/config-"*
  rm -f "$lib/lib-dynload"/_tkinter* "$lib/lib-dynload"/*_test*
  find "$dest" -name __pycache__ -type d -prune -exec rm -rf {} +
  # What kb needs: the standard library it imports, HTTPS with macOS's certificates, and the CLI itself.
  SSL_CERT_FILE=/etc/ssl/cert.pem "$dest/bin/python3" -I -c '
import argparse, json, re, ssl, subprocess, urllib.request, zipfile, hashlib, sqlite3
assert ssl.create_default_context().cert_store_stats()["x509_ca"] > 0, "no CA certificates"
' || return 1
  KB_ROOT="$(mktemp -d)" "$dest/bin/python3" "$PLUGIN/scripts/kb.py" --help >/dev/null || return 1
  # Trying it wrote caches that name this Mac's folders: made again with paths inside the app only.
  find "$dest" "$PLUGIN" -name __pycache__ -type d -prune -exec rm -rf {} +
  "$dest/bin/python3" -I -B -m compileall -q -f -s "$PWD/$APP/Contents/Resources" -p / "$PWD/$lib" >/dev/null || return 1
}
if [ "${MINDWHEEL_NO_PYTHON:-}" != 1 ] && [ -n "$PY_ARCH" ]; then
  if bundle_python; then
    echo "Bundled Python $PY_VERSION ($(du -sh "$APP/Contents/Resources/python" | cut -f1))"
  else
    rm -rf "$APP/Contents/Resources/python"
    echo "warning: couldn't bundle Python $PY_VERSION; MindWheel will use the Mac's own python3" >&2
  fi
fi
VERSION="$(python3 -c 'import json;print(json.load(open("../.claude-plugin/plugin.json"))["version"])' 2>/dev/null || echo 0.1.0)"
# Every commit gets its own build number.
BUILD="$(git rev-list --count HEAD 2>/dev/null || echo 1)"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>MindWheel</string>
  <key>CFBundleDisplayName</key><string>MindWheel</string>
  <key>CFBundleExecutable</key><string>MindWheel</string>
  <key>CFBundleIdentifier</key><string>dk.langkilde.kb</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>KBGitCommit</key><string>$(git -C "$(dirname "$0")" rev-parse --short HEAD 2>/dev/null || echo dev)$(git -C "$(dirname "$0")" diff --quiet HEAD 2>/dev/null || echo "+")</string>
  <key>KBBuildDate</key><string>$(date "+%Y-%m-%d %H:%M")</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSSupportsAutomaticTermination</key><false/>
  <key>NSMicrophoneUsageDescription</key><string>MindWheel transcribes a meeting on this Mac when you turn on Transcribe. The audio is never stored or sent anywhere.</string>
  <key>NSLocalNetworkUsageDescription</key><string>MindWheel lets your phones and other people's MindWheels on this network find and reach this Mac, as you allow in Settings → Remote and Network.</string>
  <key>NSBonjourServices</key><array><string>_mindwheel._tcp</string></array>
  <key>NSAppleEventsUsageDescription</key><string>MindWheel opens Terminal for you when you sign in or install a tool, and asks macOS for your password when you install its lid helper.</string>
  <key>NSSpeechRecognitionUsageDescription</key><string>MindWheel turns meeting audio into text on this Mac, without sending it anywhere.</string>
  <key>UTExportedTypeDeclarations</key>
  <array>
    <dict>
      <key>UTTypeIdentifier</key><string>dk.langkilde.kb.session</string>
      <key>UTTypeDescription</key><string>MindWheel Session</string>
      <key>UTTypeConformsTo</key><array><string>public.data</string></array>
    </dict>
  </array>
  <key>CFBundleURLTypes</key>
  <array>
    <dict>
      <key>CFBundleURLName</key><string>dk.langkilde.kb</string>
      <key>CFBundleURLSchemes</key><array><string>kb</string><string>mindwheel</string></array>
    </dict>
  </array>
</dict>
</plist>
PLIST

# macOS keys privacy permissions (Screen & System Audio Recording, Microphone, Speech Recognition) to the app's
# designated requirement. An ad-hoc signature's default one is the build's hash, so every rebuild looked like a new
# app and lost them while System Settings still showed the app as allowed. Naming the bundle id keeps them across builds.
# KB_SIGN_IDENTITY signs with a real certificate instead.
# Unpacked and copied files carry extended attributes (quarantine, Finder info) that codesign refuses.
xattr -cr "$APP"
IDENTITY="${MINDWHEEL_SIGN_IDENTITY:-${KB_SIGN_IDENTITY:-}}"
NOTARY="${MINDWHEEL_NOTARY_PROFILE:-}"
if [ -n "$NOTARY" ] && [ "$RELEASE" = 1 ] && [[ "$IDENTITY" != "Developer ID Application:"* ]]; then
  echo "MINDWHEEL_NOTARY_PROFILE needs MINDWHEEL_SIGN_IDENTITY to be a \"Developer ID Application: …\" certificate." >&2
  echo "Apple notarizes only apps signed with one (Apple Development certificates can't be notarized)." >&2
  exit 1
fi
if [ -n "$IDENTITY" ]; then
  # Inside out: every Mach-O file in the bundled Python, then the app. The hardened runtime is what notarization asks
  # for; the entitlements keep the microphone and Apple events (Terminal, the lid helper's password prompt) working.
  if [ -d "$APP/Contents/Resources/python" ]; then
    find "$APP/Contents/Resources/python" -type f -print0 | while IFS= read -r -d '' f; do
      case "$(file -b "$f")" in
        *Mach-O*) codesign -s "$IDENTITY" --force --options runtime --timestamp "$f" ;;
      esac
    done
  fi
  codesign -s "$IDENTITY" --force --options runtime --timestamp --entitlements MindWheel.entitlements "$APP"
  codesign --verify --strict --verbose=1 "$APP"
else
  codesign -s - --force --deep -r='designated => identifier "dk.langkilde.kb"' "$APP"
fi
echo "Built $(pwd)/$APP ($VERSION, build $BUILD)"

# Sends `$1` to Apple's notary service with the keychain profile and waits for the answer; then staples the ticket,
# so macOS needs no network to check it.
notarize() {
  local target="$1" upload="$1"
  if [ -d "$target" ]; then
    upload="build/notarize-$(basename "$target").zip"
    rm -f "$upload"
    ditto -c -k --keepParent "$target" "$upload"
  fi
  xcrun notarytool submit "$upload" --keychain-profile "$NOTARY" --wait
  if [ "$upload" != "$target" ]; then rm -f "$upload"; fi
  xcrun stapler staple "$target"
}

# The disk image to send someone: the app, a link to Applications, and how to open it the first time. Unless it is
# notarized, macOS asks the user to allow it once.
if [ "$RELEASE" = 1 ]; then
  if [ -n "$NOTARY" ]; then notarize "$APP"; fi
  STAGE=build/dmg
  DMG="build/MindWheel-$VERSION.dmg"
  rm -rf "$STAGE" "$DMG"
  mkdir -p "$STAGE"
  cp -R "$APP" "$STAGE/"
  ln -s /Applications "$STAGE/Applications"
  if [ -n "$NOTARY" ]; then
    OPEN_STEP="2. Open MindWheel."
  else
    OPEN_STEP="2. Open MindWheel. The first time, macOS says it can't check it: open System Settings → Privacy & Security,
   scroll down and click Open Anyway next to MindWheel."
  fi
  cat > "$STAGE/Read Me First.txt" <<TXT
MindWheel $VERSION

1. Drag MindWheel to Applications.
$OPEN_STEP
3. MindWheel walks you through the rest: Claude Code, signing in, where your knowledge base lives, and your tools.

MindWheel needs macOS 14 or later.
TXT
  hdiutil create -volname "MindWheel $VERSION" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
  rm -rf "$STAGE"
  if [ -n "$IDENTITY" ]; then codesign -s "$IDENTITY" --force --timestamp "$DMG"; fi
  if [ -n "$NOTARY" ]; then
    notarize "$DMG"
    spctl -a -t open --context context:primary-signature -v "$DMG"
  fi
  # The feed entry's checksum: MindWheel checks the DMG against it before it offers to open it.
  SHA256="$(shasum -a 256 "$DMG" | cut -d' ' -f1)"
  SIZE="$(stat -f %z "$DMG")"
  cat > build/release-entry.json <<JSON
{
  "version": "$VERSION",
  "platforms": {
    "macos": {"url": "https://<where you upload it>/MindWheel-$VERSION.dmg", "sha256": "$SHA256", "size": $SIZE}
  }
}
JSON
  echo "Packed $(pwd)/$DMG"
  echo "SHA-256 $SHA256 (the feed entry is in $(pwd)/build/release-entry.json)"
fi

if [ "$INSTALL" = 1 ]; then
  DEST="$HOME/Applications/MindWheel.app"
  mkdir -p "$HOME/Applications"
  rm -rf "$DEST"
  cp -R "$APP" "$DEST"
  LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
  "$LSREGISTER" -f "$DEST" || true
  echo "Installed $DEST"
  # The app was called KB before; take the old copy away so kb:// links and Spotlight find only MindWheel.
  for OLD in "$HOME/Applications/KB.app"; do
    if [ -d "$OLD" ] && [ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$OLD/Contents/Info.plist" 2>/dev/null)" = dk.langkilde.kb ]; then
      "$LSREGISTER" -u "$OLD" || true
      rm -rf "$OLD"
      echo "Removed the old $OLD"
    fi
  done
fi
