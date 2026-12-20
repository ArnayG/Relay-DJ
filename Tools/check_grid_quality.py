"""Audit the local timing evidence without opening audio or starting models.

Run .build/stems/bin/python -B Tools/check_grid_quality.py [--all] [--json].
The report goes to stdout. Pending analysis is normal during import. A warning
indicates model disagreement or poor coverage, not a human-verified wrong cue.
"""
import argparse
from collections import Counter
from hashlib import sha256
import io
import json
from pathlib import Path
import sys
import zipfile

import numpy as np


ROOT = Path(__file__).resolve().parents[1] / ".build"


def nearest(events, targets):
    """Signed residuals in seconds. Positive means the event follows the target."""
    targets = np.asarray(targets, dtype=float)
    if len(events) == 0:
        return np.full_like(targets, np.inf)
    idx = np.searchsorted(events, targets)
    left = events[np.maximum(idx-1, 0)] - targets
    right = events[np.minimum(idx, len(events)-1)] - targets
    return np.where(abs(left) <= abs(right), left, right)


def clock(beats, origin, period):
    """Distinguish a consistent phase shift from drift and metrical aliases."""
    if len(beats) < 16:
        return "sparse", None
    intervals = np.diff(beats)/period
    # A detector that marks alternate beats can score 100% on phase alone.
    for ratio, name in ((2, "half-tempo pulses"), (.5, "double-tempo pulses")):
        if np.mean(abs(intervals/ratio-1) < .14) >= .65:
            return name, None
    offset = (beats-origin+period/2) % period - period/2
    tol = min(.060, .11*period)
    if np.mean(abs(intervals-1) < .14) < .65:
        return "irregular", None
    if np.mean(abs(offset) <= tol) >= .70:
        return "stable", None
    angle = 2*np.pi*offset/period
    shift = np.arctan2(np.sin(angle).mean(), np.cos(angle).mean())*period/(2*np.pi)
    aligned = abs((offset-shift+period/2) % period-period/2) <= tol
    if aligned.mean() > .85 and abs(shift) > tol:
        return "phase offset", round(shift*1000)
    return "drift", None


def windows(beats, pivots, period, half=8):
    """Check actual expected beat positions on each side of a proposed switch.

    Match at most one tick per slot. Require evidence in both halves, then
    check accumulated phase error between the first and last quarters.
    """
    slots = np.arange(-half, half+1)*period
    error = nearest(beats, np.asarray(pivots)[:, None] + slots)
    good = abs(error) <= min(.055, .12*period)
    left = good[:, :half].sum(axis=1)
    right = good[:, -half:].sum(axis=1)
    # Separate absent pulse data from plentiful but mistimed detections.
    centers = np.asarray(pivots)
    count = (np.searchsorted(beats, centers+half*period+.060, side="right")
             - np.searchsorted(beats, centers-half*period-.060))
    sparse = count < half*.60
    width = half//2
    def side(part):
        e = error[:, part]
        usable = abs(e) < .25*period
        n = usable.sum(axis=1)
        mean = np.where(usable, e, 0.).sum(axis=1)/np.maximum(n, 1)
        return n >= width/2, mean
    first, before = side(slice(None, width))
    last, after = side(slice(-width, None))
    passed = ((np.minimum(left, right) >= half*.625) & first & last
              & (abs(before-after) <= .040))
    return passed, sparse


def peaks(downbeat):
    # AIO's downbeat detector is quantized to 10 ms. Keep distinct local
    # maxima. An absent peak is not a vote for a different beat.
    x = np.asarray(downbeat, dtype=float).reshape(-1)
    if not np.isfinite(x).all():
        raise ValueError("nonfinite downbeat probability")
    mask = (x[1:-1] > x[:-2]) & (x[1:-1] >= x[2:]) & (x[1:-1] >= .16)
    return (np.flatnonzero(mask)+1)/100.


def landing(at, pulses, bars, aio):
    """Require local corroboration before suggesting a replacement time."""
    tick, down = [float(nearest(events, at)) for events in (pulses, bars)]
    model = float(nearest(aio, at)) if aio is not None else np.inf
    errors = dict(beat_ms=tick, downbeat_ms=down, section_model_ms=model)
    result = {k: round(v*1000) if np.isfinite(v) else None for k, v in errors.items()}
    if abs(tick) <= .055 and min(abs(down), abs(model)) <= .065:
        result["landing"] = "supported"
    elif (abs(tick) <= .150 and abs(tick) > .055
          and min(abs(tick-model), abs(tick-down)) <= .045):
        result.update(landing="check attack", nearby_beat_s=round(at+tick, 3))
    elif abs(down) > .120 and abs(model) > .120 and len(bars) and aio is not None and len(aio):
        result["landing"] = "no local bar support"
    elif abs(tick) > .065:
        result["landing"] = "off pulse"
    else:
        result["landing"] = "uncertain bar"
    return result


