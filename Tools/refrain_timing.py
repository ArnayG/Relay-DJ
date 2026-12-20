"""Recover a repeated two-bar sung figure from a separated vocal, offline.

The ordinary lyric matcher deliberately rejects references with no unique
phrases. This second test requires a specific rhythmic figure across many
repetitions *and* independent sounds of the intervening verses. No candidate
lyrics, syllable timings or audio ship with this module.
"""
from collections import defaultdict
import plistlib
import re
from statistics import median

if __package__:
    from . import indic_timing as indic, refine_lyrics as timing
else:
    import indic_timing as indic
    import refine_lyrics as timing


# Two bars of sixteenth notes. The second bar resolves into a three-hit tail.
STEPS = (0, 3, 6, 8, 11, 14, 16, 19, 22, 24, 26, 28)


def pattern(keys):
    """Require the three identical calls and three identical closing syllables."""
    if len(keys) != 12 or len(set(keys)) != 3:
        return False
    return keys[0] == keys[1] and keys[:3] == keys[3:6] == keys[6:9] and len(set(keys[9:])) == 1


def pairs(lines, ref):
    out = []
    for j, (left, right) in enumerate(zip(lines, lines[1:])):
        if left.right-left.left != 6 or right.right-right.left != 6:
            continue
        keys = tuple(w.key for w in ref[left.left:right.right])
        if pattern(keys):
            out.append(j)
    return out


def verse_evidence(lines, ref, sounds, hooks):
    """Verify the release from distinct, ordered sounds outside the hook."""
    a, b = indic.Stream(ref), indic.Stream(sounds)
    chosen = []
    for x in sorted(indic.matches(a, b, 5), key=lambda p: abs(p.delta)):
        idx = ref[a.index[x.a]].line
        if abs(x.delta) > .50 or idx in hooks or ref[a.index[x.a+4]].line in hooks:
            continue
        if any(abs(x.a-y.a)<5 or abs(x.b-y.b)<5 or (x.a-y.a)*(x.b-y.b)<0 for y in chosen):
            continue
        chosen.append(x)
    if len(chosen) < 20:
        return None
    positions = {ref[a.index[x.a]].line for x in chosen}
    phrases = {tuple(w.key for w in ref[lines[j].left:lines[j].right]) for j in positions}
    distinct = len({a.text[x.a:x.a+5] for x in chosen})
    span = lines[max(positions)].t-lines[min(positions)].t
    delta = median(x.delta for x in chosen)
    spread = median(abs(x.delta-delta) for x in chosen)
    if (len(positions)<15 or len(phrases)<8 or distinct<16 or
            span<.70*(lines[-1].t-lines[0].t) or abs(delta)>.18 or spread>.15):
        return None
    # A short line sung as the last part of a repeated verse may have fewer
    # than five clear sounds. Count only distinct performances, never several
    # overlapping fragments from a single occurrence.
    short = defaultdict(set)
    for x in indic.matches(a, b, 3):
        j = ref[a.index[x.a]].line
        if (abs(x.delta-delta)<.42 and j not in hooks and
                ref[a.index[x.a+2]].line == j):
            short[tuple(w.key for w in ref[lines[j].left:lines[j].right])].add(j)
    repeated = {k for k,v in short.items() if len(v)>=2}
    stronger = {ref[a.index[x.a]].line for x in indic.matches(a,b,4)
                if abs(x.delta-delta)<.42 and ref[a.index[x.a]].line==ref[a.index[x.a+3]].line}
    return (phrases, dict(phoneticBlocks=len(chosen), distinctBlocks=distinct,
                          phoneticLines=len(positions), phoneticOffset=delta, phoneticMAD=spread,
                          span=span), repeated, stronger)


def attacks(path):
    """10 ms, multiband attack strength from the already verified vocal."""
    import numpy as np
    import soundfile as sf
    bands = []
    window = np.hanning(882)
    with sf.SoundFile(path) as f:
        if f.samplerate != 44100 or f.channels != 2:
            raise ValueError("Unexpected stem format")
        for block in f.blocks(blocksize=441*101, overlap=441, dtype="float32", always_2d=True):
            if len(block)<882:
                break
            samples = np.lib.stride_tricks.sliding_window_view(block.mean(axis=1), 882)[::441]
            energy = np.abs(np.fft.rfft(samples * window))[:, :340]**2
            powers = np.add.reduceat(energy, [3,6,10,15,21,30,42,55,72,100,128,169,212,275], axis=1)
            bands.append(10*np.log10(powers+1e-10))
    if not bands:
        return np.empty(0)
    flux = np.maximum(np.diff(np.maximum(np.concatenate(bands), -33), axis=0), 0).sum(axis=1)
    return np.convolve(flux, np.array([1,2,3,2,1])/9, "same")


