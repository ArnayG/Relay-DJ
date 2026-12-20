"""Find optional later drops without moving a single pad or starting any models.

Run after landing and the native cue-bank refresh. By default stdout is JSON.
  .build/form/bin/python -B Tools/drop_alternates.py --examples
  .build/form/bin/python -B Tools/drop_alternates.py --output <new-or-prior-report.json>
  .build/form/bin/python -B Tools/drop_alternates.py --schema

Each pick identifies the original prepared recording, clock, marker and bank.
Check those fields before offering it. Times and the positive offset from
originalAt are seconds in the recording, independent of deck speed. A pick
is an optional preview target, never permission to edit the primary marker.
Neither the source file path nor music/lyrics are included in the report.
"""
import argparse
from collections import Counter
import hashlib
import json
import os
from pathlib import Path
import sys
import tempfile
import zipfile

sys.dont_write_bytecode = True
for var in ("OMP_NUM_THREADS", "OPENBLAS_NUM_THREADS", "MKL_NUM_THREADS",
            "VECLIB_MAXIMUM_THREADS", "NUMEXPR_NUM_THREADS"):
    os.environ[var] = "1"

import numpy as np
import soundfile as sf

from check_grid_quality import nearest, peaks
from landing import BUILD, DROPS, SECTION, key, read_inputs

RATE = 44100
VERSION = 1
PURPOSE = "secondary_drop_choices"
CHANNELS = ("drums", "bass", "vocals", "mix", "kick")
D, B, V, M, K, R = range(6)  # R combines the powers of drums and bass.
REASONS = ("stronger", "instrumental", "drums")


def require(condition):
    if not condition:
        raise ValueError("stale, missing or incompatible analysis")


def prepared(path, bank):
    """Verify revisions and read only the six required arrays, one file at a time."""
    digest = key(path)
    mark = json.loads((DROPS / (digest+".json")).read_bytes())
    meta, fit = read_inputs(path)
    require(mark["version"] == 1 and mark["rate"] == RATE and mark["file"] == digest
            and mark["frames"] == fit["frames"] and mark["size"] == fit["size"]
            and mark["modified"] == meta["modified"] == fit["modified"]
            and mark["sectionDigest"] == meta["digest"]
            and mark["beatDigest"] == fit["beatDigest"]
            and mark["bpm"] == fit["bpm"] == bank["bpm"]
            and mark["grid"] == fit["grid"] == bank["grid"]
            and bank["stamp"].startswith("4."+fit["nativeStamp"]+"v3.")
            and ".section1." in bank["stamp"])
    if mark["at"] is None:
        require(mark["kind"] == "none" and bank.get("drop") is None)
        return None
    require(mark["kind"] == bank["kind"] and 0 <= bank["drop"] < 4
            and abs(bank["points"][bank["drop"]]-mark["at"]) <= 1/RATE)
    beats = BUILD / "beat-analysis" / (digest+".json")
    src = SECTION / (digest+".npz")
    require(hashlib.sha256(beats.read_bytes()).hexdigest() == fit["beatDigest"]
            and hashlib.sha256(src.read_bytes()).hexdigest() == meta["digest"])
    with np.load(src, allow_pickle=False) as archive:
        data = {k:archive[k] for k in CHANNELS+("downbeat",)}
    for arr in data.values():
        require(arr.ndim == 1 and abs(len(arr)-fit["frames"]/441) < 2 and np.isfinite(arr).all())
    times, bars = [np.asarray(fit[k], dtype=float) for k in ("beats", "downbeats")]
    for arr in (times,bars):
        require(arr.ndim == 1 and len(arr) >= 2 and np.isfinite(arr).all() and (np.diff(arr)>0).all())
    return mark, fit, meta, data


