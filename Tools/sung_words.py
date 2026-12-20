#!/usr/bin/env python3
"""Offline word timing against separated vocals. All clocks use source seconds.

The speech model sees only the local vocal stem, in bounded windows. Its
per-frame scores are independent of the lyrics and VirtualDJ timestamps.
The fitted words never replace the source text or gain Wordplay confidence.
"""
from __future__ import annotations
import argparse
from collections import Counter
import contextlib
import fcntl
from functools import lru_cache
import hashlib
import json
import math
import os
from pathlib import Path
import re
import sys
import tempfile
import time
import unicodedata

for variable in ("OMP_NUM_THREADS","MKL_NUM_THREADS","OPENBLAS_NUM_THREADS","VECLIB_MAXIMUM_THREADS"):
    os.environ.setdefault(variable,"1")
import numpy as np
import soundfile as sf

ROOT=Path(__file__).resolve().parents[1]/".build"
MODELS={
    "multilingual": ("model.pt","20ef12963ab4924bef49ac4fc7f58ad5da2ee43b2c11bc8c853c9b90ecdbc680"),
    "english": ("wav2vec2_fairseq_base_ls960_asr_ls960.pth","488fd4f16de84438ffc945334278c1b9fb9b7159a806c1080b16111a958c945d"),
}
RATE=16000
HOP=320
STEP=HOP/RATE
VERSION=1


def sha(path):
    return hashlib.sha256(os.fsencode(path)).hexdigest()


def file_digest(file):
    h=hashlib.sha256()
    with file.open("rb") as handle:
        for block in iter(lambda:handle.read(1024*1024),b""):
            h.update(block)
    return h.hexdigest()


def read(path):
    return json.loads(path.read_bytes())


def ready():
    marker=ROOT/"on-air"
    while True:
        if (ROOT/"phonetics/.pause").exists():
            raise InterruptedError("Paused by DJ")
        if not marker.exists() or time.time()-marker.stat().st_mtime>5:
            return
        time.sleep(.5)


