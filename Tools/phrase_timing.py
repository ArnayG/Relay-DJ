"""Cross-script release verification for noisy Hindi and Punjabi recordings.

The reference never enters the acoustic model. Compare its folded pronunciation
with the independent stem decoder, then contrast each window against other
lines of the same song. This can handle a short intro offset or a release that
uses different word boundaries. A changed verse, verse reorder, translation
or unrelated song must not become a usable cue.
"""
from bisect import bisect_left
from collections import Counter, defaultdict
from statistics import median
import math
import re

if __package__:
    from . import indic_timing as indic, refine_lyrics as timing
else:
    import indic_timing as indic
    import refine_lyrics as timing


def window_matches(ref, guide, size):
    """Potential anchors in two phonetic streams, without repeated syllable floods."""
    available = guide.windows(size)
    for key, starts in ref.windows(size).items():
        targets = available.get(key, ())
        if max(len(starts), len(targets)) > 15:
            continue
        for i in starts:
            for j in targets:
                yield i, key, guide.time[j]-ref.time[i]


def locate(ref, guides):
    """Find a constant offset. Overlapping symbols can't vote several times."""
    peaks = [x for stream in guides for x in window_matches(ref,stream,5) if abs(x[2])<9]
    if len(peaks)<12:
        return None
    bins = Counter(round(delta*5) for _,_,delta in peaks)
    mode = max(bins, key=lambda j: sum(bins[k]*(4-abs(j-k)) for k in range(j-3,j+4)))
    local = [x for x in peaks if abs(x[2]-mode*.2)<.58]
    if not local:
        return None
    center = median(delta for _,_,delta in local)
    used, distinct, offsets = set(), set(), []
    for start,key,delta in sorted(local,key=lambda x: abs(x[2]-center)):
        if start in used:
            continue
        used.update(range(start-4,start+5))
        distinct.add(key)
        offsets.append(delta)
    if len(offsets)<12 or len(distinct)<9:
        return None
    delta = median(offsets)
    spread = median(abs(v-delta) for v in offsets)
    if spread>.25 or (abs(delta)>1.5 and (len(offsets)<30 or len(distinct)<15 or spread>.18)):
        return None
    # A chorus repeated throughout the recording can also line up one entire
    # phrase late. Count disjoint syllables unique to a single position in
    # this lyric. Require additional proof to correct a long intro mismatch.
    windows = ref.windows(5)
    starts = sorted({i for i,key,offset in peaks
                     if len(windows[key])==1 and abs(offset-delta)<.60})
    unique = []
    for i in starts:
        if not unique or unique[-1]+5<=i:
            unique.append(i)
    if len(unique)<(8 if abs(delta)>1.5 else 4):
        return None
    return dict(phoneticBlocks=len(offsets),distinctBlocks=len(distinct),
                uniqueBlocks=len(unique),phoneticOffset=delta,phoneticMAD=spread)


def similarity(row, sound):
    """Length-normalized ordered matches plus contiguous three-symbol support."""
    if min(len(row),len(sound))<4 or max(len(row),len(sound))>3*min(len(row),len(sound)):
        return 0.
    # Bit-parallel LCS, one column per symbol. No floating point matrix
    # allocation per lyric line or per comparison with an unrelated verse.
    masks = {}
    for index,char in enumerate(sound):
        masks[char] = masks.get(char,0) | (1<<index)
    state = 0
    for char in row:
        union = state | masks.get(char,0)
        state = union & ~(union-((state<<1)|1))
    count = state.bit_count() if hasattr(int,"bit_count") else bin(state).count("1")
    triples = {row[i:i+3] for i in range(len(row)-2)}
    return .78*count*2/(len(row)+len(sound)) + .22*sum(k in sound for k in triples)/len(triples)


def evidence(lines, words, rows, guide, delta):
    """Compare each observed passage to different lines from this release."""
    hits, partial = set(), set()
    alternatives = set(rows)
    for j,(line,row) in enumerate(zip(lines,rows)):
        nominal = words[line.right-1].end
        end = lines[j+1].t if j+1<len(lines) else nominal
        left = bisect_left(guide.time,line.t-.18+delta)
        right = bisect_left(guide.time,min(end+.12,nominal+1.5)+delta)
        sound = guide.text[left:right]
        score = similarity(row,sound)
        if score>.28:
            partial.add(j)
        if score<=.48:
            continue
        # A slight variation in one repeated line shouldn't compete with
        # itself. Still require a margin over the second-best competitor.
        rivals = sorted((similarity(q,sound) for q in alternatives if q!=row),reverse=True)
        if len(rivals)>=6 and (score-rivals[1]>.10 or (score>.66 and score-rivals[1]>.055)):
            hits.add(j)
    return hits, partial


def repeated_pickup(title, lines, ref, voice, delta):
    """A repeated title call can be chanted in a different language.

    Use only the exact reviewed release title, recurring on a series of
    isolated vocal pickups. The song must already have passed the verse
    contrast check independently. Quiet intervals are never lengthened.
    """
    title = re.split(r'\s+\(From\s+["“]', title, flags=re.I)[0]
    target = tuple(key for _,key in timing.parts(title))
    if not 2<=len(target)<=6 or len(set(target))<2:
        return {}
    indices = [j for j,line in enumerate(lines)
               if tuple(w.key for w in ref[line.left:line.right])==target]
    if len(indices)<6:
        return {}
    silence = math.ceil(.39/voice.hop)
    sustain = math.ceil(.29/voice.hop)
    peaks = [j*voice.hop for j in range(silence,len(voice.x)-sustain+1)
             if min(voice.x[j:j+sustain])>=.5 and max(voice.x[j-silence:j])<.5]
    found = {}
    for j in indices:
        near = [x-lines[j].t for x in peaks if abs(x-lines[j].t-delta)<.65]
        if len(near)==1:
            found[j] = near[0]
    if len(found)<max(5,.6*len(indices)):
        return {}
    center = median(found.values())
    if median(abs(x-center) for x in found.values())>.15:
        return {}
    return {j:found.get(j,center) for j in indices
            if all(voice.around(w.t+found.get(j,center),w.end+found.get(j,center))>.4
                   for w in ref[lines[j].left:lines[j].right])}


