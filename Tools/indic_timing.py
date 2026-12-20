"""Find conservative timing evidence across Indic and Roman spellings.

Only folded character streams are compared. Word identities and display
strings stay in the original scripts. The phonetic alphabet is deliberately
lossy, so no result from this module constitutes a Wordplay anchor.
"""
from __future__ import annotations

from bisect import bisect_left
from collections import Counter, defaultdict
from dataclasses import dataclass, replace
from functools import lru_cache
from pathlib import Path
import re
from statistics import median
import sys
import unicodedata

INDIC = re.compile(r"[\u0900-\u097f\u0a00-\u0a7f]")

# MMS_FA without the optional star token. Column 0 is the CTC blank.
MMS_LABELS = "-aienoutsrmkldghybpwcvjzf'qx"
# WAV2VEC2_ASR_BASE_960H. Column 1 is the word boundary.
ENGLISH_LABELS = "-|etaonihsrdlumwcfgypbvk'xjqz"


@dataclass(frozen=True)
class Burst:
    key: str
    t: float
    end: float
    conf: float


def bursts(scores, gap, *, alphabet=MMS_LABELS):
    """Decode observed sounds before consulting any candidate lyrics.

    Greedy CTC decoding removes consecutive identical frames before blanks.
    These short groups help match similar spellings. They are never displayed
    or used as a transcription. The stem model emits one frame every 20 ms.
    """
    import numpy as np
    if (alphabet not in (MMS_LABELS, ENGLISH_LABELS) or
            scores.ndim != 2 or scores.shape[1] != len(alphabet) or not len(scores)
            or not np.isfinite(scores).all() or scores.max() > .001):
        raise ValueError("Unexpected cached acoustic scores")
    labels = scores.argmax(axis=1)
    peaks = np.flatnonzero((labels != 0) & (labels != np.r_[0,labels[:-1]]))
    probabilities = np.exp(scores[peaks,labels[peaks]])
    result,letters,confidence = [],[],[]
    first = last = None

    def emit():
        if letters:
            result.append(Burst("".join(letters),first*.02+.0125,last*.02+.055,
                                sum(confidence)/len(confidence)))

    for tick,probability in zip(peaks.tolist(),probabilities.tolist()):
        letter = alphabet[labels[tick]]
        if not letter.isalpha():
            continue
        if first is None or tick-last>gap or tick-first>=24:
            emit()
            letters,confidence,first = [],[],tick
        letters.append(letter)
        confidence.append(probability)
        last = tick
    emit()
    return result


@lru_cache(maxsize=1)
def romanizer():
    # Optional, local only. Installing this tool never downloads a model.
    base = Path(__file__).resolve().parents[1]/".build/phonetics/python"
    if base.is_dir() and str(base) not in sys.path:
        sys.path.insert(0, str(base))
    import uroman
    return uroman.Uroman()


@lru_cache(maxsize=8192)
def folded(word):
    """Fold spelling differences for comparison, never for publication."""
    value = word if word.isascii() else romanizer().romanize_string(word)
    value = re.sub("[^a-z]", "", unicodedata.normalize("NFKD",value.lower()))
    # Alternate representations of long vowels, aspiration and schwas.
    for a,b in (("ee","i"),("oo","u"),("w","v"),("q","k"),("ch","c"),("zh","j"),("sh","s"),("z","j")):
        value = value.replace(a,b)
    value = re.sub(r"(.)\1+", r"\1", value)
    value = re.sub(r"([kgtcjpdb])h", r"\1", value)
    value = re.sub("[iye]", "i", value)
    value = re.sub("[ou]", "u", value)
    value = re.sub(r"(.)\1+", r"\1", value)
    return re.sub("(?<=.)a", "", value) or "#"