class Frames:
    """One 50 Hz score stream. Context around each cut is discarded."""
    def __init__(self,name,device):
        self.name=name
        self.model=None
        self.device=device

    def load(self):
        if self.model is not None:
            return
        import torch
        import torchaudio
        torch.set_num_threads(1)
        root=ROOT/"phonetics"
        file,digest=MODELS[self.name]
        if file_digest(root/file)!=digest:
            raise ValueError("Unexpected alignment weights")
        args={"weights_only":True,"model_dir":str(root),"map_location":"cpu","progress":False}
        if self.name=="multilingual":
            bundle=torchaudio.pipelines.MMS_FA
            model=bundle.get_model(with_star=False,dl_kwargs=args)
        else:
            bundle=torchaudio.pipelines.WAV2VEC2_ASR_BASE_960H
            model=bundle.get_model(dl_kwargs=args)
        if self.device=="auto":
            self.device="mps" if torch.backends.mps.is_available() else "cpu"
        self.model=model.to(self.device).eval()

    def infer(self,wav):
        import torch
        self.load()
        voice,rate=sf.read(wav,dtype="float32",always_2d=True)
        if rate!=44100 or voice.shape[1]!=2 or not np.isfinite(voice).all():
            raise ValueError("Unexpected vocal format")
        from torchaudio.functional import resample
        audio=resample(torch.from_numpy(voice.mean(axis=1)),rate,RATE).numpy()
        del voice
        # Every encoder receptive field starts on a multiple of 320 samples.
        # Pad the right edge by the remaining 80 samples of its 400-sample
        # footprint. Comparing rounded durations loses a frame at every cut.
        frames=math.ceil(len(audio)/HOP)
        audio=np.pad(audio,(0,frames*HOP+80-len(audio)))
        results=[]
        with torch.inference_mode():
            for start in range(0,frames,750):
                ready()
                end=min(frames,start+750)
                left=max(0,start-75)
                right=min(frames,end+75)
                x=torch.from_numpy(audio[left*HOP:right*HOP+80])[None,:]
                try:
                    result=self.model(x.to(self.device))[0]
                except (NotImplementedError,RuntimeError):
                    if self.device=="cpu":
                        raise
                    self.device="cpu"
                    self.model=self.model.cpu()
                    result=self.model(x)[0]
                scores=result[0].float().log_softmax(-1).cpu().numpy()
                if scores.shape[0]!=right-left or not np.isfinite(scores).all():
                    raise ValueError("Encoder frame clock mismatch")
                results.append(np.clip(scores[start-left:end-left],-60,0).astype(np.float16))
        return np.concatenate(results)

    def scores(self,track,only_cached=False):
        path=ROOT/"stems-audio"/(track.name+".wav")
        meta=read(path.with_suffix(".json"))
        source=track.stat()
        if (source.st_size!=meta["size"] or abs(source.st_mtime-meta["modified"])>.001 or
            unicodedata.normalize("NFC",meta["path"])!=unicodedata.normalize("NFC",str(track))):
            raise ValueError("Vocal stem belongs to a different recording")
        st=path.stat()
        sig=np.array([1,source.st_size,source.st_mtime_ns,st.st_size,st.st_mtime_ns],dtype=np.int64)
        dest=ROOT/"phonetics"/self.name/(sha(track)+".npz")
        expected=math.ceil(int(meta["frames"])/882)
        if dest.exists():
            with contextlib.suppress(OSError,KeyError,ValueError):
                with np.load(dest,allow_pickle=False) as data:
                    if np.array_equal(data["signature"],sig):
                        out=data["scores"]
                        if (out.ndim==2 and abs(len(out)-expected)<=1 and
                            out.shape[1]==(28 if self.name=="multilingual" else 29) and np.isfinite(out).all()):
                            return out.astype(np.float32),True
        if only_cached:
            raise FileNotFoundError("No cached acoustic scores")
        values=self.infer(path)
        if abs(len(values)-expected)>1 or path.stat().st_mtime_ns!=st.st_mtime_ns:
            raise ValueError("Vocal clock changed during inference")
        dest.parent.mkdir(parents=True,exist_ok=True)
        with tempfile.NamedTemporaryFile(dir=dest.parent,delete=False) as tmp:
            np.savez(tmp,signature=sig,scores=values)
        os.replace(tmp.name,dest)
        return values.astype(np.float32),False


def approved_tracks(holdout=False):
    imported={unicodedata.normalize("NFC",k) for k in read(ROOT/"speech/virtualdj.json")} if holdout else set()
    for raw in read(ROOT/"hot-cues.json"):
        path=Path(raw)
        if not path.is_absolute() or not path.is_file():continue
        if holdout:
            if (unicodedata.normalize("NFC",raw) not in imported
                    or not (ROOT/"synced-lyrics"/(sha(path)+".json")).is_file()):continue
        else:
            p=ROOT/"refined-lyrics"/(sha(path)+".json")
            if not p.is_file() or not read(p).get("approved"):continue
        yield path


_romanizer=None


def _phonetics_path():
    base=ROOT/"phonetics/python"
    if base.is_dir() and str(base) not in sys.path:
        sys.path.insert(0,str(base))


@lru_cache(maxsize=1)
def _graphemes():
    # The optional multilingual tools include regex. An English-only install
    # can still prepare clocks without it. Native verifies the exact sequence.
    _phonetics_path()
    try:
        import regex
    except (ImportError,OSError):
        return None
    return regex.compile(r"\X")


def native_length(text):
    # Swift String.count treats a consonant and its vowel marks as one
    # character when deciding whether to retain a short linked word.
    pattern=None if text.isascii() else _graphemes()
    return len(text) if pattern is None else len(pattern.findall(text))


def latin(text):
    global _romanizer
    raw=text.casefold().replace("’","'").replace("‘","'")
    if any(ord(c)>0x2ff and c.isalpha() for c in raw):
        if _romanizer is None:
            _phonetics_path()
            import uroman
            _romanizer=uroman.Uroman()
        raw=_romanizer.romanize_string(raw)
    return re.sub("[^a-z']","",unicodedata.normalize("NFKD",raw.casefold())).strip("'")


