#!/usr/bin/env python3
"""Optional one-time install of small, checksum-pinned pronunciation dictionaries.

Google Research Dakshina v1.0, Roark et al., 2020, CC BY-SA 4.0.
https://github.com/google-research-datasets/dakshina
https://aclanthology.org/2020.lrec-1.294.pdf
https://creativecommons.org/licenses/by-sa/4.0/

Only public dictionary byte ranges are requested. The installer never opens
a song, lyric, personal directory or account. Tools/romanize.py is offline.
"""
from __future__ import annotations
import argparse
import hashlib
import os
from pathlib import Path
import tempfile
import urllib.request

ROOT = Path(__file__).resolve().parents[1]/".build"
URL = "https://storage.googleapis.com/gresearch/dakshina/dakshina_dataset_v1.0.tar"
CREDIT = ("Attested spellings adapted from the Dakshina dataset v1.0, Roark et al. (2020), "
          "https://github.com/google-research-datasets/dakshina (CC BY-SA 4.0, "
          "https://creativecommons.org/licenses/by-sa/4.0/). Selected dictionary "
          "readings and normalized forms are available under the same license.")
# Uncompressed TSV members of the upstream tar, not executable packages.
PARTS = {
    "hi": (322385408, 1326377, "4b3f872d3363a91f949dfb640acab6a968ed7d2d65829a22af662c3e99ef7803"),
    "pa": (1108958720, 1943622, "5f169b8a0c4823d4efc45d60afc63c9943418e1ba03dba60e904353ab920e104"),
    "ta": (1319252480, 2771596, "085760e523562b46103b16cfb60a0fd2c5c703bc93e57d9ed2e949e428d172b1"),
    "ur": (1831772672, 2185405, "41f4f4109e60813f578a70a75b19189acb907e800a862401b7205f6f4a51e7f2"),
}


def filename(root, lang):
    return root/"roman-lexicons"/f"{lang}.translit.sampled.train.tsv"


def verified(data, lang):
    _, length, digest = PARTS[lang]
    return len(data) == length and hashlib.sha256(data).hexdigest() == digest


def local(root):
    tables = {}
    for lang in PARTS:
        path = filename(root, lang)
        if path.is_file():
            if not verified(path.read_bytes(), lang):
                raise ValueError("Dictionary checksum failed. Reinstall with Tools/romanize_lexicons.py")
            tables[lang] = path
    return tables


def install(root, lang):
    start, count, _ = PARTS[lang]
    end = start+count-1
    dest = filename(root, lang)
    if dest.is_file() and verified(dest.read_bytes(), lang):
        return
    request = urllib.request.Request(URL, headers={"Range": f"bytes={start}-{end}",
                                                  "Accept-Encoding": "identity"})
    with urllib.request.urlopen(request, timeout=40) as response:
        if response.status != 206 or response.headers.get("Content-Range") != f"bytes {start}-{end}/2008340480":
            raise ValueError("Expected a dictionary byte range. No archive was installed.")
        data = response.read(count+1)
    if not verified(data, lang):
        raise ValueError("Dictionary checksum failed. No archive was installed.")
    dest.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=dest.parent, delete=False) as new:
        new.write(data)
    try:
        os.replace(new.name, dest)
    finally:
        Path(new.name).unlink(missing_ok=True)
    (dest.parent/"ATTRIBUTION.txt").write_text(CREDIT+"\n", encoding="utf-8")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=ROOT)
    parser.add_argument("--languages", nargs="+", choices=sorted(PARTS), default=sorted(PARTS))
    args = parser.parse_args()
    print(CREDIT)
    for lang in args.languages:
        install(args.root, lang)
        print(f"{lang} dictionary verified")
