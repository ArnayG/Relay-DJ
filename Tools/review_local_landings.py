#!/usr/bin/env python3
"""Review cue candidates without changing grids, pads, models or song data.

.build/form/bin/python -B Tools/review_local_landings.py --audio
Add --json for a machine-readable report or --all to include confident cues.
A local period is evidence only around the marker. Never apply it to the song.
"""
import argparse
from collections import Counter
import hashlib
import json
import os
from pathlib import Path
import sys

sys.dont_write_bytecode = True
for var in ("OMP_NUM_THREADS", "OPENBLAS_NUM_THREADS", "MKL_NUM_THREADS",
            "VECLIB_MAXIMUM_THREADS", "NUMEXPR_NUM_THREADS"):
    os.environ[var] = "1"
import numpy as np
from check_grid_quality import nearest, peaks
from landing import joint_bars, local_choice, local_candidates, local_pulse, measure
from landing import BUILD, SECTION, DROPS, LABELS, key, read_inputs
import phrase_analysis as timing


def direct(path, frames, period, at):
    """Inspect only three short, bounded, stereo windows on disk."""
    import soundfile as sf
    lanes = []
    for which in ("bass", "drums", "vocals"):
        suffix = ".wav" if which == "vocals" else f".{which}.wav"
        folder = "stems-audio" if which == "vocals" else "bass-audio"
        start = max(0, int((at-8*period)*44100)-2)
        end = min(frames, int((at+8*period)*44100)+3)
        with sf.SoundFile(BUILD/folder/(path.name+suffix), mode="r") as f:
            if (f.channels, f.samplerate, f.frames) != (2, 44100, frames):
                raise ValueError("stale or mismatched stem")
            f.seek(start)
            block = f.read(end-start, dtype="float32")
            if len(block) != end-start or not np.all(np.isfinite(block)):
                raise ValueError("short or invalid stem")
            lanes.append((block, 1, 44100, start))
    pre, hit, post, tail = measure(lanes, period, at)
    return {name: dict(before_dbfs=round(float(pre[i]), 1),
                       attack_dbfs=round(float(hit[i]), 1),
                       after_dbfs=round(float(post[i]), 1),
                       tail_dbfs=round(float(tail[i]), 1),
                       change_db=round(float(post[i]-pre[i]), 1))
            for i, name in enumerate(("bass", "drums", "vocals"))}


def inspect(path, fit, meta, data, current, listen):
    beats, bars = (np.asarray(fit[k], dtype=float) for k in ("beats", "downbeats"))
    model = peaks(data["downbeat"])
    indices, spacings, six = joint_bars(beats, bars, model)
    duration = fit["frames"]/44100
    summary = dict(deck_bpm=round(fit["bpm"], 3), agreement=round(fit["agreement"], 3),
                   joint_bars=len(indices), stride_counts=spacings.most_common(4))
    if not fit["bpm"] and len(beats) >= 32:
        trials = [timing._evidence(beats, bars, duration, timing._refine(beats, seed))
                  for seed in timing._seeds(beats, None)]
        if trials:
            best = max(trials, key=lambda t:t["score"])
            summary["rejected_fit"] = dict(bpm=round(60/best["period"], 3),
                pulse=round(best["support"], 3), adjacent=round(best["adjacent"], 3),
                bars=round(best["bars"], 3), regions=best["regions"])
    times = beats[indices]
    existing = current.get("at")
    if existing is not None:
        summary["existing_joint"] = bool(abs(nearest(times, existing)) <= .040)
        i = int(np.searchsorted(beats, existing-.04))
        summary["existing_pulse_run"] = bool(i < len(beats) and abs(beats[i]-existing) <= .04
                                                and local_pulse(beats, i))
        # A doubled detector rate or a single extra tick can fail the strict
        # consecutive-pulse test while the actual playback clock is excellent.
        # Check each expected slot before flagging a cue for a timing review.
        if fit["bpm"] > 0:
            step = 60/fit["bpm"]
            residual = abs(nearest(beats, existing+step*np.arange(1, 9)))
            on_time = residual <= min(.055, .12*step)
            half_time = bool(np.all(on_time[1::2]) and not np.any(on_time[::2]))
            occupied = int(on_time.sum())
            summary.update(next_deck_slots=occupied, half_time=half_time,
                           check_for_drift=occupied<6 and not half_time)
            if listen and not (summary["existing_joint"] or summary["existing_pulse_run"]):
                summary["existing_stem_audio"]=direct(path,fit["frames"],step,existing)
    rows = local_candidates(data, meta["parts"], fit)
    chosen = local_choice(rows)
    if chosen and existing is None:
        summary["proposed"] = dict(kind=chosen["kind"], at=chosen["at"])
    # Keep a first band entry distinct from a drop and a vocal hook. Never
    # label a vocal chorus a beat drop just to fill an empty cue pad.
    options = []
    for category in ("drop","entry","hook"):
        choices=[r for r in rows if r["kind"]==category]
        if choices:
            best = min(choices,key=lambda r:r["at"]) if category=="hook" else max(choices, key=lambda r:r["rank"])
            if chosen and chosen["kind"]==category:
                best = chosen
            period = best.pop("period")
            del best["rank"]
            if listen:
                best["stem_audio"] = direct(path, fit["frames"], period, best["at"])
            options.append(best)
    summary.update(options=options, meter_warning=bool(six))
    return summary