def groups(words):
    """Overlapping groups with at most 5 s of target text and 2 context words."""
    start=0
    for i,w in enumerate(words):
        if i==len(words)-1 or words[i+1].s-w.e>.59 or w.e-words[start].s>=4.7 or i-start>=19:
            left,right=start,i+1
            for _ in range(2):
                if left>0 and words[left].s-words[left-1].e<.59:left-=1
                if right<len(words) and words[right].s-words[right-1].e<.59:right+=1
            yield start,i+1,left,right
            start=i+1


def align(seq,scores,model):
    """Propose changes only for words whose letters fit the vocal stem.

    Add an absorbing token on both sides of each group so untranscribed
    pickups and backing vocals need not be assigned to the first or last word.
    """
    import torch
    import torchaudio as ta
    labels=(ta.pipelines.MMS_FA.get_labels(star=None) if model=="multilingual" else
            ta.pipelines.WAV2VEC2_ASR_BASE_960H.get_labels())
    lookup={x.lower():j for j,x in enumerate(labels)}
    star=len(labels)
    text=[[lookup[c] for c in latin(w.text) if c in lookup] for w in seq]
    changes={}
    for start,end,left,right in groups(seq):
        lo=max(0,math.floor((seq[left].s-.64)/STEP))
        hi=min(len(scores),math.ceil((seq[right-1].e+.64)/STEP))
        heads={}
        tokens=[star]
        for i in range(left,right):
            chars=text[i]
            if not chars:continue
            if "|" in lookup and len(tokens)>1:tokens.append(lookup["|"])
            heads[i]=len(tokens),len(chars)
            tokens.extend(chars)
        tokens.append(star)
        if not heads or len(tokens)+sum(a==b for a,b in zip(tokens,tokens[1:]))>=hi-lo:continue
        local=scores[lo:hi]
        # Leaving an extra syllable uncovered costs less than displacing a
        # whole phrase. Use untouched acoustic posteriors for acceptance.
        top=local.max(axis=1,keepdims=True)
        extended=np.column_stack((local,top-.13)).astype(np.float32)
        extended[:,0]=np.maximum(extended[:,0],top[:,0]-1.40)
        path,prob=ta.functional.forced_align(torch.from_numpy(extended)[None],
                                            torch.tensor([tokens],dtype=torch.int32))
        spans=ta.functional.merge_tokens(path[0],prob[0].exp())
        if len(spans)!=len(tokens):continue
        support=[]
        aligned={}
        for i,(pos,n) in heads.items():
            matched=spans[pos:pos+n]
            conf=[k.score for k in matched]
            score=sum(conf)/n
            support.extend(conf)
            when=(lo+matched[0].start)*STEP+.0125
            until=(lo+matched[-1].end)*STEP+.0125
            if until-when>max(1.5,2*(seq[i].e-seq[i].s)):continue
            aligned[i]=(when,until,score,conf[0],n)
        quality=sum(support)/len(support)
        for i in range(start,end):
            if i in aligned:changes[i]=(*aligned[i],quality)
    return changes


