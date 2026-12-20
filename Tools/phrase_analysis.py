"""Fit a constant 4/4 deck grid to cached pulses, then find musical handoffs.

This module consumes the Beat This! output directly. It never starts a beat
tracker. Only an uncached, playable grid requires opening the recording.
"""
from pathlib import Path
import hashlib
import json
import math
import plistlib
import tempfile

import numpy as np


BUILD = Path(__file__).resolve().parents[1] / ".build"
RATE = 44100
REVISION = 1


def _wrap(x, period):
    """Signed distance to the nearest point on a periodic grid."""
    return (x + 0.5 * period) % period - 0.5 * period


def _tolerance(period):
    # The network is quantized in 20 ms frames. Cap the gate on slow songs
    # so a loose, moving pulse cannot pass merely because the tempo is low.
    return min(0.065, max(0.030, 0.105 * period))


def _phase(times, period):
    angles = 2 * np.pi * times / period
    phase = np.arctan2(np.sin(angles).sum(), np.cos(angles).sum()) * period / (2 * np.pi)
    for _ in range(2):
        delta = _wrap(times - phase, period)
        nearby = delta[np.abs(delta) < 1.5 * _tolerance(period)]
        if nearby.size:
            phase += np.median(nearby)
    return float(phase % period)


def _refine(times, seed):
    """Find a globally coherent period near a local estimate.

    Phase coherence is insensitive to a missing beat or an extra detection.
    Unwrap only the inliers and regress the corresponding integer pulse
    numbers. A short dropout then cannot shift the rest of the song.
    """
    span = times[-1] - times[0]
    step = 0.10 / span
    width = min(100, max(4, math.ceil(0.006 / (seed * step))))
    frequencies = 1 / seed + step * np.arange(-width, width + 1)
    frequencies = frequencies[(frequencies >= 25/60) & (frequencies <= 4)]
    if not frequencies.size:
        return seed
    # Bound the matrix for unusually long edits or noisy pulse trains.
    sample = times[::max(1, len(times)//1200)]
    angles = 2 * np.pi * frequencies[:, None] * sample
    strength = np.hypot(np.cos(angles).mean(axis=1), np.sin(angles).mean(axis=1))
    period = 1 / frequencies[np.argmax(strength)]
    for _ in range(3):
        origin = _phase(times, period)
        pulse = np.rint((times - origin) / period)
        keep = np.abs(times - origin - period*pulse) <= 1.3*_tolerance(period)
        if keep.sum() < 16 or np.ptp(pulse[keep]) < 16:
            break
        x = pulse[keep] - pulse[keep].mean()
        estimate = np.dot(x, times[keep] - times[keep].mean()) / np.dot(x, x)
        if not 0.25 <= estimate <= 2.4 or abs(estimate/seed - 1) > 0.015:
            break
        period = estimate
    # Keep clean musical numbers if rounding barely changes late-song phase.
    bpm = 60 / period
    for digits in (0, 1, 2, 4):
        candidate = round(bpm, digits)
        if abs(candidate/bpm - 1)*span <= 0.012:
            return 60 / candidate
    return float(period)


def _seeds(times, native):
    """Use multi-beat spans to avoid treating a 20 ms tick as a tempo step."""
    seeds = [native] if native else []
    for lag in (16, 32):
        if len(times) <= lag:
            continue
        durations = (times[lag:] - times[:-lag]) / lag
        durations = durations[(durations >= 0.25) & (durations <= 2.4)]
        if len(durations) < 8:
            continue
        # The mode supplies a second candidate when the tracker switches
        # between half time and double time for part of the song.
        bins = np.rint(60 / durations).astype(int)
        mode = np.argmax(np.bincount(bins))
        for seed in (np.median(durations), np.median(durations[bins == mode])):
            if all(abs(seed / old - 1) > 0.003 for old in seeds):
                seeds.append(float(seed))
    return seeds


def _bars(down, duration, period, phase):
    """Choose one beat of four only when corroborated across the recording."""
    if len(down) < 8:
        return None, 0.0, 0.0
    steps = np.rint((down - phase) / period).astype(int)
    keep = np.abs(down - phase - steps*period) <= 1.15*_tolerance(period)
    labels = steps % 4
    counts = np.bincount(labels[keep], minlength=4)
    winner = int(np.argmax(counts))
    n = counts[winner]
    fraction = n / len(down)
    lead = (n - np.sort(counts)[-2]) / len(down)
    winning = down[keep & (labels == winner)]
    if n < 8 or fraction < 0.60 or lead < 0.23 or np.ptp(winning) < 0.58*duration:
        return None, 0.0, 0.0
    regions = np.minimum(5, (6*down/duration).astype(int))
    votes = np.bincount((regions*4 + labels)[keep], minlength=24).reshape(6, 4)
    others = np.delete(votes, winner, axis=1)
    support = np.sum((votes[:, winner] >= 2) & (votes[:, winner] > others.max(axis=1)))
    if support < 4:
        return None, 0.0, 0.0
    density = min(1.0, len(np.unique(steps[keep & (labels == winner)]))*4*period / (0.70*duration))
    regular = float(np.mean(np.abs(np.diff(down) - 4*period) <= 2*_tolerance(period)))
    confidence = (0.75*fraction + 0.25*lead) * density * min(1, support/5)
    return winner, float(confidence), regular


def _evidence(times, down, duration, period):
    phase = _phase(times, period)
    good = np.abs(_wrap(times - phase, period)) <= _tolerance(period)
    indices = np.minimum(5, (6*times/duration).astype(int))
    counts = np.bincount(indices, minlength=6)
    hits = np.bincount(indices[good], minlength=6)
    regions = int(np.sum((hits >= np.maximum(4, counts*0.66)) & (hits >= 0.40*duration/(6*period))))
    adjacent = float(np.mean(np.abs(np.diff(times) - period) <= 1.65*_tolerance(period)))
    support = float(good.mean())
    span = float(np.ptp(times[good]) / duration) if good.any() else 0.0
    _, bars, regular = _bars(down, duration, period, phase)
    score = 0.50*support + 0.26*adjacent + 0.14*bars + 0.10*regions/6
    strong = support >= 0.80 and span >= 0.70 and regions >= 4 and adjacent >= 0.68
    return dict(period=period, phase=phase, support=support, adjacent=adjacent, span=span,
                regions=regions, bars=bars, regular=regular, score=score, strong=strong)


def _covered_bars(times, down, duration, fit):
    """Verify predicted beat slots, not just the fraction of detections in time.

    Extra pickups can lower the pulse score and spurious downbeats can break
    otherwise consistent bar intervals. Conversely, sparse detections can all
    agree with the wrong grid. Count each expected position at most once.
    """
    if (fit["regions"] < 6 or fit["span"] < .90 or fit["support"] < .85
            or fit["adjacent"] < .85 or fit["bars"] < .75 or fit["regular"] < .65):
        return False
    period, phase = fit["period"], fit["phase"]
    winner, _, _ = _bars(down, duration, period, phase)
    if winner is None:
        return False
    first = phase + winner*period
    count = int((duration-first)/(4*period))
    if count < 24:
        return False
    tolerance = min(.040, .10*period)

    def heard(events, expected):
        idx = np.searchsorted(events, expected-tolerance)
        return np.append(events, np.inf)[idx] <= expected+tolerance

    slots = first + np.arange(count*4).reshape(count, 4)*period
    beats = heard(times, slots)
    # Require the downbeat to be observed in both streams and at least
    # two other pulses within that same bar. Reject holes in any sixth.
    bars = heard(down, slots[:, 0]) & beats[:, 0] & (beats.sum(axis=1) >= 3)
    return (beats.mean() >= .90 and bars.mean() >= .85
            and all(part.mean() >= .60 for part in np.array_split(bars, 6)))


def _mixed_octaves(times, down, duration, slow):
    """A tracker may alternate between two beats and four beats per bar.

    Prefer the faster interpretation only if complete bars at that speed
    actually occur. Missing detections on a slow track, extra hi-hats, or
    downbeats unrelated to the added pulses are insufficient.
    """
    period = slow["period"]/2
    if (not 96 <= 60/period <= 184 or len(times)<128 or len(down)<32 or
            slow["regions"]<6 or slow["span"]<.90 or slow["bars"]<.75):
        return None
    fast = _evidence(times,down,duration,period)
    phase = fast["phase"]
    winner,confidence,_ = _bars(down,duration,period,phase)
    if (winner is None or confidence<.68 or fast["support"]<.985 or fast["regions"]<6
            or fast["span"]<.90 or not .10<=fast["adjacent"]<=.40):
        return None
    origin = phase+winner*period
    tolerance = min(.040,.10*period)

    def slots(events):
        positions = np.rint((events-origin)/period).astype(int)
        residual = np.abs(events-origin-positions*period)
        return positions[residual<=tolerance]

    pulses, accents = slots(times), slots(down)
    if (len(pulses)<.98*len(times) or len(accents)<.97*len(down) or
            np.mean(np.isin(np.diff(pulses),[1,2]))<.985 or
            np.mean(np.isin(np.diff(accents),[4,8]))<.97 or
            np.mean(accents%4==0)<.98):
        return None
    # A common half-time pulse must run all the way through, including
    # the faster sections. Count each real observation at most once.
    count = int((duration-origin)/(4*period))
    if count<48:
        return None
    bars = np.arange(count)*4
    heard = np.isin(bars[:,None]+np.arange(4),pulses)
    if any(part.mean()<.94 for part in np.array_split(heard[:,::2],6)):
        return None
    complete = heard.all(axis=1)
    fast_bars = complete & np.isin(bars,accents) & np.isin(bars+4,accents)
    if complete.sum()<6 or fast_bars.sum()<4 or not np.any(fast_bars[:-1] & fast_bars[1:]):
        return None
    return dict(fast,strong=True)


def _choose(times, down, duration, native):
    fixed = _evidence(times, down, duration, native) if native else None
    trials = [_evidence(times, down, duration, _refine(times, seed))
              for seed in _seeds(times, native)]
    if not trials:
        return fixed
    best = max(trials, key=lambda item: item["score"])
    if not best["strong"]:
        return fixed
    # A pulse can match every other line of a faster grid perfectly.
    # Adjacent beat intervals, actual four-beat bar spacing, and coverage
    # across time must agree before changing the perceived tempo.
    decisive = (best["regions"] >= 5 and best["span"] >= 0.80 and best["support"] >= 0.88
                and best["adjacent"] >= 0.82 and best["bars"] >= 0.74 and best["regular"] >= 0.70)
    if not native:
        overwhelming = (decisive and len(times) >= 64 and best["support"] >= 0.95
                        and best["adjacent"] >= 0.90 and best["bars"] >= 0.85)
        if overwhelming or (best["support"] >= .90 and best["adjacent"] >= .90
                            and _covered_bars(times, down, duration, best)):
            return best
        return _mixed_octaves(times,down,duration,best)
    if abs(best["period"]/native - 1) > 0.015:
        pulse_gain = best["support"] > fixed["support"] + 0.25
        interval_gain = best["adjacent"] > fixed["adjacent"] + 0.32
        if decisive and (pulse_gain or interval_gain):
            return best
        # Preserve the strict octave test above. A different subdivision
        # must beat the native tempo on both timing and adjacent intervals.
        ratio = max(native/best["period"], best["period"]/native)
        if (abs(ratio-2) > .05 and pulse_gain and interval_gain
                and _covered_bars(times, down, duration, best)):
            return best
        return fixed
    # Prefer the native clock at sub-frame accuracy. Correct cumulative
    # drift only when most of the track supports a better tempo.
    return best if best["support"] > fixed["support"] + 0.10 and best["bars"] >= 0.50 else fixed


def fit_grid(beats, downbeats, duration, native_bpm, native_grid):
    """Fit a deck clock in seconds. Zero BPM means no reliable fixed grid."""
    times = np.asarray(beats, dtype=float)
    down = np.asarray(downbeats, dtype=float)
    native = 60 / native_bpm if native_bpm else 0.0
    chosen = _choose(times, down, duration, native) if len(times) >= 32 and np.ptp(times) >= 15 else None
    if chosen is None and not native:
        return dict(bpm=0.0, grid=0.0, agreement=0.0, confidence=0.0)
    period = chosen["period"] if chosen else native
    origin = native_grid if native else 0.0
    phase = origin % period
    if chosen:
        offset = float(_wrap(chosen["phase"] - phase, period))
        reliable_shift = chosen["strong"] and chosen["bars"] >= 0.50
        if period != native or (abs(offset) > 0.022 and reliable_shift):
            phase = chosen["phase"]
    agreement = float(np.mean(np.abs(_wrap(times - phase, period)) <= _tolerance(period))) if len(times) else 0.0
    winner, confidence, _ = _bars(down, duration, period, phase)
    if winner is None or not chosen or agreement < 0.70 or chosen["regions"] < 4:
        winner = round((origin - phase)/period) % 4
        confidence = 0.0
    grid = (phase + winner*period) % (4*period)
    bpm = float(native_bpm if period == native else 60/period)
    return dict(bpm=bpm, grid=float(grid), agreement=round(agreement, 6),
                confidence=round(confidence * min(1, agreement/0.90), 6))


def _key(file):
    return hashlib.sha256(str(file).encode("utf-8")).hexdigest()


def _number(value):
    return type(value) in (int, float) and math.isfinite(value)


def _inputs(file, root):
    key = _key(file)
    stat = file.stat()
    raw = (root / "beat-analysis" / (key + ".json")).read_bytes()
    pulse = json.loads(raw)
    native = plistlib.loads((root / "analysis-v1" / (key + ".plist")).read_bytes())
    frames = pulse["frames"]
    if (pulse.get("version") != 1 or pulse.get("size") != stat.st_size
            or pulse.get("modified") != stat.st_mtime or type(frames) is not int or frames <= 0
            or not isinstance(pulse.get("weights"), str) or len(bytes.fromhex(pulse["weights"])) != 32):
        raise ValueError("Stale or incomplete neural beat cache")
    duration = frames / RATE
    for name in ("beats", "downbeats"):
        values = pulse[name]
        if (not isinstance(values, list) or len(values) > duration * 25 + 10
                or not all(_number(x) and 0 <= x < duration for x in values)
                or any(b <= a for a, b in zip(values, values[1:]))):
            raise ValueError("Invalid " + name)
    size, _, modified = native["stamp"].partition("-")
    bpm, grid = native["bpm"], native["grid"]
    # Foundation's timestamp passes through its 2001 epoch. Allow just
    # enough latitude for conversion between two double-precision clocks.
    if (int(size) != stat.st_size or not math.isclose(float(modified), stat.st_mtime,
                                                      rel_tol=0, abs_tol=1e-6)
            or native["frames"] != frames or not _number(bpm) or not _number(grid)
            or not (bpm == 0 or 25 <= bpm <= 240) or not 0 <= grid < duration):
        raise ValueError("Stale or invalid native analysis")
    identity = dict(version=1, algorithm=REVISION, frames=frames, modified=stat.st_mtime,
                    size=stat.st_size, nativeBpm=bpm, nativeGrid=grid, nativeStamp=native["stamp"],
                    beatDigest=hashlib.sha256(raw).hexdigest())
    return identity, pulse


def _point_digest(points):
    packed = json.dumps(points, sort_keys=True, separators=(",", ":"), allow_nan=False)
    return hashlib.sha256(packed.encode("utf-8")).hexdigest()


def _validate(row, expected):
    if not isinstance(row, dict) or any(row.get(k) != v for k, v in expected.items()):
        raise ValueError("Outdated grid or source inputs")
    duration = row["frames"] / RATE
    period = 240 / row["bpm"] if row["bpm"] else 0.0
    if not (0 <= row["agreement"] <= 1 and 0 <= row["confidence"] <= 1
            and (0 <= row["grid"] < period if period else row["grid"] == 0)):
        raise ValueError("Invalid fitted phase")
    points = row.get("points")
    if (not isinstance(points, list) or (not period and points)
            or row.get("pointsDigest") != _point_digest(points)):
        raise ValueError("Missing or damaged phrase points")
    previous = -1
    for point in points:
        at = point["at"]
        if (not _number(at) or not previous < at < duration or at < 0
                or abs(_wrap(at - row["grid"], period)) > 1e-5):
            raise ValueError("Switch point is off the bar grid")
        for name in ("novelty", "salience", "period", "bass", "rise"):
            low = -1 if name == "rise" else 0
            if not _number(point[name]) or not low <= point[name] <= 1:
                raise ValueError("Invalid switch-point feature " + name)
        previous = at


def _switches(file, row):
    # Keep the cache inspector, tests and verifier free of decoder imports.
    from isolate import original
    import soxr
    from switch_points import switch_points

    mono = original(file).mean(0).numpy()
    if len(mono) != row["frames"]:
        raise ValueError("Decoded audio length disagrees with beat cache")
    reduced = soxr.resample(mono, RATE, 22050)
    return switch_points(reduced, 22050, row["bpm"], row["grid"], row["downbeats"])


def _prepare(file, verify, root):
    identity, pulse = _inputs(file, root)
    fit = fit_grid(pulse["beats"], pulse["downbeats"], identity["frames"] / RATE,
                   identity["nativeBpm"], identity["nativeGrid"])
    expected = dict(identity, **fit, beats=pulse["beats"], downbeats=pulse["downbeats"])
    target = root / "phrases" / (_key(file) + ".json")
    try:
        _validate(json.loads(target.read_text()), expected)
        return "cached"
    except (OSError, ValueError, TypeError, KeyError):
        if verify:
            raise
    points = _switches(file, expected) if fit["bpm"] else []
    result = dict(expected, points=points, pointsDigest=_point_digest(points))
    _validate(result, expected)
    target.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=target.parent) as tmp:
        staged = Path(tmp) / "record"
        staged.write_text(json.dumps(result, separators=(",", ":"), allow_nan=False))
        if _inputs(file, root)[0] != identity:
            raise ValueError("Source or beat analysis changed during phrase preparation")
        staged.replace(target)
    return "generated"


def analyze_tracks(found, verify):
    """Called by beat_analysis.run after pulse inference, in the same worker."""
    from prepare_stems import wait_for_booth

    selected = list(dict.fromkeys(Path(p) for p in found))
    report = dict(total=len(selected), generated=0, cached=0, failures=[])
    for index, file in enumerate(selected):
        if not wait_for_booth(BUILD / "beat-analysis"):
            report["failures"].extend(p.name for p in selected[index:])
            report["paused"] = True
            break
        try:
            status = _prepare(file, verify, BUILD)
            report[status] += 1
        except Exception as exc:
            print(f"Phrase analysis skipped {file.name}: {exc}", flush=True)
            report["failures"].append(file.name)
    return report
