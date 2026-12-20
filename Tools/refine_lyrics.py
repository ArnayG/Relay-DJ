#!/usr/bin/env python3
"""Fit approved, timed lyric lines to local word clocks. No network, audio or models.

The input clock belongs to a different release. Unique phrases can move by
many seconds while a radio or video edit can insert or remove an entire verse.
Use ordered phrase matches to find those sections before looking for individual
words. Never promote interpolated word times to transition cues.

Run without arguments to process approved synced-lyrics candidates that
belong to the current local library. --verify is read-only. --low-impact
paces newly fitted tracks. The output stays under .build/refined-lyrics.
Each result binds both the recording and provider file to their stamps.
Only words marked "anchor" can exceed the app's 0.75 cue threshold.
Lines with sourceIndex -1 keep the raw local source and its row indices.
For otherwise rejected Indic lyrics, optional local uroman transliteration
helps compare scripts. It never changes the displayed text or creates cues.
"""
from __future__ import annotations
import argparse
from bisect import bisect_left, bisect_right
from collections import Counter, defaultdict
from dataclasses import dataclass
from functools import lru_cache
import hashlib
import json
import math
import os
from pathlib import Path
import re
from statistics import median
import tempfile
import time
import unicodedata

ROOT = Path(__file__).resolve().parents[1] / ".build"
VERSION, ALGORITHM = 1, 10
SOURCES = ("VOCALS", "VDJ", "MIX")
STAMP_KEYS = ("vocalModified", "vdjModified", "mixModified")
MIN_WORD = .041
TAG = re.compile(r"<\d{1,3}:[0-5]?\d(?:[.:]\d{1,3})?>")
HEADING = re.compile(r"^\s*\[[^\]]+\]\s*$")


def token(word):
    # Indic vowels, nukta, virama and Gurmukhi nasalization are semantic.
    # Neither \w nor isalnum alone is adequate for joining these marks.
    value = unicodedata.normalize("NFKC", word.casefold())
    return "".join(c for c in value if c.isalnum() or unicodedata.category(c)[0] == "M")


def parts(text):
    pieces = []
    prefix = ""
    for word in text.split():
        normalized = token(word)
        if any(c.isalnum() for c in normalized):
            pieces.append((prefix+word, normalized))
            prefix = ""
        elif pieces:
            pieces[-1] = (pieces[-1][0]+" "+word, pieces[-1][1])
        else:
            prefix += word+" "
    return pieces


def units(key):
    n = sum(c.isalnum() for c in key)
    return 1 + .18 * min(7, max(0, n-1))


@dataclass
class Word:
    text: str
    key: str
    t: float
    end: float
    conf: float
    line: int = -1


@dataclass
class Line:
    index: int
    t: float
    text: str
    left: int
    right: int


def reference(rows, provider=()):
    if not isinstance(rows, list) or len(rows) > 2000:
        raise ValueError("Invalid reference")
    lines, words = [], []
    for i, row in enumerate(rows):
        t = row["start"]
        if not math.isfinite(t) or (i and t < rows[i-1]["start"]) or not isinstance(row["text"], str):
            raise ValueError("Invalid line")
        body = TAG.sub("", row["text"]).strip()
        if not body or HEADING.fullmatch(body):
            continue
        # Some LRC files duplicate timestamps verbatim for backing vocals.
        if lines and t == lines[-1].t and body == lines[-1].text:
            continue
        pieces = parts(body)
        if not pieces:
            continue
        if len(pieces)>80 or any(len(w)>96 for w, _ in pieces) or len(words)+len(pieces)>6500:
            raise ValueError("Implausible reference size")
        end = min(t+.43*len(pieces)+.08, rows[i+1]["start"] if i+1<len(rows) else math.inf)
        step = max(.1, end-t)/sum(units(key) for _, key in pieces)
        left, at = len(words), t
        for text, key in pieces:
            finish = at + step*units(key)
            words.append(Word(text, key, at, finish, 0, len(lines)))
            at = finish
        lines.append(Line(i, t, body, left, len(words)))
    if provider:
        provider_clocks(lines, words, provider)
    return lines, words


def provider_clocks(lines, ref, provider):
    """Keep native word clocks where the complete normalized line agrees.

    A provider may return a translated or censored word stream as well as
    line text. A mismatch must not displace the next line or inject new text.
    """
    if not isinstance(provider, list) or len(provider)>9000:
        return
    try:
        marks = [(w["start"],w["end"],token(w["word"])) for w in provider]
        if (any(not 0<=a<b<=7300 or b-a>18 for a,b,_ in marks)
                or any(a[0]>b[0] for a,b in zip(marks,marks[1:]))):
            return
    except (KeyError,TypeError,AttributeError):
        return
    starts = [mark[0] for mark in marks]
    previous = 0
    for line in lines:
        words = ref[line.left:line.right]
        near = max(previous,bisect_left(starts, line.t-3.6))
        window = range(near,bisect_left(starts,line.t+3.6))
        for j in sorted(window,key=lambda i:abs(starts[i]-line.t)):
            selected = marks[j:j+len(words)]
            if [m[2] for m in selected]!=[w.key for w in words]:
                continue
            for word, (start,end,_) in zip(words,selected):
                word.t,word.end,word.conf = start,end,1.
            previous = j+len(selected)
            break


class Activity:
    """The precomputed stem RMS ratio envelope at 10 Hz, not a phoneme clock."""
    def __init__(self, values=(), hop=.1):
        if not .02 <= hop <= .25 or not all(0<=v<=1 for v in values):
            raise ValueError("Invalid activity")
        self.x = values
        self.hop = hop

    def around(self, t, end):
        if not self.x:
            return .78
        left = max(0, int((t-.065)/self.hop))
        right = math.ceil((min(t+.4, end)+.08)/self.hop)
        return max(self.x[left:right], default=0)

    def onset(self, t, before=.23, after=.28):
        # Compensate only for an unambiguous rising edge. Do not snap
        # consonants to every vowel or to an isolated one-bin artifact.
        best, score = t, .32
        for j in range(max(1, math.ceil((t-before)/self.hop)),
                       min(len(self.x)-1, int((t+after)/self.hop)+1)):
            rise = min(self.x[j], self.x[j+1])-self.x[j-1]
            rank = rise-.75*abs(j*self.hop-t)
            if rank>score:
                best, score = self.hop*j, rank
        return best

    def interpolate(self, keys, start, end):
        """Assign absent words to voiced intervals, preserving minimum lengths."""
        if not keys:
            return []
        total = sum(units(key) for key in keys)
        left = max(0, int(start/self.hop))
        right = min(len(self.x), math.ceil(end/self.hop))
        times, mass = [start], [0.]
        for j in range(left, right):
            at = min(end, (j+1)*self.hop)
            mass.append(mass[-1]+(at-times[-1])*(.12 + self.x[j]))
            times.append(at)
        out, filled = [], 0.
        for i, key in enumerate(keys):
            ratio = filled/total
            at = start + (end-start)*ratio
            if len(mass)>2 and mass[-1]>0 and ratio:
                target = ratio*mass[-1]
                j = bisect_left(mass, target, lo=1)
                ratio2 = (target-mass[j-1])/(mass[j]-mass[j-1])
                warped = times[j-1]+(times[j]-times[j-1])*ratio2
                at += .78*(warped-at)
            out.append(max(out[-1]+MIN_WORD if i else start,
                           min(end-(len(keys)-i)*MIN_WORD, at)))
            filled += units(key)
        return out


