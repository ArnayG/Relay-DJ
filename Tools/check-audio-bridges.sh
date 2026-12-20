#!/bin/bash
# No playback. --filter requires the built-in Core Audio EQ for a synthetic
# click check. --local uses two prepared masters, --sweep adds drum bridges,
# --grooves checks Bass Swap, Loop Swap and Pitch Play on local pairs.
# --bass-gaps compares the two double breakdowns against pinned cues.
# --desks adds six live filter and fader gestures to the groove checks.
# --check --isolated --saved also round-trips a legacy set in .build/show-tests.
# --export keeps three private rehearsal WAVs under .build.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
# Compile one coherent snapshot while other work on the app continues.
snapshot=$(mktemp -d "$PWD/.build/audio-check.XXXXXXXX")
trap 'rm -rf "$snapshot"' EXIT
sources=()
for file in Native/*.swift; do
    if [[ "$file" != "Native/main.swift" ]]; then sources+=("$file"); fi
done
cp "${sources[@]}" Requests/*.swift iPadController/Shared.swift iPadController/PadWire.swift \
    Tools/check-audio-bridges.swift "$snapshot/"
swiftc -O -j 2 -parse-as-library -module-cache-path .build \
    "$snapshot"/*.swift -o .build/check-audio-bridges
.build/check-audio-bridges "$@"