def candidates(fit, parts, downbeat, at, step):
    """Insist on agreement with the deck AND a contiguous local 16-beat clock."""
    if not (35 <= fit["bpm"] <= 240 and fit["confidence"] >= .60 and fit["agreement"] >= .9):
        return []
    beats = np.asarray(fit["beats"])
    bars = np.asarray(fit["downbeats"])
    model = peaks(downbeat)
    joint = beats[(abs(nearest(bars,beats)) <= .045) & (abs(nearest(model,beats)) <= .050)]
    split = np.array([p["at"] for p in parts if p["name"] in ("chorus","inst","solo","verse")])
    end = fit["frames"]/RATE
    result = []
    for t in joint:
        if t < at + 16*step or t > end - 32*step or abs(nearest(split,t)) > .060:
            continue
        phase = abs((t-fit["grid"]+2*step) % (4*step) - 2*step)
        if phase > .040:
            continue
        i = np.searchsorted(beats,t)
        pulse = beats[i:i+17]-t
        if len(pulse) < 17:
            continue
        error = max(abs(pulse-step*np.arange(17)))
        votes = np.count_nonzero(abs(nearest(joint,t+4*step*np.arange(5))) <= .055)
        if error <= .045 and votes >= 4:
            result.append(dict(at=float(t), gridErrorMS=round(1000*phase),
                               maxBeatErrorMS=round(1000*error), jointBars=int(votes)))
    return result


def db(power):
    return 10*np.log10(np.maximum(power, 1e-12))


def read_levels(data, step, times):
    """Compare actual power in four separate bars with the eight beats preceding.

    This test ignores genre, song tags, the original scoring function and
    its time penalties. The prepared 10 ms envelopes are in tenths of dB.
    """
    lanes = np.stack([10.**(.01*data[k].astype(float)) for k in CHANNELS], axis=1)
    power = np.column_stack((lanes,lanes[:,D]+lanes[:,B]))
    sums = np.cumsum(np.pad(power,((1,0),(0,0))), axis=0)

    def window(start,end):
        i,j = [np.rint(100*x).astype(int).clip(0,len(power)) for x in (start,end)]
        require((j>i).all())
        return db((sums[j]-sums[i])/(j-i)[...,None])

    times = np.asarray(times)
    bars = times[:,None]+4*step*np.arange(5)
    post = window(bars[:,:4],bars[:,1:])
    body = np.median(post,axis=1)
    lift = body-window(times-8*step,times-.04)
    attack = window(times-.025,times+.14)
    beats = times[:,None]+step*np.arange(16)
    on = window(beats-.025,beats+.14)[:,:,K]
    off = window(beats-.4*step,beats-.1*step)[:,:,K]
    hits = (on >= body[:,M:M+1]-12) & (on >= off+3)
    return [dict(body=b, lift=l, bars=p, attack=a, hits=h)
            for b,l,p,a,h in zip(body,lift,post,attack,hits)]


def release(row):
    """Reject isolated attacks, quiet stems, fades and already-running loops."""
    b, l, h, a = (row[x] for x in ("body","lift","hits","attack"))
    return (h[0] and h.sum() >= 4 and h[::4].sum() >= 3
            and min(b[D],b[B]) >= b[M]-15 and a[K] >= b[M]-10 and a[D] >= b[M]-6
            and row["bars"][:,R].min() >= b[R]-3 and l[R] >= 4 and l[M] >= 2
            and max(l[K],l[D]) >= 3 and l[B] >= -2 and l[D] >= -1)


def reasons(old,new):
    """Use the same comparative gates on mono features and decoded stereo stems."""
    a,b = old["body"],new["body"]
    diff = b-a
    why = []
    if diff[R] >= 2.5 and diff[M] >= 1.5 and min(diff[B],diff[D]) >= 0:
        why.append("stronger")
    # A vocal pickup in bar four is allowed. Describe the *opening* only.
    bars = new["bars"][:3]
    if (a[V] >= a[R]-12 and (bars[:,V] <= bars[:,R]-20).all()
            and diff[V] <= -15 and diff[R] >= .5 and diff[M] >= 0 and min(diff[B],diff[D]) >= -1):
        why.append("instrumental")
    if (a[D] <= a[M]-20 and a[V] >= a[M]-14 and b[D] >= b[M]-10
            and diff[D] >= 12 and diff[R] >= 2.5 and diff[M] >= 0):
        why.append("drums")
    return why