def transcript(rows, duration, activity, fixes=None):
    if not isinstance(rows, list) or len(rows)>12000:
        raise ValueError("Invalid word source")
    result = []
    for i, row in enumerate(rows):
        if not isinstance(row,dict) or not isinstance(row.get("word"),str):
            raise ValueError("Malformed word")
        # Recognition occasionally joins a repeated syllable into one giant
        # token. The deck rejects that word while keeping its neighbors.
        if len(row["word"])>64:
            continue
        start, end = (fixes or {}).get(i, (row["start"], row["end"]))
        conf = row["confidence"]
        if not (0<=start<end<=duration+.12 and .24<=conf<=1):
            continue
        if activity.around(start, end)<.13:
            continue
        items = parts(row["word"])
        for j, (text, key) in enumerate(items):
            step = (min(duration, end)-start)/len(items)
            if step>.018:
                result.append(Word(text, key, start+j*step, start+(j+1)*step, conf,i))
    return sorted(result, key=lambda w:w.t)


def section_hypotheses(lines, ref, sources):
    """Compare repeated sections before choosing individual word matches.

    One recording may include a spoken intro or an additional breakdown. Give
    coherent neighboring phrases a common clock, with a cost for each abrupt
    edit. A single refrain repeated elsewhere cannot pull the timeline over to
    that performance unless nearby lines also support the alternate offset.
    """
    pairs = defaultdict(list)
    for name, speech in sources.items():
        for a,b in zip(speech,speech[1:]):
            if b.t-a.t<1.65 and a.key!=b.key and min(a.conf,b.conf)>.31:
                quality = (.76 if name=="MIX" else 1.)*(.44+.28*(a.conf+b.conf))
                pairs[a.key,b.key].append((name,a.t,b.t,quality))
    # Each state holds score, local time, offset, predecessor, reference row.
    frontier = [(0.,-1.,0.,None,-1)]
    for j,line in enumerate(lines):
        votes = []
        for i in range(line.left,line.right):
            for d in (-1,1):
                k = i+d
                if not 0<=k<len(ref) or abs(ref[i].t-ref[k].t)>1.65:
                    continue
                left, right = sorted((i,k))
                matches = pairs[ref[left].key,ref[right].key]
                if len(matches)>120:
                    continue
                for name,a,b,score in matches:
                    offset = (a if i==left else b)-ref[i].t
                    if abs(offset)<85:
                        votes.append((offset,i,name,score))
        if not votes:
            continue
        # A half-second histogram identifies promising clocks. Consolidate
        # nearby bins and count each source/word pair once per hypothesis.
        bins = Counter(round(offset*2) for offset,*_ in votes)
        options = []
        for bucket,_ in bins.most_common(28):
            center = bucket*.5
            if any(abs(center-s)<.54 for _,s in options):
                continue
            agree = {}
            for offset,i,name,quality in votes:
                key = i,name
                if abs(offset-center)<.68 and (key not in agree or
                        abs(offset-center)<abs(agree[key][0]-center)):
                    agree[key] = offset,quality
            timing = [v[0] for v in agree.values()]
            initial = [v[0] for (i,_),v in agree.items() if i==line.left]
            offset = median(initial) if initial else median(timing)
            n = line.right-line.left
            strength = sum(v[1] for v in agree.values())/(n+.85)
            reward = min(1.72,strength)*(1-.001*abs(offset))
            options.append((reward,offset))
        updated = []
        for reward,offset in sorted(options,reverse=True)[:14]:
            t = ref[line.left].t+offset
            if t<-.3:
                continue
            best, prior = -math.inf, None
            for state in frontier:
                score, previous, shift, _, earlier = state
                if earlier>=0:
                    if previous+max(.17,(lines[earlier].right-lines[earlier].left)*.068)>=t:
                        continue
                    delta = max(0,abs(offset-shift)-.018*(line.t-lines[earlier].t))
                    score -= min(1.24,.32*delta**2)+min(.38,.008*delta)
                if score>best:
                    best, prior = score, state
            if prior is not None:
                updated.append((best+reward,t,offset,prior,j))
        frontier = sorted(frontier+updated,key=lambda state:state[0],reverse=True)[:32]
    chosen = {}
    state = frontier[0]
    while state[-1]>=0:
        chosen[state[-1]] = state[2]
        state = state[3]
    return chosen


def ordered(ref, speech, predictions):
    """Sparse maximum-weight common subsequence on the chosen local clock."""
    if not speech:
        return {}
    bykey = defaultdict(list)
    positions = defaultdict(list)
    for j, w in enumerate(speech):
        bykey[w.key].append(j)
        positions[w.key].append(w.t)
    counts = Counter(w.key for w in ref)
    tree = [(-1., -1)]*(len(speech)+1)
    nodes = []

    def prefix(k):
        best = (0., -1)
        while k>0:
            best = max(best, tree[k])
            k -= k & -k
        return best

    for i, w in enumerate(ref):
        if w.line not in predictions:
            continue
        target = w.t+predictions[w.line]
        lo = bisect_left(positions[w.key],target-1.16)
        hi = bisect_right(positions[w.key],target+1.16)
        for j in reversed(bykey[w.key][lo:hi]):
            obs = speech[j]
            delta = abs(obs.t-target)
            adjacent = 0
            for d in (-1, 1):
                if (0<=i+d<len(ref) and 0<=j+d<len(speech)
                        and ref[i+d].key==speech[j+d].key
                        and abs(ref[i+d].t-w.t)<1.8 and abs(speech[j+d].t-obs.t)<1.8
                        and ref[i+d].key!=w.key):
                    adjacent += 1
            rare = counts[w.key]==1 and len(bykey[w.key])==1 and len(w.key)>=5
            weight = (.7+adjacent*.72+rare*.4)/(1+(delta/.60)**2)
            score, prev = prefix(j)
            score += weight*(.4+.6*obs.conf)
            cursor = len(nodes)
            nodes.append((i, j, prev, adjacent))
            j += 1
            while j<len(tree):
                tree[j] = max(tree[j], (score, cursor))
                j += j & -j
    _, cursor = prefix(len(speech))
    out = {}
    while cursor>=0:
        i, j, cursor, adjacent = nodes[cursor]
        out[i] = (speech[j], adjacent)
    return out


def merged(ref, sources, activity, predictions):
    votes = defaultdict(list)
    for name, speech in sources.items():
        for i, (w, adjacent) in ordered(ref, speech, predictions).items():
            support = activity.around(w.t, w.end)
            rank = w.conf+.19*adjacent+.13*support+{"VOCALS":.09, "VDJ":.10, "MIX":0}[name]
            votes[i].append((rank, w, name, adjacent))
    result = {}
    for i, group in votes.items():
        def rank(vote):
            return vote[0]+.32*sum(abs(vote[1].t-other[1].t)<.2 for other in group)
        _, best, name, adjacent = max(group, key=rank)
        peers = sum(abs(best.t-other[1].t)<.2 for other in group)-1
        reliable = (best.conf>=.61 and (peers or adjacent)
                    and (name!="MIX" or peers or (adjacent==2 and best.conf>=.86))
                    and activity.around(best.t, best.end)>=.32)
        result[i] = (best, bool(reliable), adjacent)
    return result


