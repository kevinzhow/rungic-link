#!/usr/bin/env bash
# Build "Rungic Link.app" on a Mac (arm64 or x86_64, natively).
#
#   RUNGIC_RDP_NATIVE=<RemoteSurface checkout>/native/bridge/build \
#   [DEVELOPER_ID='Developer ID Application: … (TEAM)'] tool/build-macos.sh [--debug]
#   RUNGIC_RDP_NATIVE=… tool/build-macos.sh archive <build number> <output folder>
#
# RUNGIC_RDP_NATIVE is the output of RemoteSurface's native/build-macos.sh at the RemoteSurface
# commit pubspec.yaml names (librdpbridge.dylib and runtime-libraries.txt); the
# Xcode phase macos/embed-rdp-engine.sh copies it into Contents/Frameworks. Without it the app
# still builds and only the remote desktop and Android's screen (with its clipboard sync and files)
# are missing.
#
# Xcode signs ad hoc. With DEVELOPER_ID the app is re-signed with that identity and the hardened
# runtime, nested code first; that needs an unlocked keychain (a GUI session, not plain SSH).
# Prints the app's path last.
#
# `archive` makes the App Store build: a signed archive with the given build number, as
# com.kevinzhow.rungiclink (the app's record on App Store Connect, shared with the iPhone app) and
# with the iPhone app's team, automatic signing, then exports an App Store Connect package (.pkg)
# next to it. That needs an unlocked keychain and Xcode's account (a GUI session, not plain SSH).
# It never uploads. Prints the package's path last.
set -euo pipefail
cd "$(dirname "$0")/.."
flutter=${FLUTTER:-flutter}

if [[ "${1:-}" == archive ]]; then
    number=${2:?the build number, e.g. 3}
    out=${3:?where the archive and the exported package go}
    mkdir -p "$out"
    out=$(cd "$out" && pwd)
    store_id=com.kevinzhow.rungiclink
    team=$(sed -n 's/.*DEVELOPMENT_TEAM = \([A-Z0-9]*\);.*/\1/p' ios/Runner.xcodeproj/project.pbxproj | head -1)
    "$flutter" pub get
    "$flutter" build macos --release --config-only "--build-number=$number"
    rm -rf "$out/Runner.xcarchive" "$out/export"
    xcodebuild archive -workspace macos/Runner.xcworkspace -scheme Runner -configuration Release \
        -destination 'generic/platform=macOS' -archivePath "$out/Runner.xcarchive" -allowProvisioningUpdates \
        DEVELOPMENT_TEAM="$team" CODE_SIGN_STYLE=Automatic CODE_SIGN_IDENTITY="Apple Development" \
        RUNGIC_LINK_BUNDLE_ID="$store_id" > "$out/archive.log" 2>&1 \
        || { grep -nE 'error:|\*\* ARCHIVE' "$out/archive.log" | tail -30 >&2; exit 1; }
    app="$out/Runner.xcarchive/Products/Applications/Rungic Link.app"
    # The engine is in the app when it was asked for (as tool/build-ios.sh checks).
    if [[ -n "${RUNGIC_RDP_NATIVE:-}" ]]; then
        while IFS= read -r library; do
            [[ -s "$app/Contents/Frameworks/$library" ]] || { echo "$library is missing from $app" >&2; exit 1; }
        done < "$RUNGIC_RDP_NATIVE/runtime-libraries.txt"
    fi
    built=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$app/Contents/Info.plist")
    [[ "$built" == "$number" ]] || { echo "the archive has build $built, not $number" >&2; exit 1; }
    id=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")
    [[ "$id" == "$store_id" ]] || { echo "the archive is $id, not $store_id" >&2; exit 1; }
    cat > "$out/export-options.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>method</key><string>app-store-connect</string>
	<key>destination</key><string>export</string>
	<key>signingStyle</key><string>automatic</string>
	<key>teamID</key><string>$team</string>
	<key>manageAppVersionAndBuildNumber</key><false/>
	<key>uploadSymbols</key><true/>
</dict>
</plist>
PLIST
    xcodebuild -exportArchive -archivePath "$out/Runner.xcarchive" -exportOptionsPlist "$out/export-options.plist" \
        -exportPath "$out/export" -allowProvisioningUpdates > "$out/export.log" 2>&1 \
        || { tail -30 "$out/export.log" >&2; exit 1; }
    ls -d "$out/export/"*.pkg
    exit 0
fi

mode=release configuration=Release entitlements=macos/Runner/Release.entitlements
if [[ "${1:-}" == --debug ]]; then
    mode=debug configuration=Debug entitlements=macos/Runner/DebugProfile.entitlements
fi
"$flutter" pub get
"$flutter" build macos "--$mode"
app="$PWD/build/macos/Build/Products/$configuration/Rungic Link.app"
if [[ -n "${DEVELOPER_ID:-}" ]]; then
    find "$app/Contents" -depth \( -name '*.dylib' -o -name '*.framework' -o -name '*.bundle' \) -print0 |
        while IFS= read -r -d '' item; do
            codesign --force --timestamp --options runtime --sign "$DEVELOPER_ID" "$item"
        done
    codesign --force --timestamp --options runtime --entitlements "$entitlements" --sign "$DEVELOPER_ID" "$app"
    codesign --verify --deep --strict "$app"
fi
echo "$app"
