#!/usr/bin/env python3
"""Read-only stereo capture diagnostics. No playback, engines or network.

Run from the project root with .build/stems/bin/python -B. The default checks
use existing booth WAVs. Optional --lab checks rendered transitions. Pass a
recorded WAV to audit longer material with bounded working memory. Candidate
transients, quiet moments and gain changes are listening prompts, not verdicts.
"""
import argparse
import csv
import math
import os
from pathlib import Path
import re
import sys

for key in ("OMP_NUM_THREADS", "OPENBLAS_NUM_THREADS", "MKL_NUM_THREADS", "VECLIB_MAXIMUM_THREADS"):
    os.environ[key] = "1"

import numpy as np
import soundfile as sf


def rows(path):
    with path.open(encoding="utf-8-sig", newline="") as f:
        return list(csv.DictReader(f, delimiter="\t"))


def db(rms):
    return 20 * math.log10(max(1e-8, rms))


def level(x):
    return db(math.sqrt(np.mean(x * x, dtype=np.float64))) if x.size else -160


def between_samples(x):
    """4x peak estimate with three 24-tap windowed-sinc filters, not a certified meter."""
    if len(x) < 24:
        return 0.0
    best = 0.0
    for fraction in (.25, .50, .75):
        t = np.arange(-11., 13.) - fraction
        kernel = np.sinc(t) * (.5+.5*np.cos(np.pi*t/12))
        kernel = (kernel/kernel.sum()).astype(np.float32)
        for side in range(2):
            y = np.correlate(x[:, side], kernel, mode="valid")
            best = max(best, float(y.max()), float(-y.min()))
    return best


def runs(mask):
    edges = np.flatnonzero(np.diff(np.r_[False, mask, False]))
    return zip(edges[::2], edges[1::2])


def transients(x, rate):
    """Isolated abrupt slope changes relative to both neighboring 3 ms windows."""
    size = max(4, round(rate * 0.00036))
    count = (len(x) - 2) // size
    if count < 20:
        return
    d = np.abs(np.diff(x, n=2, axis=0))
    # Each side independently so a left-only click survives a loud right hi-hat.
    blocks = d[:count * size].reshape(count, size, 2).max(axis=1)
    surrounding = np.maximum.reduce([blocks[8+j:count-8+j] for j in range(-8, 9) if abs(j) > 1])
    signal = blocks[8:-8]
    relative = signal / np.maximum(0.003, surrounding)
    for n, side in zip(*np.where((signal >= 0.04) & (relative > 6))):
        lo = (n + 8) * size
        pos = lo + int(d[lo:lo+size, side].argmax()) + 1
        yield pos, float(relative[n, side]), "LR"[side]


def repeated(x):
    """Single exact replays of non-silent 64–1024 frame blocks.

    A musical repeat lasting several cycles is separate from one stuck buffer.
    First compare only every sixteenth sample, then verify each full block.
    """
    for frames in (64, 128, 256, 512, 1024):
        if len(x) < frames * 2 + 32:
            continue
        a = x[:-frames:16]
        b = x[frames::16]
        same = (a[:, 0] == b[:, 0]) & (a[:, 1] == b[:, 1])
        if same.sum() < frames // 16:
            continue
        for start, end in runs(same):
            if end - start < frames // 16 or end - start > frames // 16 + 2:
                continue
            first, last = max(0, start * 16 - 15), min(len(x)-frames, end * 16)
            full = (x[first:last] == x[first+frames:last+frames]).all(axis=1)
            for left, right in runs(full):
                section = x[first+left:first+right]
                if right-left >= frames and np.ptp(section[:, 0]) + np.ptp(section[:, 1]) > 0.03:
                    yield first + left + frames, frames


def inspect_block(x, rate, base, start, end):
    """Emit sample offsets for events whose onset belongs to this block."""
    for pos, score, side in transients(x, rate):
        if start <= pos < end:
            yield (base + pos, "impulse-" + side, round(score, 2))
    for pos, frames in repeated(x):
        if start <= pos < end:
            yield (base + pos, "repeated-frames", frames)


