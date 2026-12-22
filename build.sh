#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
version=0.9.1
build=39
jobs="${RELAY_BUILD_JOBS:-1}"
case "$jobs" in
    [1-8]) ;;
    *) echo "RELAY_BUILD_JOBS must be 1 to 8" >&2; exit 2 ;;
esac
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
# The Desktop file provider can attach Finder metadata to a new .app
# before signing. Assemble the bundle in the system temporary directory.
scratch=$(mktemp -d)
work=""
cleanup_relay_build() {
    if [[ -n "$work" && -d "$work" ]]; then rm -rf -- "$work"; fi
    if [[ -n "$scratch" && -d "$scratch" ]]; then rm -rf -- "$scratch"; fi
}
trap cleanup_relay_build EXIT
app="$scratch/Relay.app"
mkdir -p "$app"/Contents/{MacOS,Resources}
bash Projector/build.sh "$app"/Contents/Resources
if [[ -n "${RELAY_ICON_FILE:-}" ]]; then
    # Reuse the unchanged icon from a previous signed local checkpoint.
    cp -X "$RELAY_ICON_FILE" "$app"/Contents/Resources/Relay.icns
else
    swift -module-cache-path "$PWD/.build" Tools/iconset.swift iPadController/Assets.xcassets/AppIcon.appiconset/Relay.png "$scratch"/Relay.iconset
    iconutil --convert icns --output "$app"/Contents/Resources/Relay.icns "$scratch"/Relay.iconset
fi
# Take a source snapshot. Keep the linker's input files in one explicitly
# owned directory, including for projects on the Desktop with spaces in
# their paths. Compiler workers never share or replace the installed app.
work=$(mktemp -d .build/relay-objects.XXXXXXXX)
mkdir "$work/sources" "$work/objects"
cp Native/*.swift Requests/*.swift iPadController/Shared.swift iPadController/PadWire.swift Tools/check-controls.swift Tools/check-performance.swift Tools/check-films.swift "$work/sources/"
sources=("$work"/sources/*.swift)
node - "$work" "${sources[@]}" <<'MAP'
const fs = require("node:fs");
const path = require("node:path");
const [work, ...files] = process.argv.slice(2);
const directory = path.join(work, "objects");
const map = {"": {"swift-dependencies": path.join(directory, "module.priors")}};
for (const file of files) {
    const stem = path.join(directory, path.basename(file, ".swift"));
    map[file] = {object: stem + ".o", "swift-dependencies": stem + ".swiftdeps"};
}
fs.writeFileSync(path.join(work, "outputs.json"), JSON.stringify(map));
MAP
swiftc -O -j "$jobs" -incremental -enable-batch-mode -driver-batch-count 12 \
    -output-file-map "$work/outputs.json" -module-name Relay -module-cache-path .build \
    "${sources[@]}" -o "$work/Relay"
cp -X "$work/Relay" "$app/Contents/MacOS/Relay"
mkdir -p "$app"/Contents/Resources/Fonts
cp -X Fonts/*.ttf Fonts/*.txt "$app"/Contents/Resources/Fonts/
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
"$app"/Contents/MacOS/Relay --check-planning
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