def verified_grid(path, root, duration):
    """Only trust a grid produced for this file and decoded duration."""
    grid_file = root/"analysis-v2"/(timing.digest(path)+".plist")
    if not grid_file.is_file():
        return None
    grid = plistlib.loads(grid_file.read_bytes())
    size,mtime = grid["stamp"].split("-",1)
    if (path.stat().st_size!=int(size) or abs(path.stat().st_mtime-float(mtime))>.001 or
            abs(grid["frames"]/44100-duration)>.03 or not 75<=grid["bpm"]<=200):
        return None
    return grid


def calls(lines, ref):
    """Find a three-call, two-response vocalization with no lexical anchor.

    A sung or instrumental imitation can have zero decoded consonants. Only
    an exact set of source lines recurring at least four times is eligible.
    """
    groups = defaultdict(list)
    for j,(left,right) in enumerate(zip(lines,lines[1:])):
        if left.right-left.left!=2 or right.right-right.left!=3:
            continue
        a,b,c,d,e = (w.key for w in ref[left.left:right.right])
        if (a==b==c and d==e and d!=a and 8<=len(a)<=16 and 4<=len(d)<len(a)
                and 2<=len(set(a+d))<=4 and a.isalpha() and d.isalpha()):
            groups[(a,d)].append(j)
    return [group for group in groups.values() if len(group)>=4]


def repeated_attacks(flux, starts, beat):
    """Find copies of the same two-bar recording and measure a common phase."""
    import numpy as np
    if not .3<=beat<=.8 or len(starts)<4:
        return {}
    period = round(8*beat*100)
    rows = [(j,t) for j,t in starts.items() if .12<t and t*100+period+12<len(flux)]
    if len(rows)<4 or any(b-a<7.7*beat for (_,a),(_,b) in zip(rows,rows[1:])):
        return {}
    samples = np.arange(period)
    shape = np.stack([np.interp(t*100-1.2+samples,np.arange(len(flux)),flux)
                      for _,t in rows])
    centered = shape-shape.mean(axis=1,keepdims=True)
    norm = np.linalg.norm(centered,axis=1,keepdims=True)
    unit = centered/np.maximum(norm,1e-9)
    same = unit@unit.T
    valid = (np.count_nonzero(same>.52,axis=1)>=3) & (norm[:,0]>8*np.sqrt(period))
    if np.count_nonzero(valid)<4:
        return {}
    # Confirm syncopated syllables between beats. A steady kick leaking
    # into a stem is a strong repeated envelope but fails this test.
    offsets = np.arange(-5,6)
    taps = np.rint(np.arange(1,32)*beat*25).astype(int)
    profile = np.median(shape[valid],axis=0)
    scores = profile[taps+offsets[:,None]]
    strength = np.minimum(scores,85).mean(axis=1)
    best = int(np.argmax(strength))
    strong = scores[best]>32
    offbeat = np.arange(1,32)%4!=0
    if (strength[best]<1.35*np.median(profile) or np.count_nonzero(strong & offbeat)<4
            or min(np.count_nonzero(strong[:15]),np.count_nonzero(strong[16:]))<2):
        return {}
    return {j:t+int(offsets[best])*.01 for (j,t),good in zip(rows,valid) if good}


