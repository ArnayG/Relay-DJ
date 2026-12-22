#!/bin/bash
# Independent headless regression, no audio engine or app launch.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
sources=()
for file in Native/*.swift; do
    if [[ "$file" != "Native/main.swift" ]]; then sources+=("$file"); fi
done
swiftc -O -j 2 -parse-as-library -module-cache-path .build \
    "${sources[@]}" Requests/*.swift iPadController/Shared.swift iPadController/PadWire.swift \
    Tools/check-controls.swift Tools/check-performance.swift Tools/check-films.swift Tools/check-envelopes.swift \
    -o .build/check-envelopes
.build/check-envelopes "$@"
