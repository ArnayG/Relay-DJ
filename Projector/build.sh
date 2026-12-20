#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
if ! test -x Projector/node_modules/.bin/esbuild ; then
    npm ci --prefix Projector --no-audit --no-fund --ignore-scripts --cache "$PWD/.build/npm"
fi
npm run build --prefix Projector
dir="${1:?App resource directory required}/Projector"
mkdir -p "$dir"
cp Projector/index.html Projector/cues.json Projector/dakiti.metal Projector/dakiti-exposure.metal Projector/tunak.metal Projector/holi.metal Projector/negative.metal Projector/diode.metal .build/projector/show.js "$dir/"
cp Projector/node_modules/three/LICENSE "$dir/THREE-LICENSE.txt"