def clock(lines, ref, hits):
    """Consensus offsets in several sections, without spanning a hard edit."""
    observations = {}
    for j, line in enumerate(lines):
        keys = [k for k in range(line.left,line.right) if k in hits and hits[k][0].conf>=.45]
        if len(keys)<2 and not (keys and hits[keys[0]][2] and len(ref[keys[0]].key)>=3):
            continue
        offsets = [hits[k][0].t-ref[k].t for k in keys]
        # The start of a synced line should describe its first word. Uniform
        # word spacing inside it is a weak prior and must not overrule that.
        if keys[0]==line.left and abs(offsets[0]-median(offsets))<.85:
            offsets.extend([offsets[0]]*len(keys))
        intercept = median(offsets)
        if median(abs(x-intercept) for x in offsets)<.53:
            observations[j] = intercept

    stable = {}
    for j, shift in observations.items():
        neighbors = sorted((abs(lines[j].t-lines[k].t), k)
                           for k in observations if k!=j)[:8]
        nearby = [observations[k] for dt,k in neighbors if dt<=50 and
                  abs(observations[k]-shift) <= .89+.012*dt]
        if len(nearby)>=2 or (nearby and len(observations)<=6):
            stable[j] = shift
    if len(stable)<3:
        return {}, stable, 0
    indexes = sorted(stable)
    result, cuts = {}, 0
    for a,b in zip(indexes, indexes[1:]):
        if abs(stable[b]-stable[a])>1.55+.022*(lines[b].t-lines[a].t):
            cuts += 1
    for j, line in enumerate(lines):
        if j in stable:
            result[j] = stable[j]
            continue
        p = bisect_left(indexes,j)
        lo, hi = indexes[max(0,p-1)], indexes[min(p,len(indexes)-1)]
        left, right = lines[lo].t, lines[hi].t
        if lo==hi:
            if abs(line.t-left)<=9:
                result[j] = stable[lo]
        elif abs(stable[hi]-stable[lo])>1.55+.022*(right-left):
            # The missing lines might be precisely what was cut. Do not
            # fabricate a continuous tempo ramp from the old clock to the new.
            continue
        elif right-left<=34 or min(line.t-left,right-line.t)<7:
            result[j] = stable[lo]+(stable[hi]-stable[lo])*(line.t-left)/max(.01,right-left)
    return result, stable, cuts


def fit_clock(lines, ref, sources, voice):
    sections = section_hypotheses(lines,ref,sources)
    seeds = merged(ref,sources,voice,sections)
    shifts, stable, cuts = clock(lines,ref,seeds)
    if not stable:
        return seeds, shifts, stable, cuts
    # A long run of repeated choruses can consume every path of the section
    # search. Compare the dominant unbroken clock on the *whole* recording.
    # Keep it only when it actually explains more matching phrase evidence.
    mode = Counter(round(x) for x in stable.values()).most_common(1)[0][0]
    center = median(x for x in stable.values() if abs(x-mode)<.96)
    if cuts or len(shifts)<.8*len(lines):
        straight = merged(ref,sources,voice,dict.fromkeys(range(len(lines)),center))
        def support(matches):
            return sum(1+.5*reliable for _,reliable,adjacent in matches.values() if adjacent)
        if support(straight)>support(seeds)*1.04:
            simpler = clock(lines,ref,straight)
            if simpler[0]:
                seeds = straight
                shifts, stable, cuts = simpler
    # If exact words disappear for an entire sung section, a coherent clock
    # plus strong stem support can still establish line-level captions. Never
    # cross a detected edit or project into an instrumental outro.
    if (voice.x and not cuts and len(stable)>=max(6,len(lines)*.32)
            and sum(abs(v-center)<.9 for v in stable.values())>=len(stable)*.76):
        missing = {}
        for j,line in enumerate(lines):
            if j in shifts:
                continue
            marks = ref[line.left:line.right]
            if sum(voice.around(w.t+center,w.end+center)>.49 for w in marks)>=.6*len(marks):
                missing[j] = center
        if len(missing)>=.7*(len(lines)-len(shifts)):
            shifts.update(missing)
    return seeds, shifts, stable, cuts


def consensus(ref, sources):
    """Independent recognizers agreeing on a unique trigram can repair local drift.

    A repeated chorus must never produce a hard anchor. Keep its disambiguation
    with the section and word passes, where the temporal context is available.
    """
    def distinct(stream, local):
        phrases = {}
        for i in range(len(stream)-2):
            triple = stream[i:i+3]
            key = tuple(w.key for w in triple)
            if key in phrases:
                phrases[key] = None
            elif (len(set(key))>=2 and (not local or (min(w.conf for w in triple)>=.68
                  and max(b.t-a.end for a,b in zip(triple,triple[1:]))<=1.2))):
                phrases[key] = i
            else:
                phrases[key] = None
        return {key:i for key,i in phrases.items() if i is not None}
    if len(sources)<2:
        return {}
    candidates = defaultdict(list)
    anchors = distinct(ref,False)
    for name,stream in sources.items():
        for key,j in distinct(stream,True).items():
            if key in anchors:
                for d in range(3):
                    candidates[anchors[key]+d].append((stream[j+d],name))
    trusted = {}
    for i,entries in candidates.items():
        pairs = [(abs(a.t-b.t),a,b) for a,x in entries for b,y in entries
                 if x!=y and abs(a.t-b.t)<=.42]
        if pairs:
            _,a,b = min(pairs,key=lambda p:p[0])
            trusted[i] = Word(a.text,a.key,(a.t+b.t)/2,(a.end+b.end)/2,(a.conf+b.conf)/2)
    return trusted


def apply_consensus(lines,ref,shifts,pairs):
    for j,line in enumerate(lines):
        at = [i for i in range(line.left,line.right) if i in pairs]
        if not at:
            continue
        offsets = [pairs[i].t-ref[i].t for i in at]
        offset = offsets[0] if at[0]==line.left else median(offsets)
        if j in shifts and abs(offset-shifts[j])<=3.5:
            shifts[j] = offset
        elif len(at)>=2 and j not in shifts and any(
                k in shifts and abs(offset-shifts[k])<=2.65 for k in (j-1,j+1)):
            shifts[j] = offset


