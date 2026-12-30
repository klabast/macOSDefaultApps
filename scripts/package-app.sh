#!/bin/bash
# Assembles build/macOSDefaultApps.app from the swiftpm release build.
# Usage: scripts/package-app.sh [version]   (default: Version.current)
# Set SIGN_IDENTITY to a Developer ID to produce a notarizable build;
# unset means ad-hoc, which is fine locally but the notary service rejects it.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:-$(sed -n 's/.*current = "\(.*\)".*/\1/p' Sources/DefaultAppsCore/Version.swift)}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
ARCHS=(--arch arm64 --arch x86_64)
MIN_OS=15.0
SDK="$(xcrun --sdk macosx --show-sdk-version)"
# swiftpm in xcode 27 stamps the deployment target as the sdk version, which
# makes macos run the app in its pre-26 compatibility look
STAMP=(-Xlinker -platform_version -Xlinker macos -Xlinker "$MIN_OS" -Xlinker "$SDK")

swift build -c release "${ARCHS[@]}" --product macOSDefaultApps "${STAMP[@]}"
swift build -c release "${ARCHS[@]}" --product mda "${STAMP[@]}"
BIN="$(swift build -c release "${ARCHS[@]}" "${STAMP[@]}" --show-bin-path)"

if vtool -show-build "$BIN/macOSDefaultApps" | awk -v want="$SDK" '$1 == "sdk" && $2 != want { bad = 1 } END { exit !bad }'; then
	echo "error: binary is not stamped with sdk $SDK" >&2
	exit 1
fi

APP="build/macOSDefaultApps.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp "$BIN/macOSDefaultApps" "$APP/Contents/MacOS/"
# mda rides along: inside Contents/MacOS its Bundle.main is the .app, so it
# finds the catalog in Contents/Resources. the cask symlinks it onto the PATH.
cp "$BIN/mda" "$APP/Contents/MacOS/"
# every swiftpm resource bundle (core catalog, app localizations, …)
cp -R "$BIN"/*.bundle "$APP/Contents/Resources/"
cp assets/AppIcon.icns "$APP/Contents/Resources/"

# macos builds its per-app language picker from the main bundle, not from
# the swiftpm resource bundle where the .lproj actually live
LOCALIZATIONS=""
for lproj in Sources/MacOSDefaultAppsApp/Resources/*.lproj; do
	LOCALIZATIONS+=$'\t\t<string>'"$(basename "$lproj" .lproj)"$'</string>\n'
done

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleExecutable</key><string>macOSDefaultApps</string>
	<key>CFBundleIdentifier</key><string>dev.klabast.macOSDefaultApps</string>
	<key>CFBundleName</key><string>macOSDefaultApps</string>
	<key>CFBundleDisplayName</key><string>Default Apps</string>
	<key>CFBundlePackageType</key><string>APPL</string>
	<key>CFBundleShortVersionString</key><string>${VERSION}</string>
	<key>CFBundleVersion</key><string>${VERSION}</string>
	<key>CFBundleIconFile</key><string>AppIcon</string>
	<key>LSMinimumSystemVersion</key><string>${MIN_OS}</string>
	<key>NSHighResolutionCapable</key><true/>
	<key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
	<key>CFBundleDevelopmentRegion</key><string>en</string>
	<key>CFBundleLocalizations</key>
	<array>
${LOCALIZATIONS}	</array>
</dict>
</plist>
PLIST

sign_opts=(--force --sign "$SIGN_IDENTITY")
if [ "$SIGN_IDENTITY" != "-" ]; then
	sign_opts+=(--options runtime --timestamp)
fi

# nested bundles before the outer one; --deep signs nested code wrong
for bundle in "$APP/Contents/Resources"/*.bundle; do
	codesign "${sign_opts[@]}" "$bundle"
done
codesign "${sign_opts[@]}" "$APP/Contents/MacOS/mda"
codesign "${sign_opts[@]}" "$APP"

codesign --verify --strict --verbose=2 "$APP"
echo "built $APP (identity: $SIGN_IDENTITY)"
