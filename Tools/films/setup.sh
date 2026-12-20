#!/bin/bash
# Minimal local file matching, camera measurements and lighting. No model weights.
set -euo pipefail
cd "$(dirname "$0")/../.."
umask 077
mkdir -p .build/films
for tool in python3.12 ffmpeg ffprobe swiftc; do
    if ! command -v "$tool" >/dev/null; then echo "Missing $tool" >&2; exit 1; fi
done
if [[ ! -x .build/form/bin/python ]]; then
    if [[ -e .build/form ]]; then
        echo "Preserve the incomplete .build/form directory and retry in a clean checkout." >&2
        exit 1
    fi
    python3.12 -IB -m venv "$PWD/.build/form"
fi
py=.build/form/bin/python
"$py" -IB - <<'PY'
import importlib.metadata, sys
from pathlib import Path
if sys.version_info[:2] != (3,12) or sys.prefix == sys.base_prefix or Path(sys.prefix).resolve() != Path(".build/form").resolve():
    sys.exit("Expected a local .build/form Python 3.12 environment.")
for name, version in [("numpy", "2.3.5"), ("scipy", "1.18.1")]:
    try:
        installed=importlib.metadata.version(name)
    except importlib.metadata.PackageNotFoundError:
        continue
    if installed!=version:
        sys.exit(f"Found {name} {installed} in .build/form, expected {version}. Preserve this environment and try a clean checkout.")
PY
"$py" -IB -m pip --isolated --disable-pip-version-check --require-virtualenv --no-cache-dir install --only-binary=:all: numpy==2.3.5 scipy==1.18.1
"$py" -IB -m pip --isolated --disable-pip-version-check --require-virtualenv check
swiftc -O -module-cache-path "$PWD/.build" Tools/films/exposures.swift -o .build/films/exposures
"$py" -B Tools/films/test_films.py
echo "Video preparation is ready. In Relay, right-click an imported recording and choose Attach music video…"