class Stream:
    """Retain the link from each comparison symbol to its source word."""
    def __init__(self, words):
        self.keys = [folded(w.key) for w in words]
        self.text = "".join(self.keys)
        self.index = []
        self.time = []
        for i,(key,w) in enumerate(zip(self.keys,words)):
            self.index.extend([i]*len(key))
            self.time.extend(w.t+j*(w.end-w.t)/len(key) for j in range(len(key)))

    def windows(self, size):
        result = defaultdict(list)
        for i in range(len(self.text)+1-size):
            if self.time[i+size-1]-self.time[i]>=1.8:
                continue
            key = self.text[i:i+size]
            if "#" not in key and len(set(key))>=min(3,size-1):
                result[key].append(i)
        return result

    def boundary(self, i):
        return i==0 or self.index[i]!=self.index[i-1]


@dataclass(frozen=True,order=True)
class Match:
    a: int
    b: int
    delta: float
    unique: bool


def matches(a,b,size):
    target = b.windows(size)
    for key,starts in a.windows(size).items():
        local = target.get(key)
        if not local or max(len(starts),len(local))>25:
            continue
        for i in starts:
            for j in local:
                delta = b.time[j]-a.time[i]
                tail = b.time[j+size-1]-a.time[i+size-1]
                if abs(delta)<=2 and abs(tail-delta)<1:
                    yield Match(i,j,delta,len(starts)==1)


def clock(a,b,ref,speech,lines):
    """One small release offset, corroborated across distinct sung phrases."""
    blocks = list(matches(a,b,5))
    if len(blocks)<13:
        return None

    def support(offset):
        return sum((1.8 if p.unique else 1.)*(.3+speech[b.index[p.b]].conf)*
                   max(0.,1-abs(p.delta-offset)/.65) for p in blocks)
    mode = max((j*.1 for j in range(-15,16)),key=support)
    # Neither overlapping n-grams nor repeated hooks count as independent
    # confirmations. The surviving blocks must occur in order in BOTH streams.
    chosen = []
    for p in sorted(blocks,key=lambda p:(not p.unique,abs(p.delta-mode),p.a)):
        if abs(p.delta-mode)>.73:
            continue
        pos = bisect_left(chosen,p)
        if pos and (chosen[pos-1].a+5>p.a or chosen[pos-1].b+5>p.b):
            continue
        if pos<len(chosen) and (p.a+5>chosen[pos].a or p.b+5>chosen[pos].b):
            continue
        chosen.insert(pos,p)
    if len(chosen)<max(13,len(a.text)*.018):
        return None
    evidence = {ref[a.index[p.a]].line for p in chosen}
    distinct = [p for p in chosen if p.unique]
    if (len(evidence)<max(6,.20*len(lines)) or len(distinct)<6 or
            len({ref[a.index[p.a]].line for p in distinct})<4):
        return None
    span = ref[a.index[chosen[-1].a]].t-ref[a.index[chosen[0].a]].t
    offset = median(p.delta for p in chosen)
    jitter = median(abs(p.delta-offset) for p in chosen)
    if span<max(18,.62*(ref[-1].t-ref[0].t)) or abs(offset)>1.1 or jitter>.38:
        return None
    ordered = sorted(evidence)
    unheard = max(right-left-1 for left,right in zip([-1]+ordered,ordered+[len(lines)]))
    diagnostics = dict(phoneticBlocks=len(chosen),uniqueBlocks=len(distinct),
                       phoneticLines=len(evidence),unheardRun=unheard,span=round(span,5),
                       phoneticOffset=round(offset,5),phoneticMAD=round(jitter,5))
    return offset,diagnostics


