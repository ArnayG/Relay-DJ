"""Offline Beat This! inference on the PCM used in the Mac booth, with a local cache."""
import argparse
import fcntl
import hashlib
import json
from pathlib import Path
import sys
import time

import numpy as np
from isolate import BUILD, background_mode, original, torch
from prepare_stems import paths, atomic_json, wait_for_booth

MODELS = BUILD / "beat-models"
MODEL = MODELS / "final0.ckpt"
DIGEST = "8c328b45f59d8dd3dff219253ff6a8d6482be57d0133a29140e2febbf8eb8331"
OUTPUT = BUILD / "beat-analysis"
sys.path.insert(0, str(BUILD / "beat-packages"))


def storage(file, folder=OUTPUT):
    return folder / (hashlib.sha256(str(file).encode("utf-8")).hexdigest() + ".json")


def identity(file):
    stat = file.stat()
    return dict(version=1, weights=DIGEST, modified=stat.st_mtime, size=stat.st_size)


def valid(result, file):
    if not isinstance(result, dict) or not all(result.get(k) == v for k, v in identity(file).items()):
        return False
    if result.get("frames", 0) <= 0:
        return False
    duration = result["frames"] / 44100
    for label in ("beats", "downbeats"):
        times = result.get(label)
        if not isinstance(times, list) or len(times) > duration * 25 + 10:
            return False
        if times and (not 0 <= times[0] < duration or times[-1] >= duration or
                      not np.all(np.diff(times) > 0) or not np.isfinite(times).all()):
            return False
    return True


def fetch(file):
    try:
        row = json.loads(storage(file).read_text())
        if valid(row, file):
            return row
    except (ValueError, KeyError, OSError, TypeError):
        pass
    return None


def load_tracker(cpu):
    if not MODEL.is_file() or hashlib.sha256(MODEL.read_bytes()).hexdigest() != DIGEST:
        raise RuntimeError("The local Beat This! model is absent or changed. See Tools/beat_analysis.md.")
    from beat_this.inference import Audio2Beats
    backend = "mps" if not cpu and torch.backends.mps.is_available() else "cpu"
    print("Beat This!   /   final0   /  ", backend, flush=True)
    return Audio2Beats(checkpoint_path=str(MODEL), device=backend, dbn=False)


def collect(found, cpu=False, verify=False, low_impact=True):
    if low_impact:
        background_mode()
    tracker = None
    failed, updated, cached = [], 0, 0
    for i, file in enumerate(found, start=1):
        try:
            if fetch(file) is not None:
                cached += 1
                continue
            if verify:
                raise ValueError("Missing or stale neural beats")
            if not wait_for_booth(OUTPUT):
                raise InterruptedError('Beat analysis paused')
            if tracker is None:
                tracker = load_tracker(cpu)
            started = time.monotonic()
            row = identity(file)
            pcm = original(file).mean(0).numpy()
            with torch.inference_mode():
                try:
                    beats, downbeats = tracker(pcm, 44100)
                except (NotImplementedError, RuntimeError):
                    if tracker.device.type != "mps":
                        raise
                    tracker = load_tracker(True)
                    beats, downbeats = tracker(pcm, 44100)
            duration = pcm.size / 44100
            def times(values):
                return sorted({round(float(x), 5) for x in values if 0 <= x < duration})
            row.update(frames=int(pcm.size), beats=times(beats), downbeats=times(downbeats))
            del pcm
            if not valid(row, file):
                raise ValueError("Recording changed or invalid time stamps")
            atomic_json(storage(file), row)
            updated += 1
            print(f"{i:3}/{len(found)}   {file.name}   {len(beats)} beats, {len(downbeats)} downbeats   {time.monotonic()-started:.2f}s", flush=True)
            if low_impact:
                time.sleep(0.75)
        except InterruptedError:
            raise
        except Exception as exc:
            print(f"Beat analysis skipped {file.name}: {exc}", flush=True)
            failed.append(file.name)
            if tracker is None and not verify:
                raise
    report = dict(total=len(found), generated=updated, cached=cached, failures=failed)
    print(report, flush=True)
    return report


def run(args):
    found = paths(args.tracks)
    if args.limit:
        found = found[:args.limit]
    if not found:
        raise ValueError("No music files")
    OUTPUT.mkdir(parents=True, exist_ok=True)
    with (OUTPUT / ".prepare.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            print("Beat analysis is already running")
            return 2
        report = collect(found, args.cpu, args.verify)
        if not args.beats_only:
            from phrase_analysis import analyze_tracks
            report["structure"] = analyze_tracks(found, args.verify)
        atomic_json(OUTPUT / "report.json", report)
        return int(bool(report["failures"] or report.get("structure", {}).get("failures")))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("tracks", type=Path, nargs="*")
    parser.add_argument("--cpu", action="store_true", help="Disable the Apple GPU for model inference")
    parser.add_argument("--beats-only", action="store_true", help="Cache just the neural predictions")
    parser.add_argument("--verify", action="store_true", help="Check timing caches without running the model")
    parser.add_argument("--limit", type=int)
    raise SystemExit(run(parser.parse_args()))