def review(path, every, audio):
    digest = key(path)
    target = DROPS/(digest+".json")
    if not (SECTION/(digest+".json")).exists():
        return dict(status="sections pending")
    meta, fit = read_inputs(path)
    cached = json.loads(target.read_bytes()) if target.exists() else {}
    if not fit.get("beatDigest"):
        return dict(status="clock pending")
    if cached and any(cached[k] != x for k,x in [
        ("sectionDigest",meta["digest"]),("beatDigest",fit["beatDigest"]),
        ("grid",fit["grid"]),("bpm",fit["bpm"])]):
        return dict(status="stale cue")
    if not cached:
        return dict(status="cue pending")
    if not every and cached["score"]>=.60 and fit["agreement"]>=.48:
        return dict(status="outside review")
    if hashlib.sha256((BUILD/"beat-analysis"/(digest+".json")).read_bytes()).hexdigest()!=fit["beatDigest"]:
        raise ValueError("stale beats")
    archive = SECTION/(digest+".npz")
    if hashlib.sha256(archive.read_bytes()).hexdigest()!=meta["digest"]:
        raise ValueError("stale sections")
    with np.load(archive, allow_pickle=False) as files:
        data={k:files[k] for k in files.files}
    if data["labels"].tolist()!=LABELS or not all(np.isfinite(v).all() for k,v in data.items() if k!="labels"):
        raise ValueError("bad model data")
    status = "free time" if not fit["bpm"] else ("unmarked" if cached["at"] is None else "review")
    return dict(status=status, current={k:cached[k] for k in ("at","kind","score")},
                **inspect(path,fit,meta,data,cached,audio))


if __name__=="__main__":
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("--audio",action="store_true",help="read short WAV stem windows around proposals")
    p.add_argument("--json",action="store_true")
    p.add_argument("--all",action="store_true")
    p.add_argument("contains",nargs="*",help="optional filename substrings")
    opt=p.parse_args()
    results=[]
    for name in sorted(json.loads((BUILD/"hot-cues.json").read_bytes())):
        track=Path(name)
        if not track.is_absolute() or not track.is_file():
            continue
        if opt.contains and not any(s.casefold() in track.name.casefold() for s in opt.contains):
            continue
        try:
            row=review(track,opt.all,opt.audio)
        except (OSError, KeyError, ValueError, RuntimeError, EOFError) as exc:
            row=dict(status="unavailable",reason=str(exc))
        results.append(dict(file=track.name,**row))
    totals=Counter(r["status"] for r in results)
    if opt.json:
        print(json.dumps(dict(counts=totals,tracks=results),indent=2,allow_nan=False))
    else:
        print(dict(totals))
        for row in results:
            if row["status"]=="outside review":
                continue
            print(row["file"],"•",row["status"],"•",row.get("reason",""))
            if row.get("meter_warning"):
                print("   Repeated six-pulse intervals. Review meter before attempting a beat mix.")
            if row.get("proposed"):
                print("   Selected local cue",row["proposed"]["kind"],row["proposed"]["at"],"s")
            if row.get("half_time"):
                print("   Every second deck beat matches. Verify subdivision before adjusting tempo.")
            if row.get("check_for_drift"):
                print("   Existing cue at",row["current"]["at"],"s matches",
                      row["next_deck_slots"],"of the next 8 deck beats. Check before syncing.")
            for c in row.get("options",[]):
                print("  ",c["kind"],c["at"],"s",c["section"],"• next",c["next_beats"],
                      "beats ±",c["max_error_ms"],"ms • change in dB",c["rise_db"])
                if "stem_audio" in c:
                    print("    Stereo after cue in dBFS", {k:v["after_dbfs"] for k,v in c["stem_audio"].items()})
    sys.exit(int(totals["unavailable"]>0))