def correct(seq,changes,duration,model,tune=None):
    """Keep weak words and uncorroborated sections at their previous times."""
    if not seq:return [],{}
    # A letter emission is an acoustic observation, not an audio edit.
    # Shrink towards the source clock, retaining consonant lead-in. A
    # trusted clock can move at most 300 ms and never pass another word.
    opt=dict(onset=-.040,minimum=.27,first=.16,group=.27,limit=.50,weight=.60)
    if model=="multilingual":opt.update(minimum=.25,first=.12,group=.24)
    if tune:opt.update(tune)
    revised=np.array([w.s for w in seq],dtype=float)
    selected={}
    for i,(at,end,score,edge,n,quality) in changes.items():
        proposed=max(0,at-opt["onset"])
        shift=proposed-seq[i].s
        if (quality<opt["group"] or score<opt["minimum"] or edge<opt["first"] or
                abs(shift)>opt["limit"] or n==1 and edge<.60):continue
        revised[i]+=opt["weight"]*shift
        selected[i]=(at,end,score)
    # Revert a crossed word instead of squeezing it to a 1 ms flash.
    for _ in range(len(selected)+1):
        reject=set()
        for i in np.flatnonzero(np.diff(revised)<.045):
            if i in selected:reject.add(i)
            if i+1 in selected:reject.add(i+1)
        if len(seq)-1 in selected and duration-revised[-1]<.045:reject.add(len(seq)-1)
        if not reject:break
        for i in reject:
            selected.pop(i,None);revised[i]=seq[i].s
    result=[]
    for i,w in enumerate(seq):
        when=float(revised[i])
        right=duration if i+1==len(seq) else float(revised[i+1])
        end=w.e
        if i in selected:
            _,attack,_=selected[i]
            end=max(when+.06,min(w.e+.18,max(w.e-.20,attack+.08)))
        if i+1 in selected and abs(w.e-seq[i+1].s)<.06:
            end=right
        end=min(right,max(when+.005,end))
        if end<=when:raise ValueError("Nonmonotonic source")
        result.append(w._replace(s=round(when,6),e=round(end,6)))
    return result,selected



# Store times and signatures only. No text is copied to this cache.
def word_digest(seq):
    data=b"\0".join(unicodedata.normalize("NFC",w.text).encode("utf-8") for w in seq)
    return hashlib.sha256(data).hexdigest()


def signature(path,words,source,duration,model):
    st=path.stat()
    wav=ROOT/"stems-audio"/(path.name+".wav")
    digest=file_digest(ROOT/"refined-lyrics"/(sha(path)+".json")) if source=="SYNC" else ""
    return dict(version=VERSION,model=model,key=sha(path),size=st.st_size,modified=st.st_mtime,
                duration=duration,vocalModified=wav.stat().st_mtime,source=source,
                reference=digest,wordsSHA256=word_digest(words))


def clocks(seq,corrected,duration):
    if len(seq)!=len(corrected):raise ValueError("Timing pass changed the word count")
    values=[]
    for w,new in zip(seq,corrected):
        if w.text!=new.text or w.c!=new.c:raise ValueError("Timing pass changed the words")
        values.append([w.s,w.e,new.s,new.e])
    return values


def verify(data,stamp,seq):
    if any(data.get(key)!=value for key,value in stamp.items()):return False
    rows=data.get("times")
    if not isinstance(rows,list) or len(rows)!=len(seq):return False
    end=0.
    for w,row in zip(seq,rows):
        if not isinstance(row,list) or len(row)!=4 or not all(type(v) in (int,float) and math.isfinite(v) for v in row):return False
        a,b,s,e=row
        if (abs(w.s-a)>.00001 or abs(w.e-b)>.00001 or not end<=s<e<=stamp["duration"]+.00001
                 or abs(a-s)>.30001 or abs(b-e)>.36001 or e-s<min(.004,b-a)-.00001):return False
        end=e
    return True


def write_file(file,record):
    file.parent.mkdir(parents=True,exist_ok=True)
    with tempfile.NamedTemporaryFile("w",dir=file.parent,delete=False) as tmp:
        json.dump(record,tmp,ensure_ascii=True,allow_nan=False,separators=(",",":"))
    os.replace(tmp.name,file)


