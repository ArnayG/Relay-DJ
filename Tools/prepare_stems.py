"""Build reusable, local 44.1 kHz vocal stems and conservative vocal activity cues."""
import argparse
import collections
from contextlib import ExitStack
import fcntl
import hashlib
import json
import os
from pathlib import Path
import resource
import shutil
import tempfile
import time
import unicodedata

import numpy as np
import soundfile

from isolate import (BUILD, CACHE, HOP, RATE, background_mode, bass_cached, bass_files,
                     bass_signal, cached, files, original, prepare, stereo_files, to_speech, torch)
from transcribe import (CLI, ROOT, language_for, one, priority, publish_status,
                        speech_model, vocal_context, vocal_material)

AUDIO = {".wav", ".mp3", ".flac", ".aiff", ".aif", ".m4a", ".aac"}


def paths(requested):
    songs = list(requested)
    if not songs:
        # The app already knows which external tracks are in this library.
        cue_path = BUILD / "hot-cues.json"
        if cue_path.is_file():
            songs.extend(Path(name) for name in json.loads(cue_path.read_text())
                         if name.startswith("/") and Path(name).suffix.lower() in AUDIO
                         and not Path(name).is_dir())
        songs.append(BUILD.parent / "Party")
    indexed = set()
    for p in songs:
        if p.is_dir():
            indexed.update(file.resolve() for file in p.rglob("*")
                           if file.is_file() and file.suffix.lower() in AUDIO
                           and not file.name.startswith("."))
        elif p.is_file() and p.suffix.lower() in AUDIO:
            indexed.add(p.resolve())
        else:
            print("Skipping missing or unsupported path", p, flush=True)
    keys = collections.defaultdict(list)
    for file in sorted(indexed):
        entries = keys[unicodedata.normalize("NFC", file.name).casefold()]
        if not entries or not file.samefile(entries[0]):
            entries.append(file)
    duplicates = [str(items) for items in keys.values() if len(items) > 1]
    if duplicates:
        raise ValueError("Distinct recordings need unique names: " + ", ".join(duplicates))
    tags = BUILD / "genres.json"
    genres = json.loads(tags.read_text()) if tags.exists() else {}

    try:
        hidden = set(json.loads((BUILD / "hidden-tracks.json").read_text()))
    except (OSError, ValueError):
        hidden = set()
    lead_titles = ("poker face", "bad romance", "just dance", "only girl", "sexy and i know",
                   "gangnam style", "on the floor", "pompeii", "firework", "good feeling", "wild ones",
                   "call me maybe", "rather be", "mr. brightside", "locked out", "boom boom pow",
                   "counting stars", "sexy chick", "dynamite")
    def order(p):
        rank, name = priority(p)
        custom = next((j for j,t in enumerate(lead_titles) if t in p.name.lower()), 100)
        tier = (5 if str(p) in hidden else 0 if rank < 6 else 1 if custom<100 else
                4 if p.parent.name == "Party" else 2 if "Dance" in genres.get(p.name, ()) else 3)
        return tier, custom, rank, name
    return sorted((items[0] for items in keys.values()), key=order)


def audio_check(path, info, bass=False):
    audio, _ = bass_files(path) if bass else files(path)
    frames = (info["frames"] + 3) // 4 if bass else info["frames"]
    with soundfile.SoundFile(audio) as stream:
        if stream.channels != 2 or stream.samplerate != info["sampleRate"] or len(stream) != frames:
            raise ValueError("Dimensions disagree with stem metadata")
        for chunk in stream.blocks(blocksize=stream.samplerate * 5, dtype="float32"):
            if not np.isfinite(chunk).all():
                raise ValueError("Non-finite sample in " + path.name)
    if not bass and not all(0 <= score <= 1 for score in info["activity"]):
        raise ValueError("Invalid activity in " + path.name)
    if bass:
        check_stereo(path, info["frames"])


