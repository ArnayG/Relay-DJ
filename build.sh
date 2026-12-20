#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
version=0.9.0
build=38
mkdir -p Previews .build
case "${1:-}" in
    '') target=Relay.app ;;
    --checkpoint)
        target="Relay $version.app"
        if [[ -e "$target" ]]; then
            echo "Existing $target preserved. Choose a new version first." >&2
            exit 1
        fi
        mkdir -p dist ;;
    *) echo 'Usage: bash build.sh [--checkpoint]' >&2; exit 2 ;;
esac
# Build and sign a clean bundle, leaving the installed player alone.
scratch=$(mktemp -d)
trap 'if [[ -n "$scratch" && -d "$scratch" ]]; then rm -rf -- "$scratch"; fi' EXIT
app="$scratch/Relay.app"
mkdir -p "$app"/Contents/{MacOS,Resources}
bash Projector/build.sh "$app"/Contents/Resources
swift -module-cache-path "$PWD/.build" Tools/iconset.swift iPadController/Assets.xcassets/AppIcon.appiconset/Relay.png "$scratch"/Relay.iconset
iconutil --convert icns --output "$app"/Contents/Resources/Relay.icns "$scratch"/Relay.iconset
# Swift's incremental frontends must all see the same audio and video
# interfaces even if an editor saves a file during a long release build.
mkdir "$scratch/sources"
cp Native/*.swift Requests/*.swift iPadController/Shared.swift iPadController/PadWire.swift Tools/check-controls.swift Tools/check-performance.swift Tools/check-films.swift "$scratch/sources/"
swiftc -O -j 3 -module-cache-path "$PWD/.build" "$scratch"/sources/*.swift -o "$app"/Contents/MacOS/Relay
mkdir -p "$app"/Contents/Resources/Fonts
cp Fonts/*.ttf Fonts/*.txt "$app"/Contents/Resources/Fonts/
cat > "$app"/Contents/Info.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Relay</string>
<key>CFBundleIdentifier</key><string>local.relaydj.mac</string>
<key>CFBundleName</key><string>Relay</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>$build</string>
<key>CFBundleShortVersionString</key><string>$version</string>
<key>NSLocalNetworkUsageDescription</key><string>Connect an iPad controller or accept optional song requests on private Wi-Fi.</string>
<key>NSBonjourServices</key><array><string>_relay-dj._tcp</string><string>_relay-dj._udp</string></array>
<key>CFBundleIconFile</key><string>Relay</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$app"
codesign --verify --strict "$app"
if [[ "${1:-}" == --checkpoint ]]; then
    archive="dist/Relay-$version-Mac.zip"
    ditto -c -k --norsrc --noextattr --keepParent "$app" "$scratch/release.zip"
    ditto -x -k "$scratch/release.zip" "$scratch/verify"
    codesign --verify --strict "$scratch/verify/Relay.app"
    cp "$scratch/release.zip" "$archive"
    cp -RX "$app" "$target"
else
    mkdir -p "$target"
    cp -RX "$app/Contents" "$target/"
fi
if ! codesign --verify --strict "$target" 2>"$scratch/verify-target.log"; then
    # A Desktop file provider can tag the bundle root immediately after cp.
    # Accept only that metadata case. Verify every installed file against
    # the strictly verified build and verify a clean copy of the install.
    if ! grep -Fq 'resource fork, Finder information' "$scratch/verify-target.log" ||
       ! xattr -p com.apple.FinderInfo "$target" >/dev/null ||
       xattr -r "$target/Contents" | grep -E ': com.apple.(ResourceFork|FinderInfo)$' ||
       xattr -p com.apple.ResourceFork "$target" >/dev/null 2>&1; then
        cat "$scratch/verify-target.log" >&2
        exit 1
    fi
    codesign --verify "$target"
    diff -qr "$app/Contents" "$target/Contents"
    cp -RX "$target" "$scratch/Installed.app"
    codesign --verify --strict "$scratch/Installed.app"
    echo "Finder tagged the app root. Installed files and strict signature checked in a clean copy."
fi
echo "$target ready"