def inputs(track,imported):
    # Use the same unshifted clock and order as the Mac. Explicitly authored
    # local subtitles and VirtualDJ clocks are never realigned here.
    import check_lyrics_quality as qa
    stat=track.stat()
    meta=read(ROOT/"stems-audio"/(track.name+".json"))
    duration=meta["frames"]/44100
    notes=[]
    # Supplemental sourceWordIndices point into the original recognition
    # before confidence, repetition or vocal-activity filtering.
    stem,stamps,original,_,initial=qa.inputs(ROOT,track,stat,imported,duration,notes,
                                         word_length=native_length)
    if not stem:return None
    key=sha(track)
    _,fit,status=qa.candidate(ROOT,key,stat,duration,stamps,original,notes)
    if status=="approved" and fit:
        raw=read(ROOT/"refined-lyrics"/(key+".json"))
        # Phrase evidence can come from either acoustic model. Keep the
        # model that found the clock instead of inferring a second language.
        mms=(raw.get("reason")=="phonetic" and
             raw.get("metrics",{}).get("frameModel","multilingual")=="multilingual")
        return fit,"SYNC",duration,mms
    if initial.get("LRC") or initial.get("VDJ"):return None
    source,sequence=qa.baseline(initial,duration)
    if source in ("MIX","VOCALS") and sequence:return sequence,source,duration,False
    return None


_SPANISH = frozenset("""
    al aqui cada como conmigo cuando del donde el ella eres ese eso estas este estoy
    hace haces hasta hay la las los mas muy nadie otra otro para pero por porque pues
    que quien quiero quiere se siempre sin soy tambien tengo tienes toda todo una unos voy
""".split())


def language(track,words,genres,pool,phonetic):
    # Most English music here is Latin script. Use the multilingual bundle
    # on Indian, Latin and non-Latin-language tracks. Do not translate or
    # transliterate any text for display.
    item=pool.get(str(track),pool.get(unicodedata.normalize("NFC",str(track)),{}))
    labels=set(item.get("genres",[]))|set(genres.get(track.name,[]))
    if phonetic or labels & {"Hindi + Punjabi","Latin","Reggaeton"}:return "multilingual"
    if any(ord(c)>0x2ff and c.isalpha() for w in words for c in w.text):return "multilingual"
    # Some imported tracks have no genre, and Spanish is still Latin script.
    # One borrowed phrase in an English song must not switch the aligner.
    if len(words)>=24:
        familiar=[token for w in words if (token:=latin(w.text)) in _SPANISH]
        if len(set(familiar))>=6 and len(familiar)>=.10*len(words):
            return "multilingual"
    return "english"


def usable_clock(seq,source,duration):
    if len(seq)<8 or not all(0<=w.s<w.e<=duration+.00001 for w in seq):
        return False
    for w,x in zip(seq,seq[1:]):
        if w.e<=x.s+.00001:
            continue
        # A mix transcript may overlap one weak word's tail with the next
        # onset at a decoding boundary. Retain both words and original
        # timestamps. correct() clips that tail to the next measured onset,
        # and verify() still checks every delta against the native limits.
        if (source not in ("VOCALS","MIX") or max(w.c,x.c)>.70 or
                x.s-w.s<.045 or w.e-x.s>.18 or x.e<=w.e):
            return False
    return True