def check_stereo(path, frames):
    """Verify full stereo files and their timing against the 11,025 Hz analysis channels."""
    with ExitStack() as stack:
        inputs = [stack.enter_context(soundfile.SoundFile(f)) for f in stereo_files(path)]
        analysis = stack.enter_context(soundfile.SoundFile(bass_files(path)[0]))
        for reader in inputs:
            if reader.channels != 2 or reader.samplerate != RATE or len(reader) != frames:
                raise ValueError("Stereo stem duration or format mismatch")
            for samples in reader.blocks(blocksize=RATE * 5, dtype="float32"):
                if not np.isfinite(samples).all():
                    raise ValueError("Non-finite stereo sample")

        # Repeat the same downmix at several points along the timeline.
        # Discard convolution margins so that a sample slip can be separated
        # from edge padding or 16-bit PCM quantization in either file.
        block = min(8192, frames)
        for at in np.unique(np.linspace(0, (frames-block)//4, 12, dtype=int)):
            at = int(at)
            mono = []
            for reader in inputs:
                reader.seek(4*at)
                mono.append(reader.read(block, dtype="float32").mean(axis=1))
            expected = bass_signal(torch.from_numpy(np.stack(mono))).numpy().T
            analysis.seek(at)
            observed = analysis.read(len(expected), dtype="float32")
            margin = 64 if block < frames else 0
            keep = slice(margin, len(expected)-margin)
            if np.max(np.abs(expected[keep] - observed[keep])) > 0.00015:
                raise ValueError(f"Stereo/analysis alignment mismatch at frame {at*4}")


def alignment_check(path, info):
    """Check for an MP3 decoder delay or sample drift in vocal passages."""
    mix = original(path).numpy().T
    if len(mix) != info["frames"]:
        raise ValueError("Vocal stem and deck have different durations")
    # First differences sharpen the correlation peak. Sample up to 64
    # windows spread over the song, covering ~186 ms of sound each.
    bins = np.flatnonzero(np.asarray(info["activity"]) >= 0.75)
    bins = bins[bins * HOP + 8192 <= len(mix)]
    if len(bins) < 6:
        return {"alignment": "duration only"}
    chosen = bins[np.linspace(0, len(bins) - 1, min(64, len(bins)), dtype=int)]
    spectrum = 0
    energy_mix = energy_vocal = 0
    with soundfile.SoundFile(files(path)[0]) as audio:
        for index in chosen:
            start = int(index) * HOP
            audio.seek(start)
            voice = np.diff(audio.read(8192, dtype="float32"), axis=0)
            track = np.diff(mix[start:start + 8192], axis=0)
            energy_mix += float(np.sum(track ** 2))
            energy_vocal += float(np.sum(voice ** 2))
            pair = np.fft.rfft(track, n=16384, axis=0) * np.fft.rfft(voice, n=16384, axis=0).conj()
            spectrum += pair.sum(axis=1)
    correlation = np.fft.irfft(spectrum) / max(1e-12, (energy_mix * energy_vocal) ** 0.5)
    peak = int(np.argmax(correlation))
    lag = peak if peak <= 8192 else peak - 16384
    strength = float(correlation[peak])
    if strength >= 0.05 and abs(lag) > 1:
        raise ValueError(f"Vocal alignment is off by {lag} samples")
    return {"alignment": "measured" if strength >= 0.05 else "weak correlation",
            "lagSamples": lag, "correlation": round(strength, 4)}


def atomic_json(path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=path.parent) as tmp:
        marker = Path(tmp) / "item"
        marker.write_text(json.dumps(value, ensure_ascii=False, allow_nan=False))
        marker.replace(path)


def estimate_words(path, info, args):
    """The receipt lets another pass resume at the next unfinished song."""
    language = info.get("lyricLanguage") or language_for(path)
    if not vocal_material(info):
        if args.verify:
            if info.get("lyricStatus") != "no sustained vocal" or info.get("wordCount") != 0:
                raise ValueError("Missing instrumental status")
        else:
            publish_status(path, language, "no sustained vocal", 0)
        return dict(language=language, lyrics="no sustained vocal", words=0)
    model, _ = speech_model(True, language)
    if not (model.is_file() and CLI.is_file()):
        raise FileNotFoundError("Missing whisper-cli or model " + model.name)
    name = unicodedata.normalize("NFC", str(path))
    key = hashlib.sha256(name.encode()).hexdigest()
    receipt = CACHE / ".transcripts" / (key + ".json")
    words = ROOT / "vocals" / (path.name + ".json")
    stamp = [1, name, info["size"], info["modified"], language, model.name, model.stat().st_size,
             files(path)[0].stat().st_mtime_ns]

    def modified():
        return words.stat().st_mtime_ns if words.is_file() else None

    try:
        status = json.loads(receipt.read_text())
    except (OSError, ValueError):
        status = {}
    current = (isinstance(status, dict) and status.get("stamp") == stamp and status.get("output") == modified()
               and "lyrics" in status and status["lyrics"] == info.get("lyricStatus")
               and isinstance(status.get("words"), int) and status["words"] == info.get("wordCount")
               and ((status["lyrics"] in ("estimated", "retained") and status["words"] > 0)
                    or (status["lyrics"] == "no reliable words" and status["words"] == 0)))
    if not current:
        if args.verify:
            raise ValueError("Missing or outdated lyric receipt")
        one(path, args.cpu, vocals=True,
            cached_voice=lambda file, target: to_speech(files(file)[0], target),
            language=language, threads=2 if args.low_impact else 4)
        info = vocal_context(path)
        status = dict(stamp=stamp, output=modified(), words=info["wordCount"], lyrics=info["lyricStatus"])
        atomic_json(receipt, status)
    if args.verify and status["words"]:
        if words.stat().st_mtime < info["modified"]:
            raise ValueError("Transcript predates source")
        rows = json.loads(words.read_text())
        if len(rows) != status["words"]:
            raise ValueError("Word count changed")
        for j, row in enumerate(rows):
            if not (row["word"] and 0 <= row["start"] < row["end"] <= info["frames"] / RATE + 0.1
                    and 0 <= row["confidence"] <= 1
                    and (j == 0 or rows[j - 1]["start"] <= row["start"])):
                raise ValueError("Invalid word or time at position " + str(j))
    return dict(language=language, lyrics=status["lyrics"], words=status["words"])


def wait_for_booth(folder):
    """Wait between tracks while the live booth refreshes its heartbeat."""
    marker = BUILD / "on-air"
    pause = folder / ".pause"
    announced = False
    while not pause.is_file():
        try:
            modified = marker.stat().st_mtime
        except FileNotFoundError:
            return True
        if time.time() - modified >= 4:
            return True
        if not announced:
            print("Waiting for live playback to finish.", flush=True)
            announced = True
        time.sleep(1)
    return False


def run(args):
    live_cpu = getattr(args, "live_cpu", False)
    if live_cpu:
        if not args.bass or args.lyrics:
            raise ValueError("--live-cpu requires --bass without --lyrics. Run voice recognition when paused.")
        args.low_impact = args.cpu = True
        os.setpriority(os.PRIO_PROCESS, 0, 19)
    if args.low_impact:
        background_mode(live_cpu)
    if args.bass:
        from bass_map import ensure_map
    started = time.monotonic()
    picks = paths(args.tracks)
    if not picks:
        raise ValueError("No songs found. Run Relay to index the library, or specify files.")
    if args.limit:
        picks = picks[:args.limit]
    print("Preparing", len(picks), "recordings on",
          "CPU" if args.cpu or not torch.backends.mps.is_available() else "Metal", flush=True)
    done, failures = {}, {}
    folder = BUILD / "bass-audio" if args.bass else CACHE
    output = folder / ("audit.json" if args.verify else "report.json")

    def save_report(**extra):
        if not args.tracks and args.limit is None:
            summary = dict(tracks=len(picks), complete=done, failed=failures,
                           elapsed=round(time.monotonic() - started, 1), **extra)
            atomic_json(output, summary)
            if args.bass and args.lyrics and "wordAlignment" in extra:
                # Both readers can use the same completed run without a
                # second full read of all the vocal files.
                atomic_json(CACHE / output.name, summary)

    todo = list(picks)
    for n in range(1, len(picks)+1):
        # The app can move a loaded deck to the front between tracks.
        # Only reorder known inputs. Never open a path supplied by the hint.
        try:
            wanted = json.loads((BUILD/"stem-priority.json").read_text())
            if isinstance(wanted, list):
                first = {k:i for i,k in enumerate(wanted[:2]) if isinstance(k,str)}
                todo.sort(key=lambda file: first.get(str(file),3))
        except (OSError, ValueError):
            pass
        p = todo.pop(0)
        # The explicit CPU-only job has one low-priority inference thread,
        # no speech model and no GPU. All other jobs yield to playback.
        if (folder / ".pause").is_file() or (not live_cpu and not wait_for_booth(folder)):
            print("Paused before", p.name, "Remove .pause and rerun to resume.", flush=True)
            return 130
        start = time.monotonic()
        try:
            data = cached(p)
            status = "cached"
            if data is None or (args.bass and bass_cached(p) is None):
                if args.verify:
                    raise ValueError("Missing or stale stem")
                if shutil.disk_usage(CACHE).free < 3 * 1024**3:
                    raise OSError("Less than 3 GiB left on the project disk")
                data = prepare(p, args.cpu, bass=args.bass)
                status = "built"
            if args.bass:
                rhythm = bass_cached(p)
                if not rhythm or rhythm["frames"] != data["frames"]:
                    raise ValueError("Bass and deck timelines disagree")
                if args.verify:
                    audio_check(p, rhythm, bass=True)
                ensure_map(bass_files(p)[0], rhythm, verify=args.verify)
            if args.verify:
                audio_check(p, data)
                status = "verified"
            alignment = alignment_check(p, data) if args.alignment else {}
            if args.low_impact and args.lyrics and status == "built":
                # Release temporary separation allocations before the separate
                # speech process acquires the GPU for the same track.
                if not args.cpu and torch.backends.mps.is_available():
                    torch.mps.empty_cache()
                time.sleep(0.75)
            if args.lyrics and not wait_for_booth(folder):
                return 130
            transcript = estimate_words(p, data, args) if args.lyrics else {}
            detail = (" | {lyrics} | {words} words".format(**transcript)) if transcript else ""
            elapsed = round(time.monotonic() - start, 2)
            seconds = data["voicedSeconds"]
            done[str(p)] = dict(status=status, seconds=elapsed, voicedSeconds=seconds, **alignment, **transcript)
            rss = round(resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / 1024**2)
            print(f"{n}/{len(picks)} {status} {p.name} | {seconds:.1f}s voiced{detail} | {elapsed:.1f}s | peak {rss} MiB", flush=True)
        except Exception as error:
            failures[str(p)] = str(error)
            print("Failed", p.name, error, flush=True)
        save_report()
        if args.low_impact and n < len(picks):
            if args.verify:
                time.sleep(0.05)
            elif time.monotonic() - start > 0.5:
                if not args.cpu and torch.backends.mps.is_available():
                    torch.mps.empty_cache()
                time.sleep(2)
    timing_failures = 0
    if args.lyrics:
        if not wait_for_booth(folder):
            print("Paused before word alignment. Remove .pause and rerun to resume.", flush=True)
            return 130
        from align_words import align_library
        selected = [p for p in picks if str(p) in done]
        report = align_library(selected, low_impact=args.low_impact, root=BUILD, verify=args.verify)
        timing_failures = report["failed"]
        save_report(wordAlignment=report)
        print("Word timing | {aligned} aligned | {cached} reused | {skipped} skipped | "
              "{failed} failed | {changes} changes".format(**report), flush=True)
    print(f"Prepared {len(done)} of {len(picks)} in {time.monotonic()-started:.1f}s", flush=True)
    return int(bool(failures) or timing_failures > 0)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("tracks", nargs="*", type=Path, help="Optional audio files or folders.")
    parser.add_argument("--live-cpu", action="store_true", help="Single low-priority CPU stem pass. Never starts a GPU or speech worker.")
    parser.add_argument("--cpu", action="store_true", help="Run without Metal acceleration.")
    parser.add_argument("--low-impact", action="store_true", help="Lower priority, limit CPU threads and pause between audio chunks.")
    parser.add_argument("--limit", type=int, help="Prepare only the first N songs.")
    parser.add_argument("--verify", action="store_true", help="Audit all stems without generating new files.")
    parser.add_argument("--alignment", action="store_true", help="With --verify, also compare to the decoded deck signal.")
    parser.add_argument("--lyrics", action="store_true", help="Also prepare or verify time-aligned words for vocal material.")
    parser.add_argument("--bass", action="store_true", help="Also prepare or verify bass/drum analysis audio and pitch maps.")
    args = parser.parse_args()
    if args.limit is not None and args.limit < 1:
        parser.error("--limit must be at least 1")
    if args.alignment and not args.verify:
        parser.error("--alignment requires --verify")
    CACHE.mkdir(parents=True, exist_ok=True)
    with (CACHE / ".worker").open("w") as lock:
        try:
            fcntl.flock(lock.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise SystemExit("Preparation is already running.")
        try:
            raise SystemExit(run(args))
        except KeyboardInterrupt:
            raise SystemExit("Preparation stopped. Completed tracks are cached.") from None
        except (OSError, ValueError) as error:
            raise SystemExit(f"Cannot prepare the library. {error}") from None
