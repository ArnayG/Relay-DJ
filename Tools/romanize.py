#!/usr/bin/env python3
"""Prepare the local projector reading table. No network or model inference.

  .build/stems/bin/python Tools/romanize.py
  .build/stems/bin/python Tools/romanize.py --verify

Rerun after importing changed words or time-synced lines. Matching is by
canonical spelling, never line number, time, transcript position or track.
"""
from __future__ import annotations

import argparse
from collections import Counter
import contextlib
import fcntl
import hashlib
import io
import json
import os
from pathlib import Path
import sys
import tempfile
import time
import unicodedata as ud

if __package__:
    from . import check_lyrics_quality as quality, romanize_phonetics as phon, romanize_lexicons as lex
    from . import romanize_urdu as urdu
else:
    import check_lyrics_quality as quality
    import romanize_phonetics as phon
    import romanize_lexicons as lex
    import romanize_urdu as urdu

VERSION = 1
ROOT = Path(__file__).resolve().parents[1]/".build"
CACHE = "roman-lyrics.json"


def wait_for_booth(root):
    """Stay out of live playback, including when preparation resumes mid-set."""
    while True:
        if (root/"phonetics/.pause").exists():
            raise InterruptedError("Paused by DJ")
        try:
            if time.time()-(root/"on-air").stat().st_mtime>5:
                return
        except FileNotFoundError:
            return
        time.sleep(.5)


def vocabulary(root, files=None):
    """Walk all local choices once, including sidecars and speech overrides.

    A display entry can only match the identical original text. This never
    approves a transcript or influences the Swift source-selection logic.
    """
    imported = quality.read(root/"speech"/"virtualdj.json", {}) or {}
    if not isinstance(imported, dict):
        imported = {}
    imported = {quality.canonical(k): v for k, v in imported.items()}
    if files is None:
        files = quality.recordings(root)
    words = Counter()
    affected = 0
    for path in files:
        wait_for_booth(root)
        try:
            meta = path.stat()
        except OSError:
            continue
        touched = False

        def add(seq):
            nonlocal touched
            if not isinstance(seq, list):
                return
            for entry in seq:
                if isinstance(entry, dict) and isinstance(entry.get("word"), str):
                    for _, _, key in phon.runs(entry["word"]):
                        words[key] += 1
                        touched = True

        sidecar = path.with_suffix(".lrc")
        if sidecar.is_file():
            for _, _, key in phon.runs(sidecar.read_text(encoding="utf-8-sig", errors="replace")):
                words[key] += 1
                touched = True
        item = imported.get(quality.canonical(path))
        if (isinstance(item, dict) and isinstance(item.get("modified"), (float, int))
                and quality.same(item["modified"], meta.st_mtime)):
            add(item.get("words", []))
        for kind in ("words", "vocals"):
            src = root/"speech"/kind/(path.name+".json")
            if quality.mtime(src) >= meta.st_mtime:
                add(quality.read(src, []) or [])
        refined = quality.read(root/"refined-lyrics"/(quality.digest(path)+".json"), {}) or {}
        if isinstance(refined, dict) and refined.get("approved") is True:
            add(refined.get("words", []))
        else:
            key=quality.digest(path)
            partial=quality.read(root/"stage-passages"/(key+".json"), {}) or {}
            if (isinstance(partial,dict) and partial.get("reason")=="stage-passages"
                    and partial.get("key")==key and partial.get("size")==meta.st_size
                    and isinstance(partial.get("modified"),(int,float))
                    and quality.same(partial["modified"],meta.st_mtime)):
                add(partial.get("words",[]))
        affected += int(touched)
    return words, {"recordings": len(files), "withScriptInAnyRawSource": affected}


def digest(value):
    blob = json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=False)
    return hashlib.sha256(blob.encode("utf-8")).hexdigest()


def model_id(dictionaries):
    # A spelling-rule change, dictionary update or new local universal package
    # must regenerate the forms even if no new recordings have arrived.
    signature = [VERSION, ud.unidata_version, sorted((lang, lex.PARTS[lang][-1]) for lang in dictionaries)]
    for file in (Path(__file__), Path(phon.__file__), Path(urdu.__file__)):
        signature.append(hashlib.sha256(file.read_bytes()).hexdigest())
    packages = ROOT/"phonetics/python"
    signature.extend(sorted(d.name for d in packages.glob("uroman-*.dist-info")))
    return digest(signature)