def render(lines, ref, shifts, hits, duration, voice):
    scheduled = []
    available = 0.
    for j, line in enumerate(lines):
        if j not in shifts:
            continue
        shift = shifts[j]
        t = ref[line.left].t+shift
        if line.left in hits and abs(hits[line.left][0].t-t)<.64:
            t = hits[line.left][0].t
        elif voice.x:
            t = voice.onset(t)
        # An interior word supported by two independent timing sources may
        # precede the nominal onset or extend into the next line's interval.
        # Reserve space on both sides before interpolating surrounding words.
        proven = [k for k in range(line.left,line.right) if k in hits and hits[k][2]==3]
        if proven:
            t = min(t,hits[proven[0]][0].t-(proven[0]-line.left)*MIN_WORD)
        # Keep actual vocal gaps, even between matches of the same refrain.
        if t<-.2 or t>=duration:
            continue
        t = max(available,t)
        if scheduled and t-scheduled[-1][0] < (scheduled[-1][1].right-scheduled[-1][1].left)*MIN_WORD:
            continue
        if voice.x and not any(voice.around(ref[k].t+shift, ref[k].end+shift)>=.27
                               for k in range(line.left,line.right)):
            continue
        scheduled.append((t, line))
        if proven:
            available = hits[proven[-1]][0].t+(line.right-proven[-1])*MIN_WORD

    words, output = [], []
    for j, (start,line) in enumerate(scheduled):
        limit = scheduled[j+1][0] if j+1<len(scheduled) else duration
        n = line.right-line.left
        if limit-start<n*MIN_WORD:
            continue
        keys = [ref[k].key for k in range(line.left,line.right)]
        matched = {}
        prev, index = start, 0
        for i,k in enumerate(range(line.left,line.right)):
            if k not in hits:
                continue
            item, reliable, context = hits[k]
            # Avoid isolated coincidences dragging short words away from
            # known neighbors. Ordered matches across sources can disagree.
            if (not context and not reliable and abs(item.t-ref[k].t-shifts[ref[k].line])>.47):
                continue
            if (item.t>=prev+MIN_WORD*(i-index)-.000001
                    and item.t<=limit-(n-i)*MIN_WORD and (i or abs(item.t-start)<.001)):
                matched[i] = (item, reliable)
                prev, index = item.t, i
        # Word timing supplied by the source is useful in ASR gaps only
        # after shifting it to the local section. It cannot authorize cues.
        known = [w.t-ref[line.left+i].t for i,(w,ok) in matched.items() if ok]
        delta = median(known) if known else shifts[ref[line.left].line]
        if ref[line.left].conf and abs(delta-shifts[ref[line.left].line])<.42:
            for i,k in enumerate(range(line.left,line.right)):
                if i in matched:
                    continue
                a,b = ref[k].t+delta, ref[k].end+delta
                before = max((x for x in matched if x<i), default=0)
                after = min((x for x in matched if x>i), default=n)
                left = matched[before][0].t if before in matched else start
                right = matched[after][0].t if after in matched else limit
                if (left+MIN_WORD*(i-before)<=a<=right-MIN_WORD*(after-i)
                        and voice.around(a,b)>=.23 and (i or abs(a-start)<.001)):
                    matched[i] = (Word(ref[k].text,ref[k].key,a,b,1.),False)
            matched = dict(sorted(matched.items()))
        last = max(matched, default=-1)
        # Never sustain a short final word for the entire instrumental gap.
        end = min(limit, max(start+n*MIN_WORD, ref[line.right-1].end+shifts[ref[line.left].line]))
        if last>=0:
            tail = matched[last][0]
            if last==n-1:
                end = min(limit, max(tail.t+MIN_WORD, min(tail.end,tail.t+1.48)))
            else:
                end = min(limit,max(end,tail.t+(n-last)*.18,tail.t+(n-last)*MIN_WORD))
        end = max(end,start+n*MIN_WORD)
        at = [None]*n
        # Treat established matches as hard boundaries. Only stretch absent
        # words, using the local level curve to avoid centering them on rests.
        for k, (item, _) in matched.items():
            at[k] = item.t
        after = 0
        for k in list(matched)+[n]:
            stop = end if k==n else at[k]
            if after<k:
                left = start
                if after:
                    prior = matched[after-1][0]
                    left = min(stop-(k-after)*MIN_WORD, max(prior.t+MIN_WORD,
                               min(prior.end,prior.t+.48, prior.t+(stop-prior.t)/(k-after+1)*1.4)))
                at[after:k] = voice.interpolate(keys[after:k],left,stop)
            after = k+1

        first = len(words)
        for i,k in enumerate(range(line.left,line.right)):
            finish = at[i+1] if i+1<n else end
            if i in matched:
                item, reliable = matched[i]
                finish = min(finish, max(at[i]+MIN_WORD,item.end))
                quality = .76+.22*item.conf if reliable else .68
                timing = "anchor" if reliable else "estimated"
            else:
                quality, timing = (.60,"estimated") if matched else (.49,"line")
            # A long word interval can cover a genuine silent instrumental gap.
            if finish-at[i]>.54 and voice.x:
                lo = int((at[i]+.18)/voice.hop)
                hi = min(len(voice.x)-2,int(finish/voice.hop))
                for u in range(lo,hi):
                    if max(voice.x[u:u+3])<.15:
                        finish = max(at[i]+MIN_WORD,u*voice.hop)
                        break
            # Consensus times and clipped endings can describe a different
            # interval than the original observations. Check the final window.
            if timing=="anchor" and voice.around(round(at[i],6),round(finish,6))<.32:
                quality,timing = .68,"estimated"
            words.append(dict(word=ref[k].text,start=round(at[i],6),end=round(finish,6),
                              confidence=round(quality,5),line=len(output),timing=timing))
        score = sum(w["confidence"] for w in words[first:])/n
        output.append(dict(index=len(output),sourceIndex=line.index,text=line.text,
                           start=words[first]["start"],end=words[-1]["end"],
                           confidence=round(score,5),firstWord=first,wordCount=n))
    return words, output


def resolve_endings(words,lines,sources,voice,duration):
    """Retain stretched syllables that line-wise interpolation would rush.

    Look for a contiguous suffix matching the local release. The singer may
    hold the penultimate word over several beats before delivering the last
    one. Without ordered lexical or independent timing evidence, leave it.
    """
    if not voice.x:
        return 0
    starts = {name:[w.t for w in feed] for name,feed in sources.items()}
    updated = 0
    for j,line in enumerate(lines):
        end = lines[j+1]["start"] if j+1<len(lines) else duration
        if end-line["end"]<1.35:
            continue
        first = line["firstWord"]
        stop = first+line["wordCount"]
        keys = [token(w["word"]) for w in words[first:stop]]
        choices = []
        for origin,stream in sources.items():
            i = bisect_left(starts[origin],words[stop-1]["start"]+.22)
            while i<len(stream) and stream[i].t<min(end,words[stop-1]["start"]+2.9):
                if stream[i].key==keys[-1] and stream[i].conf>=.58:
                    suffix=[]
                    for d in range(min(5,len(keys),i+1)):
                        w = stream[i-d]
                        old = words[stop-1-d]
                        if (w.key!=keys[-1-d] or w.conf<.50 or w.end>end+.06 or w.end-w.t>2.05
                                or w.t<old["start"]-.22 or (d and suffix[-1].t-w.end>.98)
                                or voice.around(w.t,w.end)<.4):
                            break
                        suffix.append(w)
                    if suffix:
                        choices.append((origin,list(reversed(suffix))))
                        break
                i+=1
        best = None
        for name,run in choices:
            peer = any(n!=name and abs(run[-1].t-alt[-1].t)<.32 for n,alt in choices)
            if (not peer and (len({w.key for w in run})<2 or
                              sum(w.conf for w in run)<.75*len(run))):
                continue
            if words[stop-1]["timing"]=="anchor" and not peer:
                continue
            left = stop-len(run)
            if (len(run)>1 and abs(run[0].t-words[left]["start"])>.72 and not peer):
                continue
            if (run[0].t<(words[left-1]["end"] if left else 0)
                    or any(a.end>b.t+.000001 for a,b in zip(run,run[1:]))):
                continue
            if run[-1].end<line["end"]+.18:
                continue
            rank = len(run) + peer + sum(w.conf for w in run)/len(run)
            if not best or rank>best[0]:
                best = rank,run
        if best:
            _,run = best
            for item,w in zip(words[stop-len(run):stop],run):
                item.update(start=round(w.t,6),end=round(min(end,w.end),6))
            line.update(start=words[first]["start"],end=words[stop-1]["end"])
            updated+=1
    return updated