def placement(lines, words, sounds, sources):
    """Require the correct release, independently anchored across the song."""
    if not 12<=len(lines)<=240 or not 35<=len(words)<=1800:
        return None
    ref = indic.Stream(words)
    guides = [indic.Stream(q) for q in (sounds,sources.get("VOCALS"),sources.get("MIX")) if q]
    if not sounds or len(ref.text)>10000:
        return None
    metrics = locate(ref,guides)
    if not metrics:
        return None
    delta = metrics["phoneticOffset"]
    rows = ["".join(ref.keys[line.left:line.right]) for line in lines]
    tests = [evidence(lines,words,rows,guide,delta) for guide in guides]
    hits = set().union(*(direct for direct,_ in tests))
    distinct = {rows[j] for j in hits}
    if len(hits)<max(10,.30*len(lines)) or len(distinct)<9 or len(tests[0][0])<7:
        return None
    ordered = sorted(hits)
    span = lines[ordered[-1]].t-lines[ordered[0]].t
    gap = max(b-a-1 for a,b in zip([-1]+ordered,ordered+[len(lines)]))
    thirds = Counter(j*3//len(lines) for j in hits)
    if (span<.65*(lines[-1].t-lines[0].t) or gap>.25*len(lines)
            or any(thirds[block]<max(2,.03*len(lines)) for block in range(3))):
        return None
    partial = set().union(*(weak for _,weak in tests))
    offsets = defaultdict(list)
    for guide in guides:
        for length in (3,4):
            for index,key,d in window_matches(ref,guide,length):
                if abs(d-delta)>=.62:
                    continue
                j = words[ref.index[index]].line
                partial.add(j)
                if length==4:
                    offsets[j].append(d)
    repeated = {rows[j] for j,values in offsets.items() if len(values)>=2}
    supported = hits | set(offsets)
    shifts = {}
    for j,line in enumerate(lines):
        nearby = [k for k in supported if abs(lines[k].t-line.t)<=16]
        if not nearby:
            continue
        # No unsupported unique line outside the region of observed sound.
        if (j in supported or rows[j] in distinct or rows[j] in repeated
                or (j in partial and min(nearby)<j<max(nearby))):
            shifts[j] = delta+.4*(median(offsets[j])-delta) if j in offsets else delta
    metrics.update(phoneticLines=len(hits),distinctLines=len(distinct),acousticLines=len(tests[0][0]),
                   span=span,unheardRun=gap,decoder="MMS_FA+phrases")
    return shifts,metrics


def fit(candidate, sources, voice, scores, *, model="multilingual", path=None):
    """Display-only timing. Never turn approximate spellings into word cues."""
    if (candidate.get("source")!="LRCLIB" or not candidate.get("approved") or
            candidate.get("confidence",0)<.95 or not voice.x or sources.get("VDJ") or
            abs(candidate.get("resultDuration",0)-candidate["duration"])>2.5):
        return None
    lines,ref = timing.reference(candidate["lines"],candidate.get("words"))
    alphabet = {"multilingual":indic.MMS_LABELS,"english":indic.ENGLISH_LABELS}[model]
    sounds = indic.bursts(scores,6,alphabet=alphabet)
    result = placement(lines,ref,sounds,sources)
    if not result:
        return None
    shifts,metrics = result
    metrics["frameModel"] = model
    if model=="english":
        metrics["decoder"] = "WAV2VEC2_ASR_BASE_960H+phrases"
    delta = metrics["phoneticOffset"]
    shifts.update(repeated_pickup(candidate.get("title",""),lines,ref,voice,delta))
    responses = {}
    if path is not None:
        if __package__:
            from . import refrain_timing
        else:
            import refrain_timing
        responses = refrain_timing.responses(path,timing.ROOT,lines,ref,candidate["duration"])
    if responses:
        shifts.update({j:times[0]-lines[j].t for j,times in responses.items()})
        metrics["rhythmicSourceLines"] = sorted(lines[j].index for j in responses)
        metrics["rhythmicWords"] = 4*len(responses)
    metrics["supportedLines"] = len(shifts)
    duration = candidate["duration"]
    choices = []
    for fraction in (0.,.5,1.):
        words = indic.sustained(lines,ref,voice,duration,delta,fraction) if fraction else ref
        if fraction and words==ref:
            continue
        local = timing.merged(words,sources,voice,shifts)
        hits = {k:(obs,False,1) for k,(obs,_,context) in local.items()
                if context and obs.conf>=.50 and words[k].line in shifts
                and abs(obs.t-words[k].t-shifts[words[k].line])<=.60}
        for j,times in responses.items():
            for k,(start,end) in enumerate(zip(times,times[1:]),lines[j].left):
                w = words[k]
                hits[k] = timing.Word(w.text,w.key,start,end,.66),False,1
        details = dict(metrics,contextWords=len(hits),sustainFraction=fraction)
        fit = timing.phonetic_render(lines,words,sources,voice,duration,(shifts,hits,details))
        if fit:
            # Preserve the ordinary vowel lengths unless the singing extends
            # into a real uncovered section. Don't chase small changes in gaps.
            cost = details["remainingGaps"] - .35*details["onsets"] + 4*fraction
            choices.append((cost,fit))
    return min(choices,key=lambda item:item[0])[1] if choices else None
