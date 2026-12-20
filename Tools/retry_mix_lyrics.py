"""Try one independent mix transcript when the vocal clock is inconclusive.

Only a verified, current recording with a rejected timing pass is eligible.
Keep existing transcripts, artist subtitles, and accepted alignments intact.
Use the same alignment and approval checks again without changing thresholds.
"""
import argparse
import collections
import fcntl
import json
from pathlib import Path
import subprocess
import unicodedata

from refine_lyrics import ROOT, digest, file_inputs, read_json, refine_library, validate

RETRY = {"lost-vocal-coverage", "weak-alignment", "weak-word-timing", "sparse-phrase-evidence"}


def eligible(track, imported, root=ROOT):
    target = root/"refined-lyrics"/(digest(track)+".json")
    if (not target.is_file() or track.with_suffix(".lrc").is_file()
            or unicodedata.normalize("NFC", str(track)) in imported):
        return False
    try:
        result = read_json(target)
        if result.get("approved") is not False or result.get("reason") not in RETRY:
            return False
        candidate, stamp, sources = file_inputs(root, track)
        if (not sources["vocalModified"].is_file() or sources["mixModified"].exists()
                or not sources["stemModified"].is_file()):
            return False
        validate(result, stamp, candidate)
        return True
    except (ValueError, TypeError, OSError, KeyError, IndexError):
        return False


def run(tracks, dry_run=False, cpu=False):
    from align_words import align_library
    from transcribe import OUT, language_for, one, vocal_context
    vdj = ROOT/"speech/virtualdj.json"
    imported = {unicodedata.normalize("NFC", key) for key in read_json(vdj)} if vdj.is_file() else set()
    songs = list(dict.fromkeys(p.resolve() for p in tracks if p.is_file()))
    names = collections.Counter(unicodedata.normalize("NFC", p.name).casefold() for p in songs)
    selected = [p for p in songs if names[unicodedata.normalize("NFC", p.name).casefold()] == 1
                and eligible(p, imported)]
    print(f"{len(selected)} of {len(songs)} eligible for a second timing check", flush=True)
    if dry_run or not selected:
        return 0
    from prepare_stems import wait_for_booth
    OUT.mkdir(exist_ok=True, parents=True)
    approved = failures = 0
    for i, path in enumerate(selected, 1):
        if not wait_for_booth(ROOT/"stems-audio"):
            return 130
        try:
            # A transcription may have arrived while the booth was playing.
            if not eligible(path, imported):
                continue
            stem = vocal_context(path)
            if not stem:
                continue
            one(path, cpu, language=stem.get("lyricLanguage") or language_for(path), threads=2)
            if not (OUT/(path.name+".json")).is_file():
                continue
            if align_library([path], low_impact=True)["failed"]:
                raise ValueError("word timing failed")
            result = refine_library([path], low_impact=True)
            if result["failed"]:
                raise ValueError("reference validation failed")
            approved += result["approved"]
            print(f"{i}/{len(selected)} checked, {approved} recovered", flush=True)
        except (OSError, KeyError, TypeError, ValueError, RuntimeError, subprocess.SubprocessError) as exc:
            print("Second timing check failed", i, type(exc).__name__, flush=True)
            failures += 1
    print(json.dumps({"attempted":len(selected),"accepted":approved,"errors":failures}))
    return int(bool(failures))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("tracks", nargs="+", type=Path)
    parser.add_argument("--dry-run", action="store_true")
    parser.add_argument("--cpu", action="store_true")
    args = parser.parse_args()
    if args.dry_run:
        raise SystemExit(run(args.tracks, True))
    with (ROOT/"stems-audio/.worker").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise SystemExit(2)
        raise SystemExit(run(args.tracks, cpu=args.cpu))