def analyze(fit, bank, drop, aio):
    bpm, grid = fit["bpm"], fit["grid"]
    result = dict(bpm=round(bpm, 3), agreement=round(fit["agreement"], 3),
                  bar_confidence=round(fit["confidence"], 3))
    if bpm == 0:
        return dict(result, clock="free time", action="avoid sync")
    if not 25 <= bpm <= 240 or not 0 <= grid < 240/bpm:
        raise ValueError("invalid tempo")
    period = 60/bpm
    duration = fit["frames"]/44100
    ticks, bars = (np.asarray(fit[k], dtype=float) for k in ("beats", "downbeats"))
    for seq in (ticks, bars):
        if len(seq) and (not np.isfinite(seq).all() or seq[0] < 0 or seq[-1] >= duration
                         or np.any(np.diff(seq) <= 0)):
            raise ValueError("invalid pulse timestamps")
    status, shift = clock(ticks, grid, period)
    result["clock"] = status
    if shift is not None:
        result["phase_shift_ms"] = shift
    pivots = [p["at"] for p in fit["points"] if 8*period <= p["at"] < duration-8*period]
    if pivots:
        valid, sparse = windows(ticks, pivots, period)
        result.update(switches=len(pivots), supported=int(valid.sum()),
                      sparse_s=[round(t, 3) for t, flag in zip(pivots, sparse) if flag])
    # A cue bank can be one preparation pass behind the fitted clock. Never
    # attribute legacy pads to a landing that did not exist when they were set.
    current = bank.get("bpm") == bpm and bank.get("grid") == grid
    if drop and drop.get("at") is not None:
        idx = bank.get("drop")
        current = (current and idx in range(4)
                   and abs(bank["points"][idx]-drop["at"]) <= .001)
        at = drop["at"]
        result.update(kind=drop["kind"], at=at, **landing(at, ticks, bars, aio))
        result["blend_beats"] = 0
        for half in (8, 16, 32):
            if at < half*period or at > duration-half*period:
                break
            if not windows(ticks, [at], period, half)[0][0]:
                break
            result["blend_beats"] = half*2
    elif drop:
        current = current and bank.get("drop") is None
    if not current:
        result["bank"] = "refresh"
    else:
        points = np.asarray(bank["points"])
        if (len(points) != 8 or not np.isfinite(points).all() or np.any(np.diff(points) <= 0)
                or points[0] < 0 or points[-1] >= duration):
            raise ValueError("invalid auto pad times")
        if points[0] > duration*.30:
            result["first_pad_fraction"] = round(points[0]/duration, 3)
        if bank["bars"]:
            # Ignore cue points outside the model's measured span.
            test = points[(points >= ticks[0]) & (points <= ticks[-1])] if len(ticks) else []
            result["off_pulse_pads"] = int(np.sum(abs(nearest(ticks, test)) > .075))
    if result.get("landing", "supported") != "supported":
        action = "review cue"
    elif result.get("blend_beats") == 0:
        action = "echo or cut at cue"
    elif shift is not None:
        action = "recheck phase"
    elif status != "stable" or result.get("off_pulse_pads", 0) >= 2:
        action = "verify local pulse"
    elif result.get("sparse_s"):
        action = "avoid sparse switches"
    elif "first_pad_fraction" in result:
        action = "review late bank"
    else:
        action = "ok"
    return dict(result, action=action)


