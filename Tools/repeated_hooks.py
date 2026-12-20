"""Recover a repeated vocal pickup from the recording's own stem.

Only act on an already approved transcript. Look for multiple copies of the
same complete line, a run of three repeated words and a measurable, repeated
envelope in the separated vocal. Never infer a lyric or increase confidence.
"""
from collections import defaultdict
import json
import plistlib
from statistics import median


def groups(data, token):
    found = defaultdict(list)
    if not data.get("approved") or data.get("reason") != "matched":
        return {}
    for i, line in enumerate(data["lines"]):
        first, n = line["firstWord"], line["wordCount"]
        if n < 5 or n > 10 or line["sourceIndex"] < 0:
            continue
        text = tuple(token(w["word"]) for w in data["words"][first:first+n])
        if len(set(text)) >= 3 and text[0] and text[0] == text[1] == text[2] != text[3]:
            found[text].append(i)
    return {words: copies for words,copies in found.items() if len(copies) >= 3}


def region(wav, line, beat, np):
    # Use 10 ms bins. Compare the local noise floor and sustained vowels so
    # a loud backing beat leaking through the stem cannot open the gate.
    left = max(0, int((line["start"]-.95)*100))
    right = int((line["end"]+1)*100)
    hop = wav.samplerate//100
    wav.seek(left*hop)
    samples = wav.read((right-left)*hop, dtype="float32", always_2d=True)
    samples = samples[:len(samples)//hop*hop].reshape(-1,hop*wav.channels)
    if len(samples) < 110:
        return
    db = 10*np.log10(1e-10+np.mean(samples*samples, axis=1))
    high = float(np.percentile(db, 87))
    if high < -44 or high-np.percentile(db, 7)<14:
        return
    on = np.flatnonzero(db >= high-11)
    parts = np.split(on, np.flatnonzero(np.diff(on) > 11)+1)
    for part in parts:
        if len(part)<3*beat*100:
            continue
        a,b = int(part[0]),int(part[-1])+1
        start,stop = (left+a)*.01,(left+b)*.01
        if abs(start-line["start"])>.62 or abs(stop-line["end"])>1.02 or a<11 or b>=len(db)-5:
            continue
        if np.median(db[a-10:a])>high-13 or np.median(db[b:b+5])>high-10:
            continue
        if len(part)<.70*(b-a):
            continue
        # Three similar attacks must resolve into separate articulations.
        # Check the valleys and the body of each syllable against its peak.
        body = [np.percentile(db[a+round((j+.12)*beat*100):a+round((j+.71)*beat*100)],70) for j in range(3)]
        valley = [np.percentile(db[a+round((j-.31)*beat*100):a+round((j+.12)*beat*100)],18) for j in (1,2)]
        if min(body)<high-6 or min(body)-max(valley)<3:
            continue
        env = np.interp(np.arange(120)/40*beat*100+a, np.arange(len(db)),db)
        env = np.maximum(env,high-20)
        yield start,stop,env


def recover(root, path, key, data, token):
    candidates = groups(data,token)
    if not candidates:
        return []
    # This step is optional on machines without the analysis environment.
    try:
        import numpy as np
        import soundfile as sf
        grid = plistlib.loads((root/"analysis-v2"/(key+".plist")).read_bytes())
        beat = 60/grid["bpm"]
        meta = json.loads((root/"stems-audio"/(path.name+".json")).read_text())
        voice = root/"stems-audio"/(path.name+".wav")
        stat = path.stat()
        size,modified=grid["stamp"].split("-",1)
        if (int(size)!=stat.st_size or abs(float(modified)-stat.st_mtime)>.001
                or not .26 <= beat <= .78 or abs(stat.st_mtime-meta["modified"])>.001 or stat.st_size!=meta["size"]
                or grid["frames"]!=meta["frames"] or not voice.is_file()):
            return []
        if not path.samefile(meta["path"]):
            return []
    except (OSError, ImportError, KeyError, ValueError, TypeError, ZeroDivisionError, plistlib.InvalidFileException):
        return []
    fixes=[]
    lines,words = data["lines"],data["words"]
    with sf.SoundFile(voice) as wav:
        if wav.samplerate!=44100 or wav.frames!=grid["frames"]:
            return []
        for text, rows in candidates.items():
            regions={}
            for i in rows:
                opts=list(region(wav,lines[i],beat,np))
                if len(opts)==1:
                    regions[i]=opts[0]
            if len(regions)<3:
                continue
            # Require a shared whole-beat return, as
            # well as correlated syllables. Reject a different performance.
            def same(a,b):
                s,e,x=a
                t,u,y=b
                phase=(s-t)/beat
                if abs(phase-round(phase))>.23 or abs(e-s-u+t)>.27*beat:
                    return False
                corr=max(float(np.corrcoef(x[6:114],y[6+j:114+j])[0,1]) for j in range(-6,7))
                return corr>.51
            valid={i:v for i,v in regions.items()
                   if sum(same(v,w) for j,w in regions.items() if i!=j)>=2}
            if len(valid)<3:
                continue
            # Estimate the suffix from consensus across the undistorted
            # copies. Durations are measured in beats from the first vowel.
            times=[]
            for i in valid:
                l=lines[i]
                chunk=words[l["firstWord"]:l["firstWord"]+len(text)]
                seq=[(w["start"]-l["start"])/beat for w in chunk]
                if abs(seq[1]-1)<.34 and abs(seq[2]-2)<.36:
                    times.append(seq)
            if len(times)<2:
                continue
            shape=[0,1,2]+[round(median(col)*4)/4 for col in list(zip(*times))[3:]]
            if any(y-x<.25 or y-x>1.6 for x,y in zip(shape,shape[1:])):
                continue
            for i,(s,e,_) in valid.items():
                line=lines[i]
                if (i and s<lines[i-1]["end"]) or (i+1<len(lines) and e>lines[i+1]["start"]):
                    continue
                marks=[round(s+b*beat,6) for b in shape]+[round(e,6)]
                if not .34*beat<=marks[-1]-marks[-2]<=1.65*beat:
                    continue
                chunk=words[line["firstWord"]:line["firstWord"]+len(text)]
                if max(abs(t-w["start"]) for t,w in zip(marks,chunk))>1.0:
                    continue
                for j,w in enumerate(chunk):
                    if abs(w["start"]-marks[j])>.095:
                        w.update(confidence=min(.69,w["confidence"]),timing="estimated")
                    w.update(start=marks[j],end=marks[j+1])
                line.update(start=marks[0],end=marks[-1],confidence=min(.74,line["confidence"]))
                fixes.append(i)
    return sorted(fixes)