def local_runs(speech, voice):
    """Keep contiguous, intelligible material, without stock ASR repetition."""
    current = []
    for w in speech+[None]:
        if current and (not w or w.t-current[-1].end>.86 or w.line!=current[-1].line+1
                        or w.t<current[-1].end-.000001):
            yield current
            current = []
        if (w and (w.conf>=.58 or (w.conf>=.4 and len(w.key)<=3))
                and .026<w.end-w.t<=2 and voice.around(w.t,w.end)>=.33):
            current.append(w)


def supplement(words, lines, sources, voice, duration):
    """Recover real local phrases omitted from the synced edition.

    Work only in gaps between intact reference lines. Never append a repeated
    partial word from an adjacent line, mix two ASR streams inside a phrase,
    or use this evidence to trigger a word-based transition.
    """
    if not lines:
        return words,lines
    combined, output = [], []
    starts = {name:[w.t for w in feed] for name,feed in sources.items()}
    for j in range(len(lines)+1):
        left = lines[j-1]["end"] if j else 0
        right = lines[j]["start"] if j<len(lines) else duration
        options = []
        if right-left>=.88:
            for origin, speech in sources.items():
                lo = bisect_left(starts[origin],left+.045)
                hi = bisect_left(starts[origin],right-.045)
                candidates = [w for w in speech[lo:hi] if w.end<=right-.045]
                groups = []
                for run in local_runs(candidates,voice):
                    if combined and run[0].key==token(combined[-1]["word"]) and run[0].t-left<.2:
                        run = run[1:]
                    if run and j<len(lines) and run[-1].key==token(words[lines[j]["firstWord"]]["word"]) and right-run[-1].end<.2:
                        run = run[:-1]
                    if not run:
                        continue
                    keys = [w.key for w in run]
                    if (len(run)>3 and max(Counter(keys).values())>.55*len(run)
                            or any(len(run)>=4*k and keys[:3*k]==keys[k:4*k] for k in range(1,7))):
                        continue
                    # A held call-and-response can contain only one or two
                    # words. Require stronger evidence than for a full phrase.
                    if len(run)<3 or len(set(keys))<3:
                        def second_vote(w):
                            for other, stream in sources.items():
                                if other==origin:
                                    continue
                                pos = bisect_left(starts[other],w.t-.3)
                                for peer in stream[pos:pos+4]:
                                    if peer.t>w.t+.3:
                                        break
                                    if peer.key==w.key and peer.conf>=.72:
                                        return True
                            return False
                        if (len(run)>4 or min(w.conf for w in run)<.72
                                or not (origin=="VDJ" or all(second_vote(w) for w in run)
                                        or (len(set(keys))>=2 and min(w.conf for w in run)>.94))):
                            continue
                    threshold = {"VDJ":.66,"VOCALS":.79,"MIX":.86}[origin]
                    if sum(w.conf for w in run)>=threshold*len(run):
                        groups.append(run)
                if groups:
                    strength = sum(w.conf for group in groups for w in group)
                    options.append((strength*{"VDJ":1.15,"VOCALS":1.08,"MIX":1}[origin],origin,groups))
        if options:
            # An inserted video interlude can have a lead voice recognized
            # on the mix and later words only on the stem. Keep disjoint
            # phrases from both instead of picking one stream for the gap.
            selected = []
            for _,origin,groups in sorted(options,key=lambda x:-x[0]):
                for group in groups:
                    if not any(group[0].t<run[-1].end+.15 and group[-1].end>run[0].t-.15
                               for _,run in selected):
                        selected.append((origin,group))
            for origin,group in sorted(selected,key=lambda x:x[1][0].t):
                for start in range(0,len(group),8):
                    run = group[start:start+8]
                    first = len(combined)
                    for w in run:
                        combined.append(dict(word=w.text,start=round(w.t,6),end=round(w.end,6),
                                             confidence=.67,timing="estimated",line=len(output)))
                    output.append(dict(index=len(output),sourceIndex=-1,origin=origin,
                                       sourceWordIndices=[w.line for w in run],
                                       start=combined[first]["start"],end=combined[-1]["end"],
                                       text=" ".join(w.text for w in run),confidence=.67,
                                       firstWord=first,wordCount=len(run)))
        if j<len(lines):
            row = lines[j]
            a, n = row["firstWord"],row["wordCount"]
            new = dict(row,index=len(output),firstWord=len(combined))
            combined.extend(dict(w,line=len(output)) for w in words[a:a+n])
            output.append(new)
    return combined,output


def coverage(clock, voice):
    """Duration of sustained vocal holes and number of phonation attacks covered."""
    hop, level = voice.hop, voice.x
    covered = bytearray(len(level))
    times = []
    for start,end in clock:
        lo = max(0,math.ceil((start-.2)/hop-.5))
        hi = min(len(level),math.floor((end+.2)/hop+.5)+1)
        if hi>lo:
            covered[lo:hi] = b"\x01"*(hi-lo)
        times.append(start)
    missing, run, last, onsets = 0,0,-10,0
    quiet = math.ceil(.39/hop)
    strong = math.ceil(.29/hop)
    for i,x in enumerate(level):
        if x>=.5 and not covered[i]:
            run += 1
            last = i
        elif covered[i] or (i-last)*hop>.3:
            if run*hop>=2:
                missing += run
            run = 0
        if (i>=quiet and i+strong<=len(level) and x>=.5 and level[i-1]<.5
                and max(level[i-quiet:i])<.5 and min(level[i:i+strong])>=.5):
            j = bisect_left(times,i*hop-.25)
            onsets += int(j<len(times) and times[j]<=i*hop+.25)
    return round((missing+(run if run*hop>=2 else 0))*hop,4),onsets


def previous_clock(sources, duration):
    """Estimate the Mac's existing caption coverage, including mix gap fills."""
    def kept(name):
        return [w for w in sources.get(name,[]) if w.conf>=.45 and .018<=w.end-w.t<=2]
    def strength(words):
        good = [w for w in words if w.conf>=.65]
        return 2*len({int(w.t/5) for w in good})+len({w.key for w in good})

    priority = kept("VDJ")
    if priority:
        return [(w.t,w.end) for w in priority]
    lead, mix = kept("VOCALS"), kept("MIX")
    if not lead or (mix and strength(lead)<max(8,.65*strength(mix))):
        return [(w.t,w.end) for w in mix]
    spans = [(w.t,w.end) for w in lead]
    starts = [w.t for w in mix]
    for a,b in zip([0.]+[w.end+.35 for w in lead], [w.t-.35 for w in lead]+[duration]):
        if b-a<2:
            continue
        block = []
        for w in mix[bisect_left(starts,a):bisect_left(starts,b)]+[None]:
            if w and (w.end>b or w.conf<.65):
                continue
            if block and (not w or w.t-block[-1].end>1):
                if (len(block)>=4 and len({v.key for v in block})>=3
                        and sum(v.conf for v in block)>=.85*len(block)):
                    spans.extend((v.t,v.end) for v in block)
                block = []
            if w:
                block.append(w)
    return sorted(spans)


