"""Optional timing-only corrections from already separated, local vocal audio."""
import argparse
from collections import defaultdict
from dataclasses import dataclass
import json
import math
import os
from pathlib import Path
from statistics import median
import tempfile
import time
import unicodedata

# Library preparation may already be busy separating the next song.
if __name__ == "__main__":
    for var in ("OMP_NUM_THREADS", "OPENBLAS_NUM_THREADS", "VECLIB_MAXIMUM_THREADS"):
        os.environ[var] = "1"

import numpy as np
import soundfile as sf

ROOT = Path(__file__).resolve().parents[1] / ".build"
VERSION, RATE, HZ = 1, 44100, 100
ALGORITHM = 2
STEP = RATE // HZ
MIN_SCORE, LIMIT = .65, .55


def _smooth(x, n):
    return np.convolve(np.pad(x, (n//2, n//2), mode="edge"), np.ones(n)/n, mode="valid")


def _edge(x, span):
    # The comparison is centered on the boundary between bins i-1 and i.
    sums = np.concatenate(([0.], np.cumsum(np.pad(x, span, mode="edge"), dtype=float)))
    rise = (sums[2*span:] + sums[:-2*span] - 2*sums[span:-span])/span
    return rise[:-1]


@dataclass
class Evidence:
    rise: np.ndarray
    level: np.ndarray

    @staticmethod
    def read(wav, frames):
        """Ten-millisecond whole-band and consonant envelopes, bounded memory."""
        blocks = []
        with sf.SoundFile(wav) as f:
            if f.samplerate != RATE or f.channels != 2 or f.frames != frames:
                raise ValueError("Vocal stem is not aligned with source frames")
            for block in f.blocks(256*STEP, dtype="float32"):
                x = block[:len(block)//STEP*STEP].reshape(-1, STEP, 2)
                if not len(x):
                    continue
                power = np.square(x).mean(axis=(1, 2))
                bright = np.square(np.diff(x, axis=1)).mean(axis=(1, 2))
                blocks.append(np.column_stack((power, bright)))
        if not blocks:
            raise ValueError("Vocal stem too short")
        db = 10*np.log10(np.concatenate(blocks)+1e-11)
        if not np.isfinite(db).all():
            raise ValueError("Non-finite vocal data")
        loud = np.maximum(np.percentile(db, 92, axis=0), [-46., -58.])
        # Keep sibilants which can lead the vowel by more than a video frame.
        normalized = np.clip((db-loud+33)/30, 0, 1)
        level = normalized[:, 0]*.72 + normalized[:, 1]*.28
        rise = _smooth(.54*_edge(level, 5) + .30*_edge(level, 10) + .16*_edge(level, 2), 3)
        return Evidence(rise, level)


def _token(row):
    word = unicodedata.normalize("NFKC", row["word"]).casefold()
    return "".join(c for c in word if c.isalnum())


def _phrases(words):
    # Only a unique, contiguous three-word context can anchor a word.
    tokens = [_token(w) for w in words]
    items = defaultdict(list)
    for i in range(1, len(words)-1):
        key = tuple(tokens[i-1:i+2])
        if not all(key) or len(set(key)) != 3:
            continue
        if words[i+1]["start"]-words[i-1]["end"] > 1.8:
            continue
        items[key].append(i)
    return {k: v[0] for k, v in items.items() if len(v) == 1 and words[v[0]]["confidence"] >= .65}


def anchors(words, other):
    """Reference starts and a robust residual. Refrains cannot vote repeatedly."""
    first, second = _phrases(words), _phrases(other)
    pairs = [(i, other[second[k]]["start"]) for k, i in first.items() if k in second]
    close = [(i, t-words[i]["start"]) for i, t in pairs if abs(t-words[i]["start"]) <= .88]
    if len(close) < 7:
        return {}, None
    center = median(x for _, x in close)
    keep = [(i, x) for i, x in close if abs(x-center) <= .155]
    if len(keep) < max(7, .55*len(close)):
        return {}, None
    times = [words[i]["start"] for i, _ in keep]
    if max(times)-min(times) < 12 or len({int(t/4) for t in times}) < 4:
        return {}, None
    return {i: words[i]["start"]+x for i, x in keep}, median(x for _, x in keep)


@dataclass
class Offset:
    seconds: float = 0.
    confidence: float = 0.


def _stable_words(words, end):
    times, weights = [], []
    for i, w in enumerate(words):
        at = round(w["start"]*HZ)
        if not 68 <= at < end-68 or w["confidence"] < .66 or w["end"]-w["start"] < .060:
            continue
        gap = max(0, w["start"]-words[i-1]["end"]) if i else .6
        times.append(at)
        weights.append(.85+min(1.7, gap*3.5))
    return np.asarray(times, dtype=int), np.asarray(weights)


def estimate(words, evidence, source, prior=None, train=None):
    """Fit the remaining offset only if separated time regions agree.

    A second transcript can guide the search, but never shifts the timeline
    without a matching rise in the isolated audio. The imported VDJ offset
    has already been applied upstream.
    """
    # Raw-mix ASR can follow percussion instead of language. Cross-validation
    # rejected its independent track shifts. It can only receive small local
    # moves supported by matching phrases in the separated vocal transcript.
    if source=="MIX":
        return Offset()
    times, weights = _stable_words(words, len(evidence.rise))
    if train is not None:
        keep = train(times)
        times, weights = times[keep], weights[keep]
    if len(times) < 16 or np.ptp(times) < 850:
        return Offset()
    reach = {"VDJ": 51, "VOCALS": 33}[source]
    ticks = np.arange(-reach, reach+1)
    rises = evidence.rise[times[:, None]+ticks]
    scores = _smooth(np.average(rises, axis=0, weights=weights), 5)
    bias = -.017*np.abs(ticks)/reach
    if prior is not None and abs(prior) <= LIMIT:
        bias += .026*np.exp(-.5*((ticks/HZ-prior)/.070)**2)
    k = int(np.argmax(scores+bias))
    shift = float(ticks[k]/HZ)
    improvement = float(scores[k]-scores[reach])
    if abs(shift) < .025 or scores[k] < .035 or improvement < .017:
        return Offset()
    # Split into interleaved regions of time. One loud attack, one chorus
    # repeat, or a handful of nearby syllables must not pull an entire song.
    region = times//250
    votes = 0
    for j in range(3):
        use = region%3 == j
        if use.sum() < 4 or len(np.unique(region[use])) < 2:
            continue
        values = _smooth(np.average(rises[use], axis=0, weights=weights[use]), 5)
        near = values[max(0, k-4):k+5].max()
        better = near > values[reach]+.008
        consistent = near >= max(.020, .66*values.max())
        votes += int(better and consistent)
    corroborated = prior is not None and abs(prior-shift) <= .085
    if votes < 2 or (abs(shift) > .30 and not corroborated and votes < 3):
        return Offset()
    quality = .57+.065*votes+min(.16, improvement*1.55)+.07*corroborated
    return Offset(shift, min(.98, quality))


def _edge_candidate(e, center, before, after, direction=1, reference=None):
    """Near a proposed boundary require both a rise and a supported vowel."""
    pos = round(center*HZ)
    lo = max(6, pos-int(before*HZ))
    hi = min(len(e.rise)-7, pos+int(after*HZ))
    if lo >= hi or not 0 <= pos < len(e.rise):
        return None
    x = e.rise[lo:hi+1]*direction
    p = np.arange(lo, hi+1)
    cost = np.abs(p-pos)*.012
    if reference is not None:
        cost += np.minimum(.075, np.abs(p/HZ-reference)*.85)
    best = int(np.argmax(x-cost))
    at = lo+best
    strength = float(x[best])
    improvement = strength-direction*float(e.rise[pos])
    if (abs(at-pos)<2 or strength<.226 or improvement<.115+abs(at-pos)*.007
            or strength-float(cost[best])<.148):
        return None
    left = e.level[at-6:at].mean()
    right = e.level[at:at+6].mean()
    quiet, active = (left, right) if direction > 0 else (right, left)
    # No timing guesses on a ringing vowel or a lone residual drum click.
    if active < .34 or active-quiet < .19 or quiet > .64:
        return None
    if reference is not None and abs(at/HZ-reference)>max(.055, abs(center-reference)+.025):
        return None
    confidence = min(.97, .59+.26*strength+.14*improvement)
    return (at/HZ, confidence) if confidence >= MIN_SCORE else None


def correct(words, duration, evidence, offset, peers=None, require_peer=False):
    """Return sparse [index, old start/end, new start/end, timing confidence]."""
    if not words:
        return []
    prior = [w["start"] for w in words]
    if any(a>b for a,b in zip(prior,prior[1:])):
        return []   # Do not silently reorder a transcript to fit the waveform.
    shift = offset.seconds if offset.confidence >= MIN_SCORE else 0.
    times = [max(0, min(duration, x+shift)) for x in prior]
    if any(y-x < min(.018, b-a) - 1e-5
           for x,y,a,b in zip(times,times[1:],prior,prior[1:])):
        times = prior.copy()
        shift = 0.
    confidence = [offset.confidence if shift else 0.]*len(words)
    for i, w in enumerate(words):
        if w["confidence"] < .42 or w["end"]-w["start"] < .055:
            continue
        gap = w["start"]-words[i-1]["end"] if i else 1.
        if gap < -.001:
            continue
        prev = w["start"]-prior[i-1] if i else 2.
        later = prior[i+1]-w["start"] if i+1 < len(words) else duration-w["start"]
        radius = .21 if gap>.27 else .125 if gap>.10 else .085
        ref = (peers or {}).get(i)
        if ref is not None and abs(ref-times[i])>.16:
            ref = None
        if require_peer:
            if ref is None:
                continue
            radius=min(radius,.11)
        candidate = _edge_candidate(evidence, times[i], min(radius, .37*prev),
                                    min(radius, .37*later), reference=ref)
        if candidate is not None:
            at, score = candidate
            if require_peer and abs(at-ref)>min(.060,abs(w["start"]-ref)*.75):
                continue
            if abs(at-w["start"]) <= LIMIT and (i==0 or times[i-1]+.025<at):
                times[i], confidence[i] = at, score

    changes = []
    for i, w in enumerate(words):
        old, finish = w["start"], w["end"]
        start = times[i]
        score = confidence[i]
        next_time = times[i+1] if i+1<len(words) else duration
        gap = prior[i+1]-finish if i+1<len(words) else duration-finish
        end = finish+shift
        if gap<=.025 and gap>=-.001 and i+1<len(words):
            end = next_time-max(0, gap)
            if abs(end-finish)>.0001:
                score = max(score, confidence[i+1])
        elif gap>.20 and not require_peer:
            candidate = _edge_candidate(evidence, end, .145, min(.18, .57*gap), direction=-1)
            if candidate is not None:
                at, edge_score = candidate
                if start+.065<at<=next_time-.02 and abs(at-finish)<=LIMIT:
                    end, score = at, max(score, edge_score)
        if gap>=0 and end>next_time:
            end = next_time
            if i+1<len(words):
                score = max(score, confidence[i+1])
        if finish-old<=2:
            end = min(end,start+2.)
        end = min(duration,end)
        if end-start < min(.035,finish-old) and next_time-start>=min(.035,finish-old):
            end = start+min(.035,finish-old)
        if (score >= MIN_SCORE and 0<=start<end<=duration+1e-6
                and .001<max(abs(start-old),abs(end-finish))<=LIMIT+1e-6):
            changes.append([i,old,finish,round(start,5),round(end,5),round(score,4)])
    return changes


def _transcripts(root, original, modified, imported, meta):
    folder = root/"speech"
    base = original.name+".json"
    item = imported.get(unicodedata.normalize("NFC", str(original)))
    sources = {}
    if item and abs(item["modified"]-modified) < .001 and item.get("words"):
        sources["VDJ"] = ((folder/"virtualdj.json").stat().st_mtime, item["words"])
    if meta.get("lyricStatus") not in ("no reliable words", "no sustained vocal"):
        for tag, name in (("VOCALS","vocals"), ("MIX","words")):
            file = folder/name/base
            if file.is_file() and file.stat().st_mtime >= modified:
                rows = json.loads(file.read_text())
                if rows:
                    sources[tag] = (file.stat().st_mtime,rows)
    for _, rows in sources.values():
        for row in rows:
            if not (isinstance(row.get("word"), str)
                    and all(math.isfinite(row[k]) for k in ("start","end","confidence"))
                    and 0<=row["start"]<row["end"]):
                raise ValueError("Invalid timing in transcript")
    return sources


def _calculate(inputs, duration, evidence):
    words = {key: rows for key, (_, rows) in inputs.items()}
    direct = {key: estimate(rows, evidence, key) for key, rows in words.items()}
    sources = {}
    for key, (stamp, rows) in inputs.items():
        offset = direct[key]
        peers = {}
        other = "VDJ" if key=="VOCALS" else "VOCALS"
        if other in words and direct[other].confidence>=MIN_SCORE:
            common, delta = anchors(rows, words[other])
            if delta is not None:
                peers = {i: t+direct[other].seconds for i, t in common.items()}
                hypothesis = delta+direct[other].seconds
                guided = estimate(rows, evidence, key, prior=hypothesis)
                if guided.confidence >= offset.confidence:
                    offset = guided
        changes = correct(rows, duration, evidence, offset, peers, require_peer=key=="MIX")
        sources[key] = dict(modified=stamp, count=len(rows), changes=changes)
    return sources


def validate(data, stamp, inputs, duration):
    """Refuse stale positions, duplicate indices or new overlaps in a sidecar."""
    if any(stamp[k]!=data.get(k) for k in stamp) or set(data["sources"])!=set(inputs):
        raise ValueError("Stale timing source")
    for key, (mtime, rows) in inputs.items():
        item = data["sources"][key]
        if item["modified"]!=mtime or item["count"]!=len(rows):
            raise ValueError("Transcript changed")
        timings = [[row["start"],row["end"]] for row in rows]
        previous = -1
        for index, old, finish, start, end, score in item["changes"]:
            if not (type(index) is int and previous<index<len(rows) and timings[index]==[old,finish]
                    and 0<=start<end<=duration+.00001 and MIN_SCORE<=score<=1
                    and max(abs(start-old),abs(end-finish))<=LIMIT+.00001):
                raise ValueError("Invalid word correction")
            timings[index] = [start,end]
            previous = index
        for i in range(1,len(rows)):
            oldgap = rows[i]["start"]-rows[i-1]["end"]
            if (timings[i][0]-timings[i-1][1] < min(0.,oldgap)-.00002
                    or timings[i][0]<timings[i-1][0]-.00002):
                raise ValueError("Correction would reorder or overlap words")


def _process(root, path, imported, verify, force):
    stat = path.stat()
    base = path.name+".json"
    meta_file = root/"stems-audio"/base
    wav = root/"stems-audio"/(path.name+".wav")
    if not meta_file.is_file() or not wav.is_file():
        return "skipped", 0
    meta = json.loads(meta_file.read_text())
    if (meta["version"]!=1 or meta["sampleRate"]!=RATE or meta["size"]!=stat.st_size
            or abs(meta["modified"]-stat.st_mtime)>.001
            or unicodedata.normalize("NFC",meta["path"])!=unicodedata.normalize("NFC",str(path))):
        return "skipped", 0
    inputs = _transcripts(root, path, stat.st_mtime, imported, meta)
    if not inputs:
        return "skipped", 0
    folder = root/"alignment"
    target = folder/base
    stamp = dict(version=VERSION, algorithm=ALGORITHM, modified=stat.st_mtime, size=stat.st_size,
                 frames=meta["frames"],stemModified=wav.stat().st_mtime)
    duration = meta["frames"]/RATE
    if not force and target.is_file():
        try:
            old = json.loads(target.read_text())
            validate(old, stamp, inputs, duration)
            return "cached", sum(len(r["changes"]) for r in old["sources"].values())
        except (OSError, ValueError, KeyError, TypeError):
            if verify:
                raise
    if verify:
        raise ValueError("Missing timing cache")
    evidence = Evidence.read(wav, meta["frames"])
    data = dict(stamp, sources=_calculate(inputs, duration, evidence))
    validate(data, stamp, inputs, duration)
    # Write only timing numbers to an atomic cache. A process interrupted
    # between tracks never leaves half a correction table for the live decks.
    folder.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=folder) as tmp:
        staged = Path(tmp)/"sidecar"
        staged.write_text(json.dumps(data,separators=(",",":"),allow_nan=False))
        os.replace(staged,target)
    return "new", sum(len(r["changes"]) for r in data["sources"].values())


def recordings(root):
    for meta in sorted((root/"stems-audio").glob("*.json")):
        if meta.with_suffix(".wav").is_file():
            row = json.loads(meta.read_text())
            if "path" in row:
                yield Path(row["path"])


def align_library(paths=None, low_impact=True, *, root=ROOT, verify=False, force=False, progress=False):
    """Prepare existing stems and transcripts. No lyrics or paths are logged."""
    if force and verify:
        raise ValueError("Choose either verification or a forced refresh")
    root=Path(root)
    inputs=recordings(root) if paths is None else (Path(path).expanduser().absolute() for path in paths)
    selected=list(dict.fromkeys(inputs))
    virtual=root/"speech"/"virtualdj.json"
    imported=json.loads(virtual.read_text()) if virtual.is_file() else {}
    report=dict(total=len(selected), aligned=0, cached=0, skipped=0, failed=0, changes=0)
    for index,path in enumerate(selected, start=1):
        try:
            status,n=_process(root, path, imported, verify, force)
            report["aligned"] += int(status!="skipped")
            report["cached"] += int(status=="cached")
            report["skipped"] += int(status=="skipped")
            report["changes"] += n
            if status=="new" and low_impact:
                time.sleep(.12)
        except (OSError, KeyError, ValueError, TypeError, RuntimeError, OverflowError) as error:
            report["failed"] += 1
            if progress:
                print("Timing input",index,type(error).__name__,flush=True)
        if progress and (index%10==0 or index==len(selected)):
            print("Word timing",index,"of",len(selected),"checked",report["aligned"],"skipped",report["skipped"],flush=True)
    return report


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("tracks",type=Path,nargs="*",help="Original local tracks. Default: all cached vocal stems.")
    action=parser.add_mutually_exclusive_group()
    action.add_argument("--verify",action="store_true",help="Check every stored index, time and source stamp without reading audio.")
    action.add_argument("--force",action="store_true",help="Recompute matching entries.")
    parser.add_argument("--low-impact",action="store_true",default=True,help="Pace tracks one at a time (default).")
    args=parser.parse_args()
    report=align_library(args.tracks or None,low_impact=args.low_impact,verify=args.verify,force=args.force,progress=True)
    print(json.dumps(report,sort_keys=True))
    return int(report["failed"]>0)


if __name__=="__main__":
    raise SystemExit(main())