def scan(source, begin=0, limit=None, oversample=False):
    # Keep a short overlap on each side so a chunk boundary can't hide a fault.
    rate = source.samplerate
    if source.channels != 2 or rate < 8000:
        raise ValueError("Expected a stereo capture at 8 kHz or higher")
    lo = max(0, round(begin * rate))
    hi = len(source) if limit is None else min(len(source), round(limit * rate))
    if hi - lo < rate // 5:
        raise ValueError("Capture missing or too short")
    peak, peak4, clipped, nonfinite = 0.0, 0.0, 0, 0
    active = False
    quiet = 0
    bins = max(1, round(rate * 0.010))
    energy = []
    events = []
    padding = max(2048, rate // 50)
    size = max(rate, bins * 400)
    for cursor in range(lo, hi, size):
        stop = min(hi, cursor + size)
        base = max(lo, cursor - padding)
        source.seek(base)
        x = source.read(min(hi, stop + padding) - base, always_2d=True, dtype="float32")
        if len(x) < stop - base:
            raise ValueError("Truncated capture")
        first = cursor - base
        last = stop - base
        bad = ~np.isfinite(x)
        if bad.any():
            nonfinite += int(bad[first:last].sum())
            x[bad] = 0
        y = x[first:last]
        absolute = np.abs(y)
        peak = max(peak, float(absolute.max()))
        if oversample:
            peak4 = max(peak4, peak, between_samples(x))
        # Positive and negative endpoints differ by one quantization step.
        bits = {"PCM_16": 16, "PCM_24": 24, "PCM_32": 32}.get(source.subtype)
        ceil = 1 - 2 ** (1-bits) if bits else 1.0
        clipped += int(np.sum((y >= ceil) | (y <= -1)))
        usable = len(y) // bins * bins
        if usable:
            energy.append((y[:usable].reshape(-1, bins, 2)**2).mean(axis=(1, 2), dtype=np.float64))
        # Exact and near-exact digital zeros on both channels. Exclude the
        # lead-in and tail of a recording. Carry the run across chunk edges.
        silent = (absolute[:, 0] <= 1e-6) & (absolute[:, 1] <= 1e-6)
        if quiet and not silent[0]:
            if active and quiet >= rate * 0.001:
                events.append((cursor-quiet, "silence-ms", round(1000*quiet/rate, 3)))
            quiet = 0
        for start, end in runs(silent):
            if start:
                active = True
            duration = end - start + (quiet if start == 0 else 0)
            if end < len(y):
                if active and duration >= rate * 0.001:
                    events.append((cursor+end-duration, "silence-ms", round(1000*duration/rate, 3)))
                quiet = 0
            else:
                quiet = duration
        active |= not silent.all()
        events.extend(inspect_block(x, rate, base, first, last))
    # Combine duplicate detections of a single event from adjacent bins.
    seen, deduped = {}, []
    for frame, name, value in sorted(events):
        event = seen.get(name)
        if event and frame - event[0] < rate * 0.001 and name.startswith("impulse"):
            if value > event[1]:
                event[0], event[1] = frame, value
        else:
            seen[name] = [frame, value]
            deduped.append((name, seen[name]))
    found = [(round(float(frame)/rate, 6), name, value) for name, (frame, value) in deduped]
    levels = 10 * np.log10(1e-15 + np.concatenate(energy))
    # Trim outer silence and report the longest quiet passage over real music.
    used = np.flatnonzero(levels > -48)
    if not len(used):
        raise ValueError("Capture has no program above -48 dBFS")
    longest = max((b-a for a,b in runs(levels[used[0]:used[-1]+1] < -60)), default=0)
    return dict(peak=peak, peak4=peak4, rails=clipped, nonfinite=nonfinite, quiet_ms=1000*longest*bins/rate,
                events=found, levels=levels, start=lo/rate, hop=bins/rate, end=hi/rate)


def around(result, time, width=0.30):
    """Stereo power before/after a supplied handoff. Handles recording preroll."""
    j = round((time - result["start"]) / result["hop"])
    n = round(width / result["hop"])
    energy = result["levels"]
    if j < n or j+n > len(energy):
        return None
    def power(x):
        return 10*math.log10(float(np.mean(10 ** (x / 10))))
    return power(energy[j-n:j]), power(energy[j:j+n])


def summary(name, result):
    intersample = f"  4x estimate {db(result['peak4']):+.2f} dB" if result["peak4"] else ""
    print(f"{name:20s} peak {db(result['peak']):6.2f} dBFS{intersample}  rail samples {result['rails']}  "
          f"nonfinite {result['nonfinite']}  quiet {result['quiet_ms']:.0f} ms  "
          f"events {len(result['events'])}")
    for time, kind, value in result["events"][:6]:
        print(f"  {time:.6f}s  {kind}  {value}")


def eq_probe(path):
    # The synthetic source has only A on the left and B on the right. Measure
    # low-frequency rejection relative to the corresponding open side.
    x, rate = sf.read(path, dtype="float32", always_2d=True)
    def magnitude(side, hz, fraction):
        n = round(rate * 0.1)
        at = round((len(x)-2*rate) * fraction)
        audio = x[at-n:at+n, side]
        phase = np.arange(len(audio)) * (2*math.pi*hz/rate)
        return 2 * abs(np.sum(audio * np.exp(1j * phase))) / len(audio)
    a = magnitude(0, 60, .34)
    b = magnitude(1, 80, .66)
    if min(a, b) < 0.09:
        raise ValueError("EQ reference tones missing or too quiet")
    before = db(magnitude(1, 80, .34) / b)
    after = db(magnitude(0, 60, .66) / a)
    hat = magnitude(1, 8100, .34)
    print(f"EQ rehearsal  B low before {before:.1f} dB, A low after {after:.1f} dB, B hats before {db(hat):.1f} dBFS")
    return max(before, after) < -22 and hat > .005


def phase(path):
    data = rows(path)
    elapsed = float(data[-1]["seconds"])
    # The capture code writes zero before it begins to observe phase. Skip
    # that part, keeping true zeroes after the test has started.
    error = np.array([abs(float(r["phase_ms"])) for r in data if float(r["seconds"]) > .20 * elapsed])
    if len(error) < 10 or not np.isfinite(error).all() or not error.any():
        raise ValueError("Missing valid phase measurements")
    print(f"{path.stem} grid phase after 20%  median {np.median(error):.2f} ms  "
          f"p95 {np.percentile(error,95):.2f} ms  max {error.max():.2f} ms")
    return np.median(error) < 32


def align(x, reference):
    """Find normalized correlation at the best local shift, independent of level and DC."""
    length = len(reference)
    track = x.astype(float)
    ref = reference.astype(float)
    ref -= ref.mean()
    sums = np.cumsum(np.r_[0., track])
    power = np.cumsum(np.r_[0., track * track])
    ss = power[length:] - power[:-length] - (sums[length:] - sums[:-length])**2 / length
    similarity = np.correlate(track, ref, "valid") / np.sqrt(np.maximum(1e-12, ss * np.sum(ref * ref)))
    best = int(similarity.argmax())
    return best, float(similarity[best])


def compare_source(record, at, original, source_at):
    """Compare one event to an explicitly supplied local recording. Never saves audio."""
    def window(path, when):
        with sf.SoundFile(path) as f:
            rate = f.samplerate
            center, half = round(when * rate), round(.33 * rate)
            if center < half or center + half > len(f) or f.channels != 2:
                raise ValueError("Need at least 330 ms on both sides of each stereo marker")
            f.seek(center - half)
            clip = f.read(half * 2, always_2d=True)
            return rate, clip
    rate, y = window(record, at)
    sr, x = window(original, source_at)
    if rate != sr:
        raise ValueError("Reference and recording need the same sample rate")
    center, length = len(y)//2, round(rate*.30)
    def change(z):
        return level(z[center:center+length]) - level(z[center-length:center])
    print(f"300 ms RMS change  render {change(y):+.2f} dB  original {change(x):+.2f} dB")
    # Compare transient shape instead of a low note common to both windows.
    # Substantial pitch or speed changes will reduce this score.
    radius, search = round(rate*.0068), round(rate*.115)
    for side in (0, 1):
        reference = np.diff(y[center-radius:center+radius, side], n=2)
        track = np.diff(x[center-search:center+search, side], n=2)
        position, score = align(track, reference)
        candidate = round(source_at*rate) + position + radius - search
        print(f"  {'LR'[side]} transient similarity {score:.3f}  best local offset at source frame {candidate}")


def compare_loop(folder, log):
    text = log.read_text(errors="replace")
    match = re.search(r"Loop match (\d+) beats", text)
    timing = re.search(r"Live Loop swap bars (\d+) host offset ([\d.]+) duration ([\d.]+)", text)
    capture = re.search(r"Captured LoopExchange deck callbacks lost \[(\d+), (\d+)\] tap sample gaps (\d+) peak ([\d.]+)", text)
    if not (match and timing and capture):
        raise ValueError("Need one loop run log with callback and capture metadata")
    bars, origin, duration = map(float, timing.groups())
    if not (bars > 0 and duration > 0 and int(match[1]) > 0 and (4*bars) % int(match[1]) == 0):
        raise ValueError("Inconsistent beat count or duration")
    count = int(4*bars / int(match[1]))
    period = duration / count
    a, rate = sf.read(folder/"LoopExchange.wav", dtype="float32", always_2d=True)
    b, preview_rate = sf.read(folder/"LoopPreview.wav", dtype="float32", always_2d=True)
    if preview_rate != rate or abs(np.max(np.abs(a))-float(capture[4])) > .0001:
        raise ValueError("Mismatched live capture and loop run log")
    if any(int(capture[i]) for i in (1, 2, 3)):
        raise ValueError("The loop capture reported source or tap gaps")
    hop = round(rate * .001)
    def envelope(x):
        y = x[:len(x)//hop*hop].reshape(-1,hop,2)
        return 10*np.log10(1e-12 + np.mean(y*y, axis=(1, 2)))
    x, y = envelope(a), envelope(b)
    base = round(origin*rate/hop)
    width = round(.15*rate/hop)
    n = round(duration*rate/hop)
    def fit(start, length, radius):
        ref = y[start:start+length]
        live = x[base+start-radius:base+start+length+radius]
        if len(ref)!=length or len(live)!=length+2*radius:
            raise ValueError("Missing overlap or clock margin in the loop capture")
        best, similarity = align(live, ref)
        return (best-radius)*hop/rate, similarity
    lag, similarity = fit(0, n, width)
    if similarity < .4:
        raise ValueError("Cannot align the live loop with this preview")
    differences, shifts = [], []
    for i in range(count):
        start = round(i*n/count)
        stop = round((i+1)*n/count)
        dt, score = fit(start, stop-start, width)
        if score >= .4:
            shifts.append(dt-lag)
        s = round((origin+lag+i*period)*rate)
        v = round(i*period*rate)
        length = round(period*rate)
        differences.append(level(a[s:s+length]) - level(b[v:v+length]))
    print(f"Live/preview loop  {count} repeats  envelope lag {1000*lag:+.1f} ms  "
          f"correlation {similarity:.2f}  median level difference {np.median(differences):+.2f} dB")
    if shifts:
        print(f"  Matched repeats {len(shifts)}/{count}  max residual lag {max(map(abs, shifts))*1000:.1f} ms  "
              f"level spread {np.ptp(differences):.2f} dB")


def program_report(playback, capture=None, zero=0.0, scale=1.0):
    """Consecutive row timing with no claims about music or hardware output."""
    plan = playback.with_name(playback.name.removesuffix("Playback.tsv") + ".tsv")
    if plan == playback or not plan.is_file():
        raise ValueError("Supply a *Playback.tsv and its matching set-plan TSV")
    expected, actual = rows(plan), rows(playback)
    if not actual or not expected or len(actual) > len(expected):
        raise ValueError("Invalid plan or playback row count")
    wall, show, mismatches = [], [], []
    for i, row in enumerate(actual):
        if int(row["Row"]) != i+1:
            raise ValueError("Playback skipped or duplicated a row")
        if row["Handoff"] != expected[i]["Move"]:
            mismatches.append(i+1)
        wall.append(float(row["Wall seconds"]))
        show.append(float(row["Show seconds"]))
    if not np.isfinite(wall + show).all() or min(np.diff(wall), default=1) <= 0:
        raise ValueError("Bad playback clock")
    relative = np.subtract(show, wall)
    relative -= relative[0]
    jump = np.max(np.abs(np.diff(relative)), initial=0)
    mode = "seeked or discontinuous" if jump > 3 else "wall-clock rows"
    print(f"Program  {len(actual)}/{len(expected)} song entries  {mode}  "
          f"max accumulated offset {np.max(abs(relative)):.3f}s")
    if mismatches:
        print("  Plan and playback use different handoffs on rows", mismatches)
    complete = len(actual) == len(expected) and jump <= 3 and not mismatches
    if capture is None:
        print("  Transport evidence only. Final fade and audio not assessed.")
        return complete
    if jump > 3:
        raise ValueError("Timeline jumps detected. Do not align a continuous recording to this run.")
    count = 0
    for i, arrival in enumerate(wall[1:], 2):
        stamp = zero + scale * arrival
        levels = around(capture, stamp)
        if levels is None:
            continue
        count += 1
        events = [t for t, kind, score in capture["events"] if abs(t-stamp)<=1]
        if abs(levels[1]-levels[0]) >= 5 or events:
            print(f"  row {i:3} at {stamp:.3f}s  300 ms change {levels[1]-levels[0]:+.1f} dB  "
                  f"events within 1s {len(events)}")
    print(f"  Compared {count}/{len(expected)-1} arrival windows. Arrival can follow the musical pivot.")
    if count < len(expected)-1:
        raise ValueError("Partial set capture or mismatched clock origin")
    return complete


def lab_report(folder, oversample, strict):
    table = rows(folder/"metrics.tsv")
    rails = invalid = impulses = gaps = duplicates = 0
    peak4 = 0.0
    biggest = []
    if not table:
        raise ValueError("Missing render manifest")
    for row in table:
        ident = row["File"]
        if not re.fullmatch(r"[\w-]+", ident):
            raise ValueError("Invalid render name")
        with sf.SoundFile(folder/(ident+".wav")) as f:
            result = scan(f, oversample=oversample)
        peak4 = max(peak4, result["peak4"])
        if abs(result["end"] - float(row["Seconds"])) >= .01:
            raise ValueError("Render duration does not match manifest")
        rails += result["rails"]
        invalid += result["nonfinite"]
        impulses += any(k.startswith("impulse") for _, k, _ in result["events"])
        gaps += any(k == "silence-ms" for _, k, _ in result["events"])
        duplicates += any(k == "repeated-frames" for _, k, _ in result["events"])
        time = float(row["Blend seconds"])
        levels = around(result, time)
        if levels:
            change = levels[1] - levels[0]
            biggest.append((abs(change), change, ident, time))
        if result["events"]:
            print(f"  {ident}: {result['events'][:3]}")
    print(f"MixLab  {len(table)} offline edits  rail samples {rails}  nonfinite {invalid}  "
          f"files with sharp transients {impulses}, digital gaps {gaps}, duplicate blocks {duplicates}")
    if oversample:
        print(f"  Highest 4x estimate {db(peak4):+.2f} dB")
    print("  Largest landing changes in 300 ms RMS. Check intent before changing gain.")
    for _, change, ident, time in sorted(biggest, reverse=True)[:5]:
        print(f"  {ident} at {time:.3f}s  {change:+.1f} dB")
    return not (rails or invalid or (strict and (peak4 >= 1 or impulses or gaps or duplicates)))


def self_test():
    from io import BytesIO
    rate = 44100
    frame = np.arange(rate*5) / rate
    reference = .12*np.sin(2*np.pi*(110*frame+10*frame**2))
    def audio():
        return np.column_stack((reference, reference*.72)).astype(np.float32)
    def check(x, mode="FLOAT"):
        data = BytesIO()
        sf.write(data, x, rate, format="WAV", subtype=mode)
        data.seek(0)
        with sf.SoundFile(data) as f:
            return scan(f)
    x = audio()
    x[:rate//4] = x[-rate//4:] = 0
    edge = np.linspace(0, 1, 256)[:, None]
    x[rate//4:rate//4+256] *= edge
    x[-(rate//4)-256:-(rate//4)] *= edge[::-1]
    result = check(x)
    assert not result["events"] and not result["rails"]
    at = 4*rate
    for shift in (-127, 0, 90):
        x = audio()
        x[at+shift:at+shift+256] = 0
        found = check(x)["events"]
        assert any(k=="silence-ms" and abs(v - 256000/rate)<.001 for _, k, v in found)
    x = audio()
    x[at, 1] += .2
    x[100:103, 0] = 1
    result = check(x, "PCM_16")
    assert result["rails"] == 3
    assert any(k=="impulse-R" and abs(t-4)<.001 for t, k, _ in result["events"])
    x = audio()
    x[at:at+256] = x[at-256:at]
    result = check(x)
    assert any(k=="repeated-frames" and v==256 for _, k, v in result["events"])
    x = audio()
    x[2000, 1] = np.nan
    assert check(x)["nonfinite"] == 1
    x = audio()
    x[at:] *= .5
    levels = around(check(x), 4)
    assert abs(levels[1]-levels[0]+6.02) < .2
    tone = 1.1 * np.sin(np.arange(500)*np.pi/2 + np.pi/4)
    assert max(abs(tone)) < 1 and between_samples(np.column_stack((tone,tone))) > 1
    k, corr = align(reference[:500], reference[41:241]*.4+.10)
    assert k == 41 and corr > .999
    print("Synthetic checks passed for silence, impulse, duplicate block, sample rails, nonfinite, "
          "gain change, intersample peak and reference alignment.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--self-test", action="store_true", help="Use only synthetic audio in memory and exit")
    parser.add_argument("--folder", type=Path, default=Path("Previews"))
    parser.add_argument("--lab", action="store_true", help="Also scan MixLab renders")
    parser.add_argument("--loop-log", type=Path, help="Log from the same --bass --loop-exchange run")
    parser.add_argument("--record", type=Path, help="Inspect an existing stereo recording instead of fixture WAVs")
    parser.add_argument("--reference", type=Path, help="Compare a captured event with the original audio")
    parser.add_argument("--markers", type=float, nargs=2, metavar=("CAPTURE_S","SOURCE_S"))
    parser.add_argument("--oversample", action="store_true", help="Also estimate peaks between samples at 4x")
    parser.add_argument("--playback", type=Path, help="Inspect a *Playback.tsv and adjacent plan")
    parser.add_argument("--record-t0", type=float, help="Recording time at playback's wall-clock zero, in seconds")
    parser.add_argument("--record-scale", type=float, default=1.0,
                        help="Master recording seconds per wall second from the live program log")
    parser.add_argument("--strict", action="store_true", help="Also fail on listening prompts")
    args = parser.parse_args()
    if args.self_test:
        self_test()
        return
    if not np.isfinite(args.record_scale) or args.record_scale <= 0:
        parser.error("Set a positive, finite --record-scale")
    if args.record_t0 is not None and not np.isfinite(args.record_t0):
        parser.error("Set a finite --record-t0")
    if args.record and args.playback and args.record_t0 is None:
        parser.error("Set --record-t0 explicitly to align a program and recording")
    if bool(args.reference) != bool(args.markers) or (args.reference and not args.record):
        parser.error("Reference comparison needs --record FILE --reference FILE --markers CAPTURE_S SOURCE_S")
    def failed_capture(result):
        return bool(result["nonfinite"] or result["rails"] or
                    (args.strict and (result["events"] or result["peak4"] >= 1)))
    failed = False
    if args.record or args.playback:
        recording = None
        if args.record:
            with sf.SoundFile(args.record) as f:
                recording = scan(f, oversample=args.oversample)
            summary("Recording", recording)
            failed |= failed_capture(recording)
            if args.reference:
                compare_source(args.record, args.markers[0], args.reference, args.markers[1])
        if args.playback:
            complete = program_report(args.playback, recording, args.record_t0 or 0, args.record_scale)
            failed |= args.strict and not complete
    else:
        folder = args.folder
        tests = ["LiveExchange", "LoopExchange", "LoopPreview", "LayerPerformance", "Flow"]
        tests.extend(sorted(p.stem for p in folder.glob("Live[0-9]*.wav") if p.stem[4:].isdigit()))
        for name in tests:
            start = 0
            path = folder / name
            if name == "Flow":
                # The solo tests deliberately stop the deck. Test only the mix
                # button exercise, from the first logged click to the end.
                start = min(float(r["Time"]) for r in rows(path.with_suffix(".tsv"))
                            if r["Action"].startswith("Click "))
            with sf.SoundFile(path.with_suffix(".wav")) as f:
                result = scan(f, start, oversample=args.oversample)
            summary(name, result)
            failed |= failed_capture(result)
            if name in ("LiveExchange", "LoopExchange"):
                failed |= not phase(path.with_suffix(".tsv"))
        failed |= not eq_probe(folder/"EQProbe.wav")
    if args.loop_log:
        compare_loop(args.folder, args.loop_log)
    if args.lab:
        failed |= not lab_report(args.folder/"MixLab", args.oversample, args.strict)
    if failed:
        raise SystemExit("Review capture diagnostics")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, RuntimeError) as error:
        sys.exit(f"Check could not finish: {error}")