def fit_version(rows, sources, activity, duration, provider):
    """Pure timing fit. Rejections carry numeric diagnostics and no text."""
    lines, ref = reference(rows,provider)
    metrics = dict(inputWords=len(ref),inputLines=len(lines),providerWords=sum(w.conf>0 for w in ref))
    def reject(reason):
        return dict(approved=False, reason=reason, confidence=0., metrics=metrics,words=[],lines=[])

    if len(lines)<3 or len(ref)<9 or not sources:
        return reject("insufficient-evidence")
    if activity.x and sum(x>=.45 for x in activity.x)*activity.hop < 2:
        return reject("no-sustained-voice")
    seeds, shifts, stable, cuts = fit_clock(lines,ref,sources,activity)
    metrics.update(phraseWords=len(seeds),stableLines=len(stable),cuts=cuts)
    if not shifts:
        return reject("no-stable-clock")
    span = lines[max(stable)].t-lines[min(stable)].t
    seed_keys = {ref[k].key for k in seeds if ref[k].line in stable and seeds[k][2]}
    ratio = len(stable)/len(lines)
    metrics.update(span=round(span,4),distinct=len(seed_keys),firstOffset=round(stable[min(stable)],5),
                   lastOffset=round(stable[max(stable)],5),stableFraction=round(ratio,5))
    if (len(seed_keys)<5 or span<min(12,.45*(lines[-1].t-lines[0].t))
            or ratio<.20 or (len(stable)<5 and len(lines)>10)):
        return reject("sparse-phrase-evidence")
    # A radio remix can reuse one perfect chorus with completely different
    # verses. Do not let its repetitions green-light unrelated text.
    phrases = [(a.key,b.key) for a,b in zip(ref,ref[1:])]
    frequencies = Counter(phrases)
    singles = [i for i,pair in enumerate(phrases) if frequencies[pair]==1]
    support = sum(i in seeds and i+1 in seeds and ref[i].line in stable for i in singles)
    metrics.update(uniquePairs=len(singles),uniqueMatches=support)
    if len(singles)>=20 and support<max(4,len(singles)*.055):
        return reject("chorus-only-match")
    confirmed = consensus(ref,sources)
    apply_consensus(lines,ref,shifts,confirmed)
    hits = merged(ref,sources,activity,shifts)
    corrected = 0
    for i,item in confirmed.items():
        line = ref[i].line
        if line in shifts and abs(item.t-(ref[i].t+shifts[line]))<=1.65:
            hits[i] = (item,True,3)
            corrected += 1
    metrics["consensusWords"] = corrected
    contextual = sum(bool(m[2]) for m in hits.values())
    cover = contextual/len(ref)
    if cover<.105 or contextual<7:
        return reject("unrelated-transcript")
    words, result = render(lines,ref,shifts,hits,duration,activity)
    # Some apparently valid timed files only contain a snippet near the
    # middle of a song. Keep the local fallback when most high-confidence
    # speech outside that excerpt would otherwise disappear from the stage.
    if words:
        heard = {int(w.t//4) for stream in sources.values() for w in stream if w.conf>.68}
        low,high = words[0]["start"]-4,words[-1]["end"]+4
        explained = sum(low<=bucket*4+2<=high for bucket in heard)/max(1,len(heard))
        metrics["spanCoverage"] = round(explained,5)
        if len(heard)>=9 and explained<.59:
            return reject("partial-source")
    anchors = sum(w["timing"]=="anchor" for w in words)
    vocal = sum(activity.around(w["start"],w["end"])>=.3 for w in words)/max(1,len(words))
    fraction = len(words)/len(ref)
    metrics.update(contextWords=contextual,anchorWords=anchors,matchFraction=round(cover,5),
                   wordCoverage=round(fraction,5),voiceCoverage=round(vocal,5))
    if (len(result)<3 or fraction<.65 or vocal<.56 or anchors<5
            or anchors/len(ref)<.075 or (not activity.x and cover<.27)):
        return reject("weak-word-timing")
    metrics["sustainedEndings"] = resolve_endings(words,result,sources,activity,duration)
    words,result = supplement(words,result,sources,activity,duration)
    metrics["localWords"] = sum(line["wordCount"] for line in result if line["sourceIndex"]==-1)
    if activity.x:
        old = previous_clock(sources,duration)
        before,rises = coverage(old,activity)
        after,new_rises = coverage([(w["start"],w["end"]) for w in words],activity)
        metrics.update(priorGaps=before,remainingGaps=after,priorOnsets=rises,onsets=new_rises)
        if after>before+2 or new_rises+2<rises:
            return reject("lost-vocal-coverage")
    score = .18+.25*cover+.18*ratio+.16*vocal+.12*fraction+.10*anchors/len(ref)
    if score<.62:
        return reject("weak-alignment")
    return dict(approved=True,reason="matched",confidence=round(score,5),metrics=metrics,
                words=words,lines=result)


def refine(rows, sources, activity, duration, provider=()):
    """Compare the two clocks against the same recording before choosing.

    The provider's line and enhanced-word records may describe different
    editions. A denser timestamp file is not necessarily the better clock.
    """
    enhanced = fit_version(rows,sources,activity,duration,provider)
    if not provider or not enhanced["metrics"].get("providerWords"):
        return enhanced
    basic = fit_version(rows,sources,activity,duration,())

    def rank(result):
        m = result["metrics"]
        onset = (m.get("onsets",0)+3)/(m.get("priorOnsets",0)+3)
        residual = m.get("remainingGaps",0)/max(1,duration)
        score = (result["confidence"]+.12*m.get("wordCoverage",0)+.06*min(1.3,onset)
                 -.18*residual-.009*m.get("cuts",0)+.004*bool(m.get("providerWords")))
        return result["approved"],score
    return max((enhanced,basic),key=rank)


def phonetic_fit(candidate, sources, activity, tagged=False, *, acoustic=None):
    """Recover otherwise rejected Hindi/Punjabi lines on the same release.

    Only independent observations from the local stem can prove a match.
    Keep the original speech for the coverage comparison even when a second
    decoder supplies the observations. These times are display-only.
    """
    duration = candidate["duration"]
    seconds = candidate.get("resultDuration")
    guide = sources.get("VOCALS") if acoustic is None else acoustic
    if (not candidate.get("approved") or candidate.get("source")!="LRCLIB" or
            candidate.get("confidence",0)<.95 or type(seconds) not in (int,float) or
            not abs(duration-seconds)<1.5 or not guide or (acoustic is not None and not tagged) or
            not activity.x or sources.get("VDJ")):
        return None
    if __package__:
        from . import indic_timing
    else:
        import indic_timing
    lines,ref = reference(candidate["lines"],candidate.get("words"))
    result = indic_timing.locate(lines,ref,guide,activity,tagged)
    if not result:
        return None
    base = result[2]
    def trial(amount):
        adjusted = indic_timing.sustained(lines,ref,activity,duration,base["phoneticOffset"],amount)
        if adjusted==ref:
            return None
        test = indic_timing.locate(lines,adjusted,guide,activity,tagged)
        if not test or abs(test[2]["phoneticOffset"]-base["phoneticOffset"])>.35:
            return None
        # Full extension is a last resort, requiring additional phrase
        # evidence. A long loud instrumental cannot establish its own clock.
        if amount==1 and (test[2]["phoneticBlocks"]<1.15*base["phoneticBlocks"]
                         or test[2]["phoneticMAD"]>.20):
            return None
        test[2]["sustainFraction"] = amount
        return phonetic_render(lines,adjusted,sources,activity,duration,test)

    initial = phonetic_render(lines,ref,sources,activity,duration,result)
    slower = trial(.5)
    if initial and slower:
        def support(fit):
            m = fit["metrics"]
            return m["phoneticBlocks"]*(1-m["phoneticMAD"])*m["wordCoverage"]
        return max((initial,slower),key=support)
    return initial or slower or trial(1.)


def phonetic_render(lines,ref,sources,activity,duration,result):
    shifts,hits,metrics = result
    words,output = render(lines,ref,shifts,hits,duration,activity)
    fraction = len(words)/len(ref)
    if fraction<.70 or len(output)<.65*len(lines) or metrics["supportedLines"]<.4*len(lines):
        return None
    supported = sum(activity.around(w["start"],w["end"])>=.3 for w in words)/len(words)
    before,rises = coverage(previous_clock(sources,duration),activity)
    after,new_rises = coverage([(w["start"],w["end"]) for w in words],activity)
    if supported<.80 or after>before+2 or new_rises+2<rises:
        return None
    metrics.update(inputWords=len(ref),inputLines=len(lines),anchorWords=0,
                   providerWords=sum(w.conf>0 for w in ref),wordCoverage=round(fraction,5),
                   voiceCoverage=round(supported,5),priorGaps=before,remainingGaps=after,
                   priorOnsets=rises,onsets=new_rises)
    score = .45+.14*fraction+.12*metrics["phoneticLines"]/len(lines)+.06*supported
    if score<.62:
        return None
    return dict(approved=True,reason="phonetic",confidence=round(min(score,.74),5),
                metrics=metrics,words=words,lines=output)


def mtime(file):
    try:
        return file.stat().st_mtime
    except FileNotFoundError:
        return 0


def digest(path):
    return hashlib.sha256(str(path).encode("utf-8")).hexdigest()


def read_json(file):
    return json.loads(file.read_bytes())


@lru_cache(maxsize=2)
def regional_tracks(pool, modified):
    """Limit the all-Latin comparison to tracks tagged Hindi + Punjabi."""
    if not modified:
        return set()
    try:
        rows = read_json(pool)
        return {unicodedata.normalize("NFC",path) for path,info in rows.items()
                if "Hindi + Punjabi" in info.get("genres",())}
    except (OSError,TypeError,ValueError,AttributeError):
        return set()


def file_inputs(root, path, *, reviewed=None):
    data = path.stat()
    key = digest(path)
    base = path.name+".json"
    src = root/"synced-lyrics"/(key+".json") if reviewed is None else reviewed
    info = src.stat()
    blob = src.read_bytes()
    candidate = json.loads(blob)
    if (candidate["version"]!=1 or candidate.get("approved") is not True
            or candidate["source"]!="LRCLIB" or type(candidate["id"]) is not int
            or candidate["key"]!=key or not .8<=candidate["confidence"]<=1
            or not abs(candidate["modified"]-data.st_mtime)<.001
            or candidate["size"]!=data.st_size or not 1<candidate["duration"]<=7200
            or not isinstance(candidate["lines"],list)):
        raise ValueError("Unverified candidate")
    files = dict(stemModified=root/"stems-audio"/base, vocalModified=root/"speech"/"vocals"/base,
                 vdjModified=root/"speech"/"virtualdj.json", mixModified=root/"speech"/"words"/base,
                 alignmentModified=root/"alignment"/base)
    stamp = dict(version=VERSION,algorithm=ALGORITHM,key=key,modified=data.st_mtime,size=data.st_size,
                 source="LRCLIB",id=candidate["id"],sourceSize=info.st_size,sourceModified=info.st_mtime,
                 sourceSHA256=hashlib.sha256(blob).hexdigest(),duration=candidate["duration"],
                 **{name:mtime(file) for name,file in files.items()})
    pool = root/"record-pool.json"
    stamp["regional"] = unicodedata.normalize("NFC",str(path)) in regional_tracks(pool,mtime(pool))
    return candidate, stamp, files


def load_sources(path, files, stamp, imported):
    duration = stamp["duration"]
    voice = Activity()
    normalize = lambda s: unicodedata.normalize("NFC",str(s))
    has_stem = stamp["stemModified"]>0
    if has_stem:
        meta = read_json(files["stemModified"])
        if (meta["version"]!=1 or meta["size"]!=stamp["size"]
                or normalize(meta["path"])!=normalize(path)
                or not abs(meta["modified"]-stamp["modified"])<.001
                or meta["sampleRate"]!=44100 or not abs(meta["frames"]/44100-duration)<.06
                or abs(len(meta["activity"])*meta["hop"]-duration)>.6):
            raise ValueError("Mismatched stem metadata")
        voice = Activity(meta["activity"],meta["hop"])
    table = {}
    if has_stem and stamp["alignmentModified"]:
        side = read_json(files["alignmentModified"])
        if (side["version"]==1 and side.get("algorithm")==2 and side["size"]==stamp["size"]
                and abs(side["modified"]-stamp["modified"])<.001 and side["frames"]==meta["frames"]
                and abs(side["stemModified"]-mtime(files["stemModified"].with_suffix(".wav")))<.000001):
            table = side["sources"]
    sources = {}
    for name, key in zip(SOURCES,STAMP_KEYS):
        if not stamp[key]:
            continue
        if name=="VDJ":
            entry = imported.get(normalize(path))
            if not entry or abs(entry["modified"]-stamp["modified"])>=.001:
                continue
            raw = entry["words"]
        else:
            if (not has_stem or stamp[key]<stamp["modified"]
                    or meta.get("lyricStatus") in ("no reliable words","no sustained vocal")):
                continue
            raw = read_json(files[key])
        fixes = {}
        item = table.get(name)
        if item and item["modified"]==stamp[key] and item["count"]==len(raw):
            for i,a,b,c,d,quality in item["changes"]:
                if (0<=i<len(raw) and a==raw[i]["start"] and b==raw[i]["end"]
                        and .65<=quality<=1 and max(abs(a-c),abs(b-d))<=.55001):
                    fixes[i] = (c,d)
        words = transcript(raw,duration,voice,fixes)
        if words:
            sources[name] = words
    return sources, voice


def validate(data, stamp, candidate, sources=None):
    if any(data[k]!=v for k,v in stamp.items()) or not 0<=data["confidence"]<=1:
        raise ValueError("Stale inputs")
    if data["approved"] is False and not data["words"] and not data["lines"]:
        return
    if data["approved"] is not True or data["confidence"]<.62 or not data["lines"]:
        raise ValueError("Invalid approval")
    if data.get("reason")=="phonetic" and any(w["confidence"]>=.75 for w in data["words"]):
        raise ValueError("A phonetic comparison cannot authorize word cues")
    cursor, last, prev = 0, -1, 0.
    for i,line in enumerate(data["lines"]):
        k = line["sourceIndex"]
        if (line["index"]!=i or line["firstWord"]!=cursor or line["wordCount"]<=0
                or not 0<=line["confidence"]<=1):
            raise ValueError("Mismatched lyric line")
        group = data["words"][cursor:cursor+line["wordCount"]]
        if k==-1:
            indexes = line["sourceWordIndices"]
            if (line["origin"] not in SOURCES or line["confidence"]>=.75
                    or len(indexes)!=len(group) or not indexes
                    or indexes!=list(range(indexes[0],indexes[0]+len(group)))
                    or any(w["timing"]!="estimated" for w in group)):
                raise ValueError("Invalid local supplement")
            if sources is not None:
                local = {w.line:w for w in sources[line["origin"]]}
                for ix,w in zip(indexes,group):
                    item = local[ix]
                    if (w["word"]!=item.text or abs(w["start"]-item.t)>.000001
                            or abs(w["end"]-item.end)>.000001):
                        raise ValueError("Changed local supplement")
        elif k<=last or line["text"]!=TAG.sub("",candidate["lines"][k]["text"]).strip():
            raise ValueError("Changed line text")
        else:
            last = k
        if (not group or len(group)!=line["wordCount"] or group[0]["start"]!=line["start"]
                or group[-1]["end"]!=line["end"]
                or [w["word"] for w in group]!=[w for w,_ in parts(line["text"])]):
            raise ValueError("Mismatched words")
        for w in group:
            if (w["line"]!=i or not prev<=w["start"]<w["end"]<=stamp["duration"]+.000001
                    or not .4<=w["confidence"]<=1 or w["timing"] not in ("anchor","estimated","line")
                    or (w["confidence"]>=.75)!=(w["timing"]=="anchor")):
                raise ValueError("Invalid word timing")
            prev = w["end"]
            cursor += 1
    if cursor!=len(data["words"]):
        raise ValueError("Extra words")


def atomic_json(target, data):
    target.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=target.parent) as folder:
        temp = Path(folder)/"timing.json"
        temp.write_text(json.dumps(data,ensure_ascii=False,allow_nan=False,separators=(",",":")),encoding="utf-8")
        os.replace(temp,target)


def process(root, path, imported, verify=False, force=False):
    candidate, stamp, files = file_inputs(root,path)
    target = root/"refined-lyrics"/(stamp["key"]+".json")
    if target.exists() and not force:
        try:
            data = read_json(target)
            original = load_sources(path,files,stamp,imported)[0] if verify else None
            validate(data,stamp,candidate,original)
            return data, True
        except (KeyError,TypeError,ValueError,IndexError):
            if verify:
                raise
    if verify:
        raise ValueError("Missing result")
    sources, activity = load_sources(path,files,stamp,imported)
    result = refine(candidate["lines"],sources,activity,stamp["duration"],candidate.get("words"))
    if not result["approved"]:
        result = phonetic_fit(candidate,sources,activity,stamp["regional"]) or result
    if result["approved"]:
        # The lyric match has already passed. A separate comparison can
        # recover uneven syllable spacing in a sampled, repeated hook.
        if __package__:
            from .repeated_hooks import groups, recover
        else:
            from repeated_hooks import groups, recover
        if groups(result,token):
            import copy
            trial = copy.deepcopy(result)
            try:
                lines = recover(root,path,stamp["key"],trial,token)
            except (ImportError, OSError, RuntimeError, KeyError, TypeError, ValueError):
                lines = []
            if lines and activity.x:
                gaps, attacks = coverage([(w["start"],w["end"]) for w in trial["words"]],activity)
                m = trial["metrics"]
                if (gaps <= min(m["remainingGaps"]+0.2, m["priorGaps"]+2)
                        and attacks >= max(m["onsets"]-1, m["priorOnsets"]-2)):
                    m.update(repeatedLines=lines,remainingGaps=gaps,onsets=attacks)
                    result = trial
    data = dict(stamp,**result)
    validate(data,stamp,candidate,sources)
    if file_inputs(root,path)[1]!=stamp:
        raise ValueError("Inputs changed during refinement")
    atomic_json(target,data)
    return data, False


def recordings(root):
    candidates = {p.stem for p in (root/"synced-lyrics").glob("*.json")}
    seen = set()
    cues = root/"hot-cues.json"
    def paths():
        if cues.exists():
            yield from read_json(cues)
        for meta in sorted((root/"stems-audio").glob("*.json")):
            try:
                data = read_json(meta)
            except (ValueError,OSError):
                continue
            path = data.get("path") if isinstance(data,dict) else None
            if isinstance(path,str):
                yield path
    for original in paths():
        if not os.path.isabs(original):
            continue
        for value in (original,unicodedata.normalize("NFC",original),unicodedata.normalize("NFD",original)):
            path = Path(value)
            key = digest(path)
            if key in candidates and key not in seen:
                yield path
                seen.add(key)


def refine_library(paths=None, *, root=ROOT, verify=False, force=False, low_impact=False, progress=False):
    root = Path(root)
    if verify and force:
        raise ValueError("Choose verification or a refresh")
    selected = list(recordings(root)) if paths is None else list(dict.fromkeys(
        Path(path).expanduser().absolute() for path in paths))
    imported, last_import = {}, 0
    report = dict(total=len(selected),approved=0,rejected=0,cached=0,skipped=0,failed=0,words=0,anchors=0)
    for n,path in enumerate(selected,1):
        try:
            if not (root/"synced-lyrics"/(digest(path)+".json")).exists():
                report["skipped"] += 1
                continue
            v = root/"speech"/"virtualdj.json"
            date = mtime(v)
            if date!=last_import:
                imported = ({unicodedata.normalize("NFC",k):item for k,item in read_json(v).items()}
                            if date else {})
                last_import = date
            data, cached = process(root,path,imported,verify,force)
            report["cached"] += int(cached)
            report["approved" if data["approved"] else "rejected"] += 1
            report["words"] += len(data["words"])
            report["anchors"] += sum(w["timing"]=="anchor" for w in data["words"])
            if low_impact and not cached:
                time.sleep(.08)
        except (OSError,KeyError,ValueError,TypeError,IndexError,OverflowError) as exc:
            report["failed"] += 1
            if progress:
                print("Refinement input",n,type(exc).__name__,flush=True)
        if progress and n%10==0:
            print("Checked",n,"of",len(selected),flush=True)
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("tracks",nargs="*",type=Path)
    args = parser.add_mutually_exclusive_group()
    args.add_argument("--verify",action="store_true")
    args.add_argument("--force",action="store_true")
    parser.add_argument("--low-impact",action="store_true")
    options = parser.parse_args()
    if options.low_impact:
        try:
            os.nice(12)
        except OSError:
            pass
    report = refine_library(options.tracks or None,verify=options.verify,force=options.force,
                            low_impact=options.low_impact,progress=True)
    print(json.dumps(report,sort_keys=True))
    return int(report["failed"]>0)


if __name__=="__main__":
    raise SystemExit(main())