def prepare(track,models,imported,genres,pool,options,*,defer_multilingual=False):
    record=inputs(track,imported)
    if not record:return "no-clock",0,0
    seq,source,duration,phonetic=record
    if not usable_clock(seq,source,duration):return "unsafe-clock",0,0
    name=language(track,seq,genres,pool,phonetic)
    if options.model!="auto" and options.model!=name:return "other-language",0,0
    if not (ROOT/"phonetics"/MODELS[name][0]).is_file():return "model-unavailable",0,0
    stamp=signature(track,seq,source,duration,name)
    dest=ROOT/"sung-words"/(sha(track)+".json")
    if dest.exists() and not options.force:
        with contextlib.suppress(OSError,ValueError,TypeError,AttributeError):
            result=read(dest)
            if verify(result,stamp,seq):
                count=sum(abs(r[0]-r[2])>.001 for r in result["times"])
                return "verified",count,len(seq)
    if options.verify:raise ValueError("No verified timing")
    if options.dry_run:return "needs-"+name,0,len(seq)
    if defer_multilingual and name=="multilingual":return "deferred",0,0
    if name not in models:
        # Keeping both large networks resident adds memory pressure to the
        # DJ's laptop. Recordings are grouped by language for this reason.
        models.clear()
        models[name]=Frames(name,options.device)
    scores,_=models[name].scores(track)
    proposed=align(seq,scores,name)
    if source=="SYNC" and phonetic:
        # A stem-measured rhythmic figure is more precise than the frame
        # model's guess about unfamiliar vocables. Preserve its attacks.
        raw=read(ROOT/"refined-lyrics"/(sha(track)+".json"))
        measured=set(raw.get("metrics",{}).get("rhythmicSourceLines",[]))
        for line in raw["lines"]:
            if line["sourceIndex"] in measured:
                first=line["firstWord"]
                for i in range(first,first+line["wordCount"]):
                    proposed.pop(i,None)
    revised,chosen=correct(seq,proposed,duration,name)
    # Require several independent supported tokens. For an instrumental,
    # wrong language or weak fit keep the old clock in its entirety.
    if len(chosen)<max(6,int(.08*len(seq))):
        revised=seq
    detail=dict(stamp,times=clocks(seq,revised,duration))
    if not verify(detail,stamp,seq):
        return "unsafe-output",0,len(seq)
    if signature(track,seq,source,duration,name)!=stamp:
        raise ValueError("The source changed while retiming")
    write_file(dest,detail)
    return name,sum(abs(w.s-v.s)>.001 for w,v in zip(seq,revised)),len(seq)


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("tracks",type=Path,nargs="*")
    p.add_argument("--device",choices=["auto","cpu","mps"],default="auto")
    p.add_argument("--model",choices=["auto",*MODELS],default="auto")
    p.add_argument("--limit",type=int)
    p.add_argument("--dry-run",action="store_true")
    p.add_argument("--verify",action="store_true")
    p.add_argument("--force",action="store_true")
    opts=p.parse_args()
    if opts.force and opts.verify:p.error("Choose either verification or a rebuild")
    import check_lyrics_quality as qa
    imported={qa.canonical(k):v for k,v in qa.read(ROOT/"speech/virtualdj.json",{}).items()}
    genres=qa.read(ROOT/"genres.json",{})
    pool=qa.read(ROOT/"record-pool.json",{})
    seq=list(dict.fromkeys(t.resolve() for t in opts.tracks)) if opts.tracks else qa.recordings(ROOT)
    seq.sort(key=lambda f:language(f,[],genres,pool,False))
    if opts.limit is not None:seq=seq[:opts.limit]
    models={}
    stats=Counter()
    adjusted=total=0
    with (ROOT/".sung-words").open("a") as lock:
        try:fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        except BlockingIOError:
            print("Word timing already running",flush=True)
            return 2
        # Accurate model selection can depend on the validated text. A
        # missing genre should never repeatedly evict and reload two networks.
        pending = list(seq)
        for position,path in enumerate(pending):
            t=time.monotonic()
            i=sum(stats.values())+1
            try:
                ready()
                defer = position<len(seq) and opts.model=="auto" and language(path,[],genres,pool,False)=="english"
                mode,count,n=prepare(path,models,imported,genres,pool,opts,defer_multilingual=defer)
                if mode=="deferred":
                    pending.append(path)
                    continue
                stats[mode]+=1
                adjusted+=count;total+=n
                print(f"{i}/{len(seq)} {sha(path)[:10]} {mode} {count}/{n} words {time.monotonic()-t:.2f}s",flush=True)
            except (InterruptedError,KeyboardInterrupt):return 130
            except (OSError,KeyError,TypeError,ValueError,RuntimeError,ImportError,AttributeError) as exc:
                stats["failed"]+=1
                print(f"{i}/{len(seq)} {sha(path)[:10]} ERROR {type(exc).__name__}",flush=True)
    print(json.dumps(dict(status=dict(stats),adjusted=adjusted,words=total)),flush=True)
    return int(bool(stats["failed"] or stats["unsafe-output"]))


if __name__=="__main__":
    sys.exit(main())
