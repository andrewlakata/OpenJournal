#!/bin/bash
# Builds a shareable OpenJournal.app (Release, Apple Silicon + Intel), signs it
# with the team's Developer ID, has Apple notarize it, staples the ticket, and
# zips it as build/dist/OpenJournal-<version>-<build>.zip.
#
# Signing and notarization use the Apple account signed in to Xcode
# (Settings › Accounts); no password is stored here. Testers just unzip it and
# drag OpenJournal into Applications: macOS opens it without the security prompt.
#
# It then adds the version to the website folder for Sparkle: the zip in downloads/
# and a signed entry in appcast.xml, and points the Download button and the Beta
# pill's version at it. Commit and push the website to release it.
# Signing uses the "OpenJournal" Sparkle key in the login keychain.
#
# Raise the Mac target's CURRENT_PROJECT_VERSION (the build number) before each
# release: Sparkle compares it to decide which version is newer.
#
# Usage: Scripts/package.sh        (SITE=/path/to/website to use another folder)
set -euo pipefail
cd "$(dirname "$0")/.."

ARCHIVE=build/OpenJournal.xcarchive
NOTARIZED=build/notarized
DIST=build/dist
SITE=${SITE:-"$HOME/Documents/GitHub/www-open-journal"}
SITE_URL=https://www.open-journal.app
mkdir -p build

[ -f "$SITE/index.html" ] || { echo "Website folder not found: $SITE"; exit 1; }

echo "› Archiving (Release, universal)…"
xcodebuild archive \
  -project OpenJournal.xcodeproj \
  -scheme OpenJournal \
  -configuration Release \
  -destination 'generic/platform=macOS' \
  -archivePath "$ARCHIVE" \
  -allowProvisioningUpdates \
  > build/package-log.txt 2>&1 || { echo "Archive failed — see build/package-log.txt"; tail -20 build/package-log.txt; exit 1; }

BUILD=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$ARCHIVE/Products/Applications/OpenJournal.app/Contents/Info.plist")
if grep -qs "<sparkle:version>$BUILD</sparkle:version>" "$SITE/appcast.xml"; then
  echo "Build $BUILD is already in the update feed. Raise the build number first."; exit 1
fi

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
# Leave extended attributes out: ditto would store them as "._" files, which unzip
# tools other than macOS's own leave inside the app. That breaks its signature, and
# macOS then refuses to open it. The signature and stapled ticket are ordinary files.
ditto -c -k --norsrc --noextattr --noqtn --keepParent "$APP" "$ZIP"

# Check the app still passes when unpacked with plain unzip.
UNZIPPED=$(mktemp -d)
unzip -q "$ZIP" -d "$UNZIPPED"
codesign --verify --deep --strict "$UNZIPPED/OpenJournal.app" \
  && spctl --assess --type execute "$UNZIPPED/OpenJournal.app" \
  || { echo "The app in the zip doesn't pass Gatekeeper after unzip."; exit 1; }
echo "  zip: passes Gatekeeper after unzip"
rm -rf "$UNZIPPED"

echo "› Adding it to the update feed…"
SPARKLE=$(find ~/Library/Developer/Xcode/DerivedData/OpenJournal-*/SourcePackages build/DD/SourcePackages \
  -path '*Sparkle/bin/generate_appcast' 2>/dev/null | head -1)
[ -n "$SPARKLE" ] || { echo "Sparkle's generate_appcast wasn't found; build the app in Xcode once."; exit 1; }
mkdir -p "$SITE/downloads"
cp "$ZIP" "$SITE/downloads/"
"$SPARKLE" --account OpenJournal --maximum-deltas 0 --link "$SITE_URL" \
  --download-url-prefix "$SITE_URL/downloads/" -o "$SITE/appcast.xml" "$SITE/downloads"
grep -q "<sparkle:version>$BUILD</sparkle:version>" "$SITE/appcast.xml" && grep -q "sparkle:edSignature" "$SITE/appcast.xml" \
  || { echo "The update feed doesn't list a signed build $BUILD."; exit 1; }

# Point the site's "Download for Mac" button at this version.
sed -i '' "s|/downloads/OpenJournal-[^\"]*\.zip|/downloads/$(basename "$ZIP")|" "$SITE/index.html"
grep -q "/downloads/$(basename "$ZIP")" "$SITE/index.html" || echo "  Note: no download link found in index.html to update."

# Show this version in the site's Beta pill (the element marked data-app-version).
# Once the pill is removed at launch there is nothing to update, and this says so.
sed -i '' "s|\(data-app-version[^>]*>\)v[^<]*<|\1v$VERSION<|" "$SITE/index.html"
grep -q "data-app-version" "$SITE/index.html" || echo "  Note: no version label in index.html to update (the Beta pill is gone)."

# Refresh the site's structured data (version and download) from the new appcast.xml.
if [ -f "$SITE/scripts/structured-data.py" ]; then
  python3 "$SITE/scripts/structured-data.py" | sed 's/^/  /'
fi

echo "› Done: $ZIP ($(du -h "$ZIP" | cut -f1))"
echo "  To release it, commit and push the website: $SITE"