def read_cache(path, model):
    data = quality.read(path, {}) or {}
    if (not isinstance(data, dict) or data.get("version") != VERSION or data.get("model") != model
            or not isinstance(data.get("forms"), dict) or digest(data["forms"]) != data.get("checksum")):
        return None
    return {k:v for k,v in data["forms"].items()
            if isinstance(v, str) and phon.ASCII_FORM.fullmatch(v) and any(c.isalnum() for c in v)}


def store(path, data):
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent, mode="w", encoding="utf-8", delete=False) as f:
        try:
            json.dump(data, f, ensure_ascii=False, sort_keys=True, separators=(",", ":"))
            f.flush()
            if f.tell() >= 8_000_000:
                raise ValueError("Reading table exceeds native bounds")
            os.fsync(f.fileno())
        except BaseException:
            Path(f.name).unlink(missing_ok=True)
            raise
    try:
        os.replace(f.name, path)
    finally:
        Path(f.name).unlink(missing_ok=True)


def prepare(root, *, verify=False, rebuild=False, tracks=None):
    wait_for_booth(root)
    path = root/CACHE
    dictionaries = lex.local(root)
    model = model_id(dictionaries)
    cached = read_cache(path, model)
    previous = cached or {}
    # A one-deck refresh cannot remove other recordings' spellings. Rebuild
    # the whole vocabulary when the pronunciation rules or dictionaries change.
    partial = bool(tracks) and cached is not None and not rebuild
    files = list(dict.fromkeys(p.resolve() for p in tracks)) if tracks else None
    if files and not partial:
        files = list(dict.fromkeys([*quality.recordings(root), *files]))
    required, summary = vocabulary(root, files)
    forms = {} if rebuild else (previous.copy() if partial else
                                {k: previous[k] for k in required if k in previous})
    missing = sorted(set(required).difference(forms))
    engines = Counter()
    if missing and not verify:
        wait_for_booth(root)
        keys = {(lang, phon.lookup_key(lang, word)) for run in missing for lang, word in phon.segments(run)}
        lexicon = phon.lexicon(dictionaries.values(), {word for _, word in keys})
        unseen = {key for lang, key in keys if lang == "ARABIC" and key not in lexicon and key not in phon.USUAL}
        restored = urdu.restore(dictionaries["ur"], unseen) if unseen and "ur" in dictionaries else {}
        # Third-party diagnostics may quote an input. Keep console output aggregate-only.
        with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            for index, run in enumerate(missing):
                if index % 64 == 0:
                    wait_for_booth(root)
                result, method = phon.convert(run, lexicon, restored)
                if result and phon.ASCII_FORM.fullmatch(result):
                    forms[run] = result
                engines[method] += 1
    if not verify and (cached is None or previous != forms):
        wait_for_booth(root)
        data = {"version":VERSION, "model":model, "checksum":digest(forms), "forms":forms}
        if dictionaries:
            data["dictionaryAttribution"] = lex.CREDIT
        store(path, data)
    pending = set(required).difference(forms)
    summary.update({"uniqueRuns":len(required), "prepared":len(required)-len(pending),
                    "unprepared":len(pending), "reused":len(required)-len(missing),
                    "newFormsBySource":dict(engines), "dictionaries":sorted(dictionaries),
                    "unpreparedScripts":dict(Counter(phon.script(k[0]) for k in pending))})
    return summary


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("tracks", type=Path, nargs="*",
                        help="Refresh selected recordings while preserving the rest of the table")
    parser.add_argument("--root", type=Path, default=ROOT)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--verify", action="store_true", help="Audit only, with no writes or transliteration")
    mode.add_argument("--rebuild", action="store_true", help="Recalculate all spellings")
    args = parser.parse_args()
    try:
        if args.verify:
            summary = prepare(args.root, verify=True, tracks=args.tracks)
        else:
            args.root.mkdir(parents=True, exist_ok=True)
            with (args.root/".roman-lyrics").open("a") as lock:
                fcntl.flock(lock, fcntl.LOCK_EX)
                summary = prepare(args.root, rebuild=args.rebuild, tracks=args.tracks)
    except (InterruptedError, KeyboardInterrupt):
        return 130
    print(json.dumps(summary, sort_keys=True))
    return int(bool(summary["unprepared"]))


if __name__ == "__main__":
    sys.exit(main())