def restore_calls(path, candidate, report, activity, root):
    """Fill confirmed missing vocalizations, preserving all existing times."""
    details = report.get("metrics",{})
    if (not report.get("approved") or report.get("reason")!="phonetic" or
            candidate.get("source")!="LRCLIB" or candidate.get("confidence",0)<.95 or
            abs(candidate["resultDuration"]-candidate["duration"])>.5 or
            details.get("uniqueBlocks",0)<12 or abs(details.get("phoneticOffset",10))>.25
            or details.get("phoneticMAD",1)>.18 or not activity.x):
        return None
    lines,ref = timing.reference(candidate["lines"])
    old = report["lines"]
    present = {line["sourceIndex"] for line in old}
    groups = [g for g in calls(lines,ref)
              if all(lines[j].index not in present and lines[j+1].index not in present for j in g)]
    if not groups or -1 in present:
        return None
    grid = verified_grid(path,root,candidate["duration"])
    if not grid:
        return None
    beat,zero = 60/grid["bpm"],grid["grid"]
    flux = attacks(root/"stems-audio"/(path.name+".wav"))
    records = [(row,report["words"][row["firstWord"]:row["firstWord"]+row["wordCount"]]) for row in old]
    added = []
    for group in groups:
        starts = {}
        for j in group:
            start = zero+round((lines[j].t-zero)/beat)*beat
            if abs(start+4*beat-lines[j+1].t)<.55*beat:
                starts[j] = start
        observed = repeated_attacks(flux,starts,beat)
        for j,start in observed.items():
            first,last = lines[j].index,lines[j+1].index
            left = max((row["end"] for row in old if row["sourceIndex"]<first),default=0)
            right = min((row["start"] for row in old if row["sourceIndex"]>last),default=candidate["duration"])
            times = [round(start+b*beat,6) for b in (0,2,4,6,7)]
            times.append(min(round(start+7.95*beat,6),right))
            if (start<left or times[-1]-times[-2]<.2*beat or
                    any(activity.around(a,b)<.35 for a,b in zip(times,times[1:]))):
                continue
            for source,at in ((lines[j],0),(lines[j+1],2)):
                words = [dict(word=w.text,start=times[i],end=times[i+1],confidence=.60,timing="estimated")
                         for i,w in enumerate(ref[source.left:source.right],at)]
                row = dict(text=source.text,start=words[0]["start"],end=words[-1]["end"],
                           sourceIndex=source.index,wordCount=len(words),confidence=.60)
                records.append((row,words))
                added.append(source.index)
    if len(added)<8:
        return None
    words,rows = [],[]
    for index,(line,group) in enumerate(sorted(records,key=lambda record:record[0]["sourceIndex"])):
        if words and words[-1]["end"]>line["start"]:
            return None
        rows.append(dict(line,index=index,firstWord=len(words)))
        words.extend(dict(w,line=index) for w in group)
    gaps,onsets = timing.coverage([(w["start"],w["end"]) for w in words],activity)
    if gaps>details["remainingGaps"] or onsets<details["onsets"]:
        return None
    voice = sum(activity.around(w["start"],w["end"])>=.3 for w in words)/len(words)
    metrics = dict(details,remainingGaps=gaps,onsets=onsets,wordCoverage=round(len(words)/len(ref),5),
                   voiceCoverage=round(voice,5),rhythmicSourceLines=sorted(added),
                   rhythmicWords=len(words)-len(report["words"]),supportedLines=len(rows))
    return dict(report,lines=rows,words=words,metrics=metrics)


def responses(path, root, lines, ref, duration):
    """Verify a repeated two-bar call and answer against isolated vocals.

    Short vowel sounds often vanish in speech recognition. Require identical
    wording, a short attack followed by a longer response twice per line,
    two independent quiet gaps and a recurring waveform envelope. Use this
    only after unrelated verse evidence has established the release.
    """
    import numpy as np
    import soundfile as sf
    groups = defaultdict(list)
    for j,line in enumerate(lines):
        keys = tuple(w.key for w in ref[line.left:line.right])
        if (len(keys)==4 and keys[:2]==keys[2:] and keys[0]!=keys[1] and
                all(re.fullmatch("[haeiouy]{2,7}",k) for k in keys)):
            groups[keys].append(j)
    groups = [g for g in groups.values() if len(g)>=4]
    if not groups:
        return {}
    grid = verified_grid(path,root,duration)
    if not grid:
        return {}
    beat,zero = 60/grid["bpm"],grid["grid"]
    result = {}
    with sf.SoundFile(root/"stems-audio"/(path.name+".wav")) as f:
        if f.samplerate!=44100 or f.channels!=2 or f.frames!=grid["frames"]:
            return {}
        for group in groups:
            clips = []
            for j in group:
                t = zero+round((lines[j].t-zero)/beat)*beat
                if t<.2 or t+8*beat>duration:
                    continue
                f.seek(round((t-.16)*44100))
                samples = f.read((round(800*beat)+16)*441,dtype="float32",always_2d=True)
                if len(samples)%441:
                    continue
                level = 10*np.log10(np.mean(samples.reshape(-1,882)**2,axis=1)+1e-9)
                high = np.percentile(level,80)
                if high<-40 or high-np.percentile(level,10)<12:
                    continue
                on = np.flatnonzero(level>=high-10)
                segments = [(int(x[0])-16,int(x[-1])-15)
                            for x in np.split(on,np.flatnonzero(np.diff(on)>5)+1) if len(x)>6]
                marks = []
                for offset in (0,4*beat):
                    spans = [(a*.01-offset,b*.01-offset) for a,b in segments]
                    front = [(a,b) for a,b in spans if abs(a)<.10 and .12<b-a<1.1*beat]
                    tail = [(a,b) for a,b in spans if 1.1*beat<a<2*beat and b-a>.4*beat]
                    if len(front)==len(tail)==1 and tail[0][0]-front[0][1]>.15:
                        marks.extend((offset+front[0][0],offset+tail[0][0]))
                if len(marks)==4 and max(abs(marks[i+2]-marks[i]-4*beat) for i in (0,1))<.08:
                    clips.append((j,[t+u for u in marks],np.clip(level-high,-24,4)))
            if len(clips)<max(4,.75*len(group)):
                continue
            matrix = np.corrcoef([clip[2] for clip in clips])
            keep = [i for i,row in enumerate(matrix) if np.count_nonzero(row>.72)>=4]
            if len(keep)>=max(4,.75*len(group)):
                for i in keep:
                    j,times,_ = clips[i]
                    result[j] = times+[times[0]+7.6*beat]
    return result