def sustained(lines,ref,voice,duration,offset,amount):
    """Test slower pacing when the same vocal continues past a short line.

    The reference clock assumes ~430 ms per word. A sung line may span a
    whole bar or more. Do not stretch past a pause, the next line, or a
    timestamp supplied with the reference.
    """
    result = list(ref)
    for j,line in enumerate(lines):
        group = ref[line.left:line.right]
        if any(w.conf for w in group):
            continue
        start,finish = group[0].t+offset,group[-1].end+offset
        width = finish-start
        following = lines[j+1].t+offset if j+1<len(lines) else duration
        limit = min(following,start+2.2*width,finish+3.1,duration)
        if limit-finish<.22 or start<0 or width<=0:
            continue
        tail = max(0,int(finish/voice.hop))
        for u in range(tail,min(int(limit/voice.hop),len(voice.x))):
            if (u-tail)*voice.hop>.38:
                break
            if voice.x[u]>.45:
                tail = u+1
        extension = tail*voice.hop-finish
        if extension<.22:
            continue
        stretch = 1+amount*extension/width
        zero = group[0].t
        for i,w in enumerate(group):
            result[line.left+i] = replace(w,t=zero+(w.t-zero)*stretch,
                                          end=zero+(w.end-zero)*stretch)
    return result


def locate(lines,ref,speech,voice,tagged=False):
    """Infer words only after establishing a common clock for this edition."""
    if len(lines)<12 or len(speech)<max(30,.18*len(ref)) or not voice.x:
        return None
    if not tagged and sum(bool(INDIC.search(w.key)) for w in ref+speech)<8:
        return None
    try:
        a,b = Stream(ref),Stream(speech)
    except (ImportError,OSError):
        # Optional transliteration unavailable. Retain existing recognition.
        return None
    result = clock(a,b,ref,speech,lines)
    if not result:
        return None
    offset,diagnostics = result
    # The shorter windows cannot approve a song. They only locate local
    # letter and word boundaries consistent with the already confirmed clock.
    by_line,starts = defaultdict(list),defaultdict(list)
    for p in matches(a,b,4):
        if abs(p.delta-offset)>.73:
            continue
        for i,j in zip(range(p.a,p.a+4),range(p.b,p.b+4)):
            k,c = a.index[i],b.index[j]
            delta = b.time[j]-a.time[i]
            if abs(delta-offset)>.70:
                continue
            by_line[ref[k].line].append(delta)
            if speech[c].conf>=.35 and a.boundary(i) and b.boundary(j):
                starts[k].append(c)
    hits = {}
    latest = -1
    for k in sorted(starts):
        c = Counter(starts[k]).most_common(1)[0][0]
        if (c>latest and a.keys[k][:2]==b.keys[c][:2]
                and abs(speech[c].t-ref[k].t-offset)<.55):
            hits[k] = speech[c],False,1
            latest = c

    def tokens(line):
        return tuple(w.key for w in ref[line.left:line.right])
    repeated = {tokens(lines[k]) for k in by_line}
    partial = {ref[a.index[p.a]].line for p in matches(a,b,3) if abs(p.delta-offset)<.65}
    times = [w.t for w in speech]
    shifts = {}
    for j,line in enumerate(lines):
        words = ref[line.left:line.right]
        if sum(voice.around(w.t+offset,w.end+offset)>.41 for w in words)<.60*len(words):
            continue
        shift = offset
        if j in by_line:
            if line.left in hits:
                shift = hits[line.left][0].t-words[0].t
            else:
                shift += .33*(median(by_line[j])-offset)
        else:
            # Never draw a blank verse simply because the recording length
            # matches. Either this exact refrain is proved elsewhere, or there
            # is partial support here and a stronger match on each side.
            near = [k for k in by_line if abs(lines[k].t-line.t)<=15]
            if not near or (tokens(line) not in repeated and
                            (j not in partial or min(near)>j or max(near)<j)):
                continue
            lo = bisect_left(times,line.t+offset+.08)
            hi = bisect_left(times,words[-1].end+offset-.10)
            if hi-lo>=max(6,.85*len(words)) and sum(w.conf for w in speech[lo:hi])>.8*(hi-lo):
                continue
        shifts[j] = shift
    diagnostics.update(contextWords=len(hits),supportedLines=len(by_line))
    return shifts,hits,diagnostics