def audit(root, path, bank):
    key = sha256(str(path).encode()).hexdigest()
    def source(folder, suffix=".json"):
        return root/folder/(key+suffix)
    def load(folder):
        return json.loads(source(folder).read_bytes())
    if not source("phrases").is_file():
        return dict(action="pending", reason="phrases")
    stat = path.stat()
    fit = load("phrases")
    if (fit["size"] != stat.st_size or abs(fit["modified"]-stat.st_mtime) > .000001
            or sha256(source("beat-analysis").read_bytes()).hexdigest() != fit["beatDigest"]):
        return dict(action="refresh", reason="phrase source changed")
    section = None
    if source("sections").is_file():
        section = load("sections")
        if (section["file"] != key or section["size"] != stat.st_size
                or section["frames"] != fit["frames"] or section["modified"] != stat.st_mtime):
            return dict(action="refresh", reason="section source changed")
    drop, aio = None, None
    if section and source("drops").is_file():
        drop = load("drops")
        if (drop["file"] != key or drop["sectionDigest"] != section["digest"]
                or any(drop[k] != fit[k] for k in ("frames", "bpm", "grid", "beatDigest"))):
            return dict(action="refresh", reason="landing inputs changed")
        if drop.get("at") is not None:
            payload = source("sections", ".npz").read_bytes()
            if sha256(payload).hexdigest() != section["digest"]:
                return dict(action="refresh", reason="section data changed")
            with np.load(io.BytesIO(payload), allow_pickle=False) as data:
                aio = peaks(data["downbeat"])
    result = analyze(fit, bank, drop, aio)
    result["stage"] = "landing" if drop else "sections" if section else "phrases"
    return result


def self_test():
    beats = np.arange(0., 180., .5)
    assert clock(beats, 0., .5)[0] == "stable"
    assert clock(beats, .12, .5) == ("phase offset", -120)
    assert clock(beats[::2], 0., .5)[0] == "half-tempo pulses"
    assert clock(beats, 0., 1.)[0] == "double-tempo pulses"
    assert clock(beats + np.linspace(0., .48, len(beats)), 0., .5)[0] == "drift"
    valid, sparse = windows(beats[(beats < 50) | (beats >= 59)], [20, 54, 59], .5)
    assert valid.tolist() == [True, False, False]
    assert sparse.tolist() == [False, True, False]
    assert landing(40.09, beats, beats[::4], beats[::4])["nearby_beat_s"] == 40.
    assert landing(41, beats, beats[::4], beats[::4])["landing"] == "no local bar support"
    assert landing(41, beats, beats[::4], beats[2::4])["landing"] == "supported"
    assert landing(41, beats, beats[::4], None)["landing"] == "uncertain bar"
    print("Grid, alias, sparse overlap and local cue checks passed")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=ROOT, help="Path to the analysis directory")
    parser.add_argument("--contains", action="append", default=[], help="Filter by filename")
    parser.add_argument("--json", action="store_true", help="Output full machine-readable results")
    parser.add_argument("--all", action="store_true", help="Show recordings passing all checks")
    parser.add_argument("--self-test", action="store_true", help="Test synthetic fixtures only")
    args = parser.parse_args()
    if args.self_test:
        self_test()
        return 0
    rows = []
    for name, bank in sorted(json.loads((args.root/"hot-cues.json").read_bytes()).items()):
        path = Path(name)
        if not path.is_absolute() or (args.contains and not any(
                part.casefold() in path.name.casefold() for part in args.contains)):
            continue
        try:
            row = audit(args.root, path, bank)
        except (ValueError, KeyError, TypeError, OSError, IndexError, zipfile.BadZipFile) as exc:
            row = dict(action="error", reason=str(exc))
        rows.append(dict(file=path.name, **row))
    summary = dict(files=len(rows))
    for key in ("action", "clock", "stage", "landing", "bank"):
        summary[key] = dict(Counter(r[key] for r in rows if key in r))
    summary["sparse_switches"] = sum(len(r.get("sparse_s", [])) for r in rows)
    if args.json:
        print(json.dumps(dict(summary=summary, tracks=rows), ensure_ascii=False, allow_nan=False))
    else:
        for row in rows:
            if args.all or row["action"] != "ok":
                detail = [row["file"], row["action"], row.get("reason", row.get("clock"))]
                if "phase_shift_ms" in row:
                    detail.append(f"phase {row['phase_shift_ms']:+d} ms")
                if "landing" in row:
                    detail.append(f"{row['kind']} {row['at']} s ({row['landing']})")
                if "nearby_beat_s" in row:
                    detail.append(f"check {row['nearby_beat_s']} s")
                if row.get("sparse_s"):
                    detail.append("sparse " + str(row["sparse_s"]))
                print(" | ".join(detail))
        print(json.dumps(summary, indent=2))
    return int(bool(summary["action"].get("error")) or not rows)


if __name__ == "__main__":
    sys.exit(main())