def stereo(path, frames, at, step, row):
    """Recheck each proposal on bounded PCM slices, including stereo side energy.

    The full mix and low-passed kick remain the original measured envelopes.
    Stereo drum, bass, vocal and combined rhythm levels replace mono estimates.
    """
    bars = row["bars"].copy()
    launch = np.zeros(3)
    before = np.zeros(3)
    for lane, stem in enumerate(CHANNELS[:3]):
        folder,suffix = ("stems-audio",".wav") if stem=="vocals" else ("bass-audio","."+stem+".wav")
        with sf.SoundFile(BUILD/folder/(path.name+suffix), mode="r") as wave:
            require(wave.channels==2 and wave.samplerate==RATE and wave.frames==frames)

            def energy(left,right):
                start,stop = round(left*RATE),round(right*RATE)
                require(0 <= start < stop <= frames)
                wave.seek(start)
                samples = wave.read(stop-start, dtype="float32")
                require(len(samples)==stop-start and np.isfinite(samples).all())
                return np.mean(samples*samples, dtype=np.float64)

            before[lane] = energy(max(0,at-8*step),at-.04)
            launch[lane] = energy(at-.025,at+.14)
            for i in range(4):
                bars[i,lane] = db(energy(at+4*i*step,at+4*(i+1)*step))
    bars[:,R] = db(np.sum(10**(.1*bars[:,[D,B]]),axis=1))
    body = np.median(bars,axis=0)
    lift,attack = row["lift"].copy(),row["attack"].copy()
    attack[:3] = db(launch)
    lift[:3] = body[:3]-db(before)
    lift[R] = body[R]-db(before[D]+before[B])
    return dict(row, bars=bars, body=body, attack=attack, lift=lift)


def inspect(path,bank,stats):
    source = prepared(path,bank)
    if not source:
        stats["unmarked"] += 1
        return None
    mark,fit,meta,data = source
    at = mark["at"]
    step = 60/fit["bpm"] if fit["bpm"] else mark["localPeriod"]
    require(.25 <= step <= 1.8 and at >= 0 and at < fit["frames"]/RATE)
    options = candidates(fit,meta["parts"],data["downbeat"],at,step)
    old,*later = read_levels(data,step,[at]+[opt["at"] for opt in options])
    stats["markers"] += 1
    stats[mark["kind"]] += 1
    # A small average lift does not prove a false cue. A bass-only return
    # or a short pre-drop gap can be musically significant on its own.
    if mark["kind"]=="drop" and old["lift"][M]<1 and old["lift"][R]<1.5:
        stats["lowAverageLift"] += 1
    if options:
        stats["tracksWithLaterBar"] += 1
    # Only offer the earliest independently verified alternative. The
    # primary hook, entry or drop remains exactly where the DJ expects it.
    original = None
    for opt,row in zip(options,later):
        if not release(row):
            continue
        why = reasons(old,row)
        if not why:
            continue
        if original is None:
            original = stereo(path,fit["frames"],at,step,old)
        alternate = stereo(path,fit["frames"],opt["at"],step,row)
        why = [r for r in reasons(original,alternate) if r in why]
        if not why or not release(alternate):
            stats["rejectedStereo"] += 1
            continue
        delta = alternate["body"] - original["body"]
        evidence = dict(gridErrorMS=opt["gridErrorMS"], maxBeatErrorMS=opt["maxBeatErrorMS"],
                        jointBars=opt["jointBars"], kickHits=int(row["hits"].sum()),
                        rhythmRiseDB=round(float(alternate["lift"][R]),2),
                        mixRiseDB=round(float(alternate["lift"][M]),2))
        for k,i in (("drums",D),("bass",B),("vocals",V),("rhythm",R),("mix",M)):
            evidence[k+"DeltaDB"] = round(float(delta[i]),2)
        return dict(file=mark["file"], stamp=fit["nativeStamp"], bankStamp=bank["stamp"],
                    frames=fit["frames"], bpm=fit["bpm"], grid=fit["grid"],
                    beatDigest=fit["beatDigest"], sectionDigest=meta["digest"],
                    originalAt=at, originalKind=mark["kind"], at=opt["at"],
                    offset=round(opt["at"]-at,6), reasons=why, evidence=evidence)
    return None


