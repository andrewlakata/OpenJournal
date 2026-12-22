#!/bin/bash
# Builds a shareable OpenJournal.app (Release, Apple Silicon + Intel), signs it
# with the team's Developer ID, has Apple notarize it, staples the ticket, and
# zips it as build/dist/OpenJournal-<version>-<build>.zip.
#
# Signing and notarization use the Apple account signed in to Xcode
# (Settings › Accounts); no password is stored here. Testers just unzip it and
# drag OpenJournal into Applications: macOS opens it without the security prompt.
#
# Raise CURRENT_PROJECT_VERSION (the build number) before each release.
#
# Usage: Scripts/package.sh
set -euo pipefail
cd "$(dirname "$0")/.."

ARCHIVE=build/OpenJournal.xcarchive
NOTARIZED=build/notarized
DIST=build/dist
mkdir -p build

echo "› Archiving (Release, universal)…"
xcodebuild archive \
  -project OpenJournal.xcodeproj \
  -scheme OpenJournal \
  -configuration Release \
  -destination 'generic/platform=macOS' \
  -archivePath "$ARCHIVE" \
  -allowProvisioningUpdates \
  > build/package-log.txt 2>&1 || { echo "Archive failed — see build/package-log.txt"; tail -20 build/package-log.txt; exit 1; }

echo "› Signing with Developer ID and uploading to Apple for notarization…"
rm -rf build/export
xcodebuild -exportArchive \
  -archivePath "$ARCHIVE" \
  -exportOptionsPlist Scripts/ExportOptions-DeveloperID.plist \
  -exportPath build/export \
  -allowProvisioningUpdates \
  >> build/package-log.txt 2>&1 || { echo "Upload failed — see build/package-log.txt"; tail -20 build/package-log.txt; exit 1; }

echo "› Waiting for Apple to notarize it (usually a few minutes)…"
for _ in $(seq 1 60); do
  rm -rf "$NOTARIZED"
  if xcodebuild -exportNotarizedApp -archivePath "$ARCHIVE" -exportPath "$NOTARIZED" >> build/package-log.txt 2>&1; then
    break
  fi
  if tail -5 build/package-log.txt | grep -qi "invalid\|rejected"; then
    echo "Apple rejected it — see build/package-log.txt"; exit 1
  fi
  sleep 30
done
APP="$NOTARIZED/OpenJournal.app"
[ -d "$APP" ] || { echo "Notarization didn't finish in 30 minutes; run this again later."; exit 1; }

PLIST="$APP/Contents/Info.plist"
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$PLIST")
BUILD=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$PLIST")

echo "› Checking…"
echo "  architectures: $(lipo -archs "$APP/Contents/MacOS/OpenJournal")"
codesign --verify --deep --strict "$APP" && echo "  signature: valid"
xcrun stapler validate "$APP" > /dev/null && echo "  notarization ticket: stapled"
spctl --assess --type execute "$APP" && echo "  Gatekeeper: accepted ($(spctl -a -vv "$APP" 2>&1 | grep source= | sed 's/.*source=//'))"

mkdir -p "$DIST"
ZIP="$DIST/OpenJournal-$VERSION-$BUILD.zip"
rm -f "$ZIP"
# ditto keeps the app bundle's metadata, signature and stapled ticket intact.
ditto -c -k --keepParent "$APP" "$ZIP"

echo "› Done: $ZIP ($(du -h "$ZIP" | cut -f1))"
