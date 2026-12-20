#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
python3.12 -m venv .build/stems
.build/stems/bin/pip install torch==2.7.1 torchaudio==2.7.1 demucs==4.1.0 soundfile
mkdir -p .build/stems/hub/checkpoints
cd .build/stems/hub/checkpoints
curl -L --fail -o model.part https://dl.fbaipublicfiles.com/demucs/hybrid_transformer/955717e8-8726e21a.th
shasum -a 256 model.part | grep '^8726e21a'
mv model.part 955717e8-8726e21a.th