def taps(flux, start, unit):
    """Fit *one* phase to twelve attacks. Never snap each word to a random peak."""
    import numpy as np
    if not .08 <= unit <= .14:
        return None
    offsets = np.rint(np.array(STEPS)*unit*100).astype(int)
    tick = round(start*100)
    candidates = np.arange(max(0, tick-44), min(tick+45, len(flux)-offsets[-1]))
    if len(candidates)<40:
        return None
    scores = flux[candidates[:, None] + offsets]
    support = np.minimum(95, scores).mean(axis=1)
    best = int(np.argmax(support))
    if (not np.isfinite(support).all() or support[best] < 54 or
            support[best] < 1.55*np.median(support) or np.count_nonzero(scores[best]>42)<8):
        return None
    # A 20 ms window was differenced between successive 10 ms frames.
    base = float(candidates[best])*.01 + .012
    return tuple(base+s*unit for s in STEPS)


def fit(path, candidate, sources, activity, scores, root):
    """Return display timing only. VDJ, authored lyrics and word cues are protected."""
    duration = candidate["duration"]
    if (not candidate.get("approved") or candidate.get("source")!="LRCLIB" or
            candidate.get("confidence",0)<.95 or abs(candidate.get("resultDuration",0)-duration)>.5
            or not activity.x or sources.get("VDJ") or candidate.get("words")
            or path.with_suffix(".lrc").is_file()):
        return None
    lines, ref = timing.reference(candidate["lines"])
    starts = pairs(lines, ref)
    if len(starts)<8 or len(starts)*12 < .35*len(ref):
        return None
    hooks = {j+offset for j in starts for offset in (0, 1)}
    tests = [verse_evidence(lines, ref, indic.bursts(scores, gap), hooks) for gap in (6, 20)]
    if not all(tests):
        return None
    phrases, metrics = tests[0][:2]
    if (abs(metrics["phoneticOffset"]-tests[1][1]["phoneticOffset"])>.10 or
            len(phrases & tests[1][0]) < 8):
        return None
    grid = verified_grid(path,root,duration)
    if not grid or not 107<=grid["bpm"]<=188:
        return None
    unit = 15/grid["bpm"]
    flux = attacks(root/"stems-audio"/(path.name+".wav"))
    hits, shifts = {}, {}
    for j in starts:
        marks = taps(flux, lines[j].t, unit)
        if not marks or abs(marks[6]-lines[j+1].t)>.48:
            continue
        ends = marks[1:]+(marks[0]+unit*32,)
        if any(activity.around(t,stop)<.35 for t,stop in zip(marks, ends)):
            continue
        for index,(start,end) in enumerate(zip(marks,ends)):
            k = lines[j].left+index
            w = ref[k]
            if index in (0,6):
                shifts[w.line] = start-w.t
            hits[k] = timing.Word(w.text,w.key,start,end,.68),False,1
    if len(shifts) < .90*len(hooks):
        return None
    # Each verse must have been sung here or repeated verbatim elsewhere.
    # A short pickup can be carried only between verified neighboring lines.
    verified = phrases | tests[1][0]
    shorter = tests[0][2] & tests[1][2]
    for j in tests[0][3] | tests[1][3]:
        keys = tuple(w.key for w in ref[lines[j].left:lines[j].right])
        if keys in shorter:
            verified.add(keys)
    for j,line in enumerate(lines):
        if j in hooks:
            continue
        keys = tuple(w.key for w in ref[line.left:line.right])
        if keys in verified:
            shifts[j] = metrics["phoneticOffset"]
    for j,line in enumerate(lines):
        if (j not in hooks and j not in shifts and line.right-line.left==1
                and j-1 in shifts and j+1 in shifts and activity.around(line.t,line.t+.4)>.5):
            shifts[j] = metrics["phoneticOffset"]
    measured = sorted(lines[j].index for j in hooks & shifts.keys())
    metrics.update(decoder="MMS_FA", rhythmicWords=len(hits), rhythmicSourceLines=measured, contextWords=0,
                   supportedLines=len(shifts), stepSeconds=unit)
    return timing.phonetic_render(lines,ref,sources,activity,duration,(shifts,hits,metrics))