def report(examples=False):
    stats = Counter()
    picks = []
    labels = {}
    library = json.loads((BUILD/"hot-cues.json").read_bytes())
    for source,bank in sorted(library.items()):
        path = Path(source)
        if not path.is_absolute():
            continue
        try:
            pick = inspect(path,bank,stats)
        except (ValueError, OSError, KeyError, TypeError, IndexError, RuntimeError,
                EOFError, zipfile.BadZipFile) as exc:
            stats["unavailable"] += 1
            print(f"Skipping {key(path)[:12]} ({type(exc).__name__})", file=sys.stderr)
            continue
        if pick:
            picks.append(pick)
            labels[pick["file"]] = path.name
    picks.sort(key=lambda p:p["file"])
    if examples:
        print(f'{len(picks)} secondary choices from {stats["markers"]} prepared markers', file=sys.stderr)
        for p in sorted(picks,key=lambda p:(-p["evidence"]["jointBars"],
                        p["evidence"]["maxBeatErrorMS"],p["file"]))[:5]:
            print(f'{labels[p["file"]]} | {p["originalKind"]} {p["originalAt"]:.2f}s'
                  f' → {p["at"]:.2f}s | {", ".join(p["reasons"])}',file=sys.stderr)
    return dict(version=VERSION, rate=RATE, purpose=PURPOSE, picks=picks, audit=dict(stats))


def atomic_report(target, data):
    """Write only to an explicit JSON destination, never over a different document."""
    if target.suffix != ".json" or target.is_symlink():
        raise ValueError("Use a regular .json output path")
    if target.exists():
        if not target.is_file():
            raise ValueError("Output is not a file")
        old = json.loads(target.read_bytes())
        if not isinstance(old,dict) or old.get("purpose") != PURPOSE:
            raise ValueError("Refusing to replace unrelated data")
    with tempfile.NamedTemporaryFile(dir=target.parent,delete=False) as f:
        tmp = Path(f.name)
        try:
            f.write(data)
            f.flush()
            os.fsync(f.fileno())
            f.close()
            os.replace(tmp,target)
        finally:
            tmp.unlink(missing_ok=True)


def schema():
    """JSON Schema for the optional report. No filenames, recordings or words."""
    def fields(values):
        return dict(type="object",properties=values,required=list(values),additionalProperties=False)

    number = dict(type="number")
    integer = dict(type="integer",minimum=0)
    digest = dict(type="string",pattern="^[0-9a-f]{64}$")
    text = dict(type="string",minLength=1)
    evidence = fields(dict(gridErrorMS=integer,maxBeatErrorMS=integer,jointBars=integer,
                           kickHits=integer,rhythmRiseDB=number,mixRiseDB=number,
                           drumsDeltaDB=number,bassDeltaDB=number,vocalsDeltaDB=number,
                           rhythmDeltaDB=number,mixDeltaDB=number))
    pick = fields(dict(file=digest,stamp=text,bankStamp=text,frames=integer,bpm=number,
                       grid=number,beatDigest=digest,sectionDigest=digest,
                       originalAt=number,originalKind=dict(enum=["drop","hook","entry"]),
                       at=number,offset=number,evidence=evidence,
                       reasons=dict(type="array",items=dict(enum=REASONS),minItems=1,uniqueItems=True)))
    return fields(dict(version=dict(const=VERSION),rate=dict(const=RATE),purpose=dict(const=PURPOSE),
                       audit=dict(type="object",additionalProperties=integer),
                       picks=dict(type="array",items=pick)))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--output",type=Path,help="atomically write a private JSON report")
    mode.add_argument("--schema",action="store_true",help="print JSON Schema only")
    parser.add_argument("--examples",action="store_true",help="print up to five examples to stderr")
    args = parser.parse_args()
    result = schema() if args.schema else report(args.examples)
    payload = (json.dumps(result,sort_keys=True,allow_nan=False,indent=2)+"\n").encode()
    if args.output:
        atomic_report(args.output,payload)
    else:
        sys.stdout.buffer.write(payload)
