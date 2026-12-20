#!/bin/bash
set -eu
cd "$(dirname "$0")/../.."
sources=()
for file in Native/*.swift; do
    if [[ "$file" != "Native/main.swift" ]]; then sources+=("$file"); fi
done
swiftc -j 6 -O -module-cache-path .build "${sources[@]}" Requests/*.swift iPadController/Shared.swift iPadController/PadWire.swift Tools/phase/main.swift -o .build/phaseRunner
.build/phaseRunner
