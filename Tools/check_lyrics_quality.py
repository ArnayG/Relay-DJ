#!/usr/bin/env python3
"""Read local metadata only. Compare the old and proposed automatic captions.

The output is aggregate counts plus per-track hashes and numeric diagnostics.
It cannot measure human transcription accuracy or device latency.
"""
import argparse
import hashlib
import json
import math
import os
import plistlib
import re
import statistics as stats
import unicodedata as ud
from bisect import bisect_left
from collections import Counter, defaultdict
from functools import lru_cache
from pathlib import Path
from typing import NamedTuple

ROOT = Path(__file__).resolve().parents[1] / ".build"
MIN_ALGORITHM = 5  # Compare both clocks and guard against lost verses.
STAMP = re.compile(r"\[(\d{1,3}):([0-5]?\d(?:[.:]\d{1,3})?)\]")
TAG = re.compile(r"<(\d{1,3}):([0-5]?\d(?:[.:]\d{1,3})?)>")
BAD = (KeyError, TypeError, ValueError, IndexError, UnicodeError, OSError,
       ZeroDivisionError, AttributeError, OverflowError, plistlib.InvalidFileException)
REJECTIONS = {"insufficient-evidence", "no-sustained-voice", "no-stable-clock",
              "sparse-phrase-evidence", "chorus-only-match", "unrelated-transcript",
              "partial-source", "weak-word-timing", "lost-vocal-coverage", "weak-alignment"}


def read(path, default=None):
    try:
        return json.loads(path.read_bytes())
    except (OSError, ValueError):
        return default


def mtime(path):
    return path.stat().st_mtime if path.is_file() else 0


def same(a, b):
    return abs(a-b) < .001


def digest(path):
    return hashlib.sha256(os.fsencode(path)).hexdigest()


def canonical(path):
    # Swift String equality accepts canonically equivalent composed and
    # decomposed paths. The SHA256 filename, by contrast, uses the exact path.
    return ud.normalize("NFC", str(path))


def rounded(x):
    return round(x, 4) if x is not None else None


def fraction(x, y):
    return rounded(x / y) if y else None


def quantile(values, q=.5):
    if values:
        return rounded(sorted(values)[round(q*(len(values)-1))])


@lru_cache(maxsize=50000)
def token(text):
    # Indic nukta, vowels, virama and nasalisation marks carry meaning.
    value = ud.normalize("NFKC", text.casefold())
    return "".join(c for c in value if ud.category(c)[0] in "LMN")


def pieces(text):
    return [k for k in map(token, TAG.sub("", text).split())
            if any(c.isalnum() for c in k)]


class W(NamedTuple):
    text: str
    s: float
    e: float
    c: float


def words(rows):
    return [W(r["word"], r["start"], r["end"], r["confidence"]) for r in rows]


def lrc(text, duration):
    """Apply signed LRC offsets before deriving per-word display windows."""
    match = re.search(r"\[offset:\s*([+-]?\d+)\s*\]", text, re.I)
    offset = int(match[1])/1000 if match else 0

    def sec(tag):
        return 60*int(tag[1]) + float(tag[2].replace(":", ".")) - offset

    lines = []
    for line in text.splitlines():
        tags = list(STAMP.finditer(line))
        for t in tags:
            lines.append((sec(t), line[tags[-1].end():], sec(t)-sec(tags[0])))
    lines.sort(key=lambda x: x[0])
    out = []
    for i, (start, body, delta) in enumerate(lines):
        end = min(duration, lines[i+1][0]) if i+1 < len(lines) else duration
        cursor = 0
        for t in list(TAG.finditer(body)) + [None]:
            finish = sec(t)+delta if t else end
            parts = body[cursor:t.start() if t else None].split()
            exact = t is not None and len(parts) == 1
            span = min(end, finish)-start
            if not exact:
                span = min(span, max(.48, .43*len(parts)))
            if parts and span > 0:
                step = span / len(parts)
                for k, part in enumerate(parts):
                    a = start + k*step
                    if a+step > 0:
                        out.append(W(part, max(0, a), a+step, 1 if exact else .6))
            if t:
                start, cursor = max(start, finish), t.end()
    return out


def activity(w, stem):
    hop = stem["hop"]
    a = max(0, math.floor((w.s-.12)/hop))
    b = math.ceil((min(w.s+.35, w.e)+.12)/hop)
    return max(stem["activity"][a:b], default=0)


def select(raw, duration, stem=None, asr=False, *, word_length=len):
    """Mirror LyricSources.swift and Stems.swift at the pre-refinement baseline."""
    usable = sorted((w for w in raw if 0 <= w.s < w.e <= duration+.1 and
                     token(w.text) and word_length(w.text) <= 64 and
                     (.22 if asr else .4) <= w.c <= 1), key=lambda x: x.s)
    if not asr:
        return usable
    if stem and (stem["voicedSeconds"] < 2 or stem.get("lyricStatus") in
                 ("no reliable words", "no sustained vocal")):
        return []
    result, i = [], 0
    keys = [token(w.text) for w in usable]
    while i < len(usable):
        for n in range(1, 7):
            need = n*max(5, 12//n)
            if i+need > len(usable):
                continue
            j = i+n
            while (j < len(usable) and keys[j] == keys[j-n]
                   and usable[j].s-usable[j-1].e < .8):
                j += 1
            if j-i >= need:
                i = j
                break
        else:
            w = usable[i]
            linked = (word_length(w.text) <= 4 and 0 < i < len(usable)-1 and
                      min(usable[i-1].c, usable[i+1].c) >= .55 and
                      max(w.s-usable[i-1].e, usable[i+1].s-w.e) < .35)
            if (.018 <= w.e-w.s <= 2 and (w.c >= .45 or linked)
                    and (not stem or activity(w, stem) >= .08)):
                result.append(w)
            i += 1
    return result


def baseline(sources, duration):
    for kind in ("LRC", "VDJ"):
        if sources[kind]:
            return kind, sources[kind]

    def score(seq):
        trusted = [w for w in seq if w.c >= .65]
        return 2*len({int(w.s/5) for w in trusted}) + len({token(w.text) for w in trusted})

    voice, mix = sources["VOCALS"], sources["MIX"]
    if not voice or (mix and score(voice) < max(8, score(mix)*.65)):
        return ("MIX" if mix else "NONE"), mix
    result, left, cursor = [], 0, 0
    for w in voice + [None]:
        right = w.s-.35 if w else duration
        if right-left >= 2:
            runs = [[]]
            while cursor < len(mix) and mix[cursor].s < right:
                v = mix[cursor]
                cursor += 1
                if v.s < left or v.e > right or v.c < .65:
                    continue
                if runs[-1] and v.s-runs[-1][-1].e > 1:
                    runs.append([])
                runs[-1].append(v)
            for run in runs:
                if (len(run) >= 4 and len({token(v.text) for v in run}) >= 3
                        and sum(v.c for v in run) >= .85*len(run)):
                    result.extend(v._replace(c=min(.69, v.c)) for v in run)
        if w:
            left = max(left, w.e+.35)
            result.append(w)
    return "VOCALS", result


def corrected(raw, keep, entry, duration):
    if not entry or entry["count"] != len(raw):
        return keep
    changes, prev = {}, -1
    for j, a, b, s, e, c in entry["changes"]:
        if not (prev < j < len(raw) and j == int(j) and .65 <= c <= 1 and 0 <= s < e <= duration+.00001):
            return keep
        prev = int(j)
        w = raw[prev]
        if not (max(abs(a-w.s), abs(b-w.e)) < .00001 and max(abs(s-w.s), abs(e-w.e)) <= .55001):
            return keep
        changes[prev] = w._replace(s=s, e=e)
    result = []
    for i, old in enumerate(raw):
        new = changes.get(i, old)
        if i and (new.s < last.s or new.s-last.e < min(0, old.s-raw[i-1].e)-.00002):
            return keep
        if len(result) < len(keep) and keep[len(result)] == old:
            result.append(new)
        last = new
    return result if len(result) == len(keep) else keep


def fresh(obj, stat):
    return (obj and obj["version"] == 1 and obj["size"] == stat.st_size and
            same(obj["modified"], stat.st_mtime))


def inputs(root, path, stat, imported, duration, notes, *, word_length=len):
    base = path.name+".json"
    files = {"vocalModified": root/"speech"/"vocals"/base, "mixModified": root/"speech"/"words"/base,
             "stemModified": root/"stems-audio"/base, "alignmentModified": root/"alignment"/base,
             "vdjModified": root/"speech"/"virtualdj.json"}
    stamps = {k: mtime(v) for k, v in files.items()}
    stem = read(files["stemModified"])
    wav = files["stemModified"].with_suffix(".wav")
    if not (fresh(stem, stat) and canonical(stem["path"]) == canonical(path) and stem["sampleRate"] == 44100 and
            stem["frames"] > 0 and 0 < stem["hop"] <= 1 and math.isfinite(stem["voicedSeconds"])
            and stem["activity"] and all(math.isfinite(x) for x in stem["activity"]) and wav.is_file()):
        stem = None
        notes.append("no_fresh_stem")
    raw = {}
    for kind, field in (("VOCALS", "vocalModified"), ("MIX", "mixModified")):
        raw[kind] = words(read(files[field], []) or []) if stamps[field] >= stat.st_mtime else []
    vdj = imported.get(canonical(path))
    raw["VDJ"] = words(vdj["words"]) if vdj and same(vdj["modified"], stat.st_mtime) else []
    sidecar = path.with_suffix(".lrc")
    raw["LRC"] = lrc(sidecar.read_text(encoding="utf-8-sig"), duration) if sidecar.is_file() else []
    fixes = read(files["alignmentModified"])
    dates = {"VOCALS": stamps["vocalModified"], "MIX": stamps["mixModified"], "VDJ": stamps["vdjModified"]}
    use = (stem and fresh(fixes, stat) and fixes["algorithm"] == 2 and fixes["frames"] == stem["frames"]
           and same(fixes["stemModified"], mtime(wav))
           and all(dates.get(k, 0) and same(s["modified"], dates[k]) for k, s in fixes["sources"].items()))
    before, filtered = {}, {}
    for name, rows in raw.items():
        keep = select(rows, duration, stem, asr=name in ("VOCALS", "MIX"), word_length=word_length)
        filtered[name] = keep
        before[name] = corrected(rows, keep, fixes["sources"].get(name), duration) if use else keep
    return stem, stamps, raw, filtered, before

def anchors(seq, trusted=False):
    """Keep one occurrence of each three-word phrase with no long pauses."""
    seen, hits = set(), {}
    for i in range(len(seq)-2):
        a, b, c = seq[i:i+3]
        key = tuple(token(w.text) for w in (a, b, c))
        if key in seen:
            hits.pop(key, None)
        elif (all(key) and len(set(key)) >= 2 and max(b.s-a.e, c.s-b.e) <= 1.2
              and (not trusted or min(a.c, b.c, c.c) >= .7)):
            hits[key] = a.s
        seen.add(key)
    return hits


def transcript_anchors(raw):
    # Independent matching algorithm. Both transcripts may also inform the aligner.
    by_source = [anchors(raw[k], True) for k in ("VOCALS", "MIX", "VDJ")]
    consensus, any_match = {}, {}
    for key in set().union(*by_source):
        times = sorted(src[key] for src in by_source if key in src)
        agreed = [(a, b) for a, b in zip(times, times[1:]) if b-a <= .33]
        if agreed:
            consensus[key] = stats.median(times)
            if max(times)-min(times) > .33:
                consensus[key] = stats.mean(min(agreed, key=lambda ab: ab[1]-ab[0]))
        if agreed or len(times) == 1:
            any_match[key] = consensus.get(key, times[0])
    return any_match, consensus


def clock_summary(delta):
    return {"n": len(delta), "median_signed_s": rounded(stats.median(delta)) if delta else None,
            "median_abs_s": quantile(list(map(abs, delta))), "p90_abs_s": quantile(list(map(abs, delta)), .9),
            "within_250ms": sum(abs(d) <= .25 for d in delta)}


def edition(lines, transcript):
    # Compare unique line-opening trigrams to raw clocks, before retiming.
    seen, matches = set(), {}
    for i, (_, t, keys) in enumerate(lines):
        k = tuple(keys[:3])
        if k in seen:
            matches.pop(k, None)
        elif k in transcript:
            matches[k] = (i, transcript[k]-t)
        seen.add(k)
    offsets = [d for _, d in sorted(matches.values())]
    result = clock_summary(offsets)
    if len(offsets) >= 6:
        mid = stats.median(offsets)
        third = len(offsets)//3
        spread = quantile([abs(x-mid) for x in offsets], .9)
        drift = stats.median(offsets[-third:])-stats.median(offsets[:third])
        result.update(centered_p90_s=spread, drift_s=rounded(drift),
                      split_clock=abs(drift) > 1.25 or spread > 1.5)
    return result


def landmark_times(entry, lines, duration):
    """A human label identifies a specific occurrence, including repeats."""
    if not entry:
        return {}
    lengths = {i: len(keys) for i, _, keys in lines}
    times = {}
    last, latest = (-1, -1), -1
    for event in entry["events"]:
        i, j, seconds = event["line"], event["word"], event["seconds"]
        if not (type(i) is int and i in lengths and type(j) is int and 0 <= j < lengths[i]
                and (i, j) > last and type(seconds) in (float, int)
                and latest < seconds < duration and seconds >= 0):
            raise ValueError
        last, latest = (i, j), seconds
        times[last] = seconds
    if not times:
        raise ValueError
    return times


def matched_lines(lines, seq, landmarks):
    # Exact longest common subsequence via sparse, increasing matching pairs.
    # One word in the transcript cannot fill two separate chorus occurrences.
    where = defaultdict(list)
    for j, w in enumerate(seq):
        where[token(w.text)].append(j)
    ends, chain = [], []
    for idx, _, keys in lines:
        for ordinal, key in enumerate(keys):
            for j in reversed(where.get(key, ())):
                k = bisect_left(ends, j)
                if k < len(ends) and ends[k] == j:
                    continue
                node = (idx, ordinal, j, chain[k-1] if k else None)
                if k == len(ends):
                    ends.append(j)
                    chain.append(node)
                else:
                    ends[k], chain[k] = j, node
    hit = Counter()
    measured = {}
    node = chain[-1] if chain else None
    while node is not None:
        idx, ordinal, j, node = node
        hit[idx] += 1
        if (idx, ordinal) in landmarks:
            measured[idx, ordinal] = seq[j].s-landmarks[idx, ordinal]
    missing = [i for i, _, keys in lines if 2*hit[i] < len(keys)]
    result = {"matched_tokens": len(ends), "reference_tokens": sum(len(row[2]) for row in lines),
              "reference_lines": len(lines), "missing_lines": len(missing), "missing_indices": missing,
              "complete_lines": sum(hit[i] == len(keys) for i, _, keys in lines)}
    if landmarks:
        result["human_labels"] = len(landmarks)
        result["human_matched"] = len(measured)
        result["human_within_250ms"] = sum(abs(d) <= .25 for d in measured.values())
    return result, measured


def vocal_metrics(seq, stem):
    if not stem:
        return {}, {}
    hop = stem["hop"]
    active = [x >= .5 for x in stem["activity"]]
    covered = [False]*len(active)
    for w in seq:
        a = max(0, math.ceil((w.s-.2)/hop-.5))
        b = min(len(active), math.floor((w.e+.2)/hop-.5)+1)
        if b > a:
            covered[a:b] = [True]*(b-a)
    gaps, last, start, n = [], None, 0, 0
    for i in range(len(active)+1):
        missing = i < len(active) and active[i] and not covered[i]
        if not missing and (i == len(active) or covered[i] or (last is not None and (i-last)*hop > .3)):
            if n*hop >= 2:
                gaps.append([rounded(start*hop), rounded((last+1)*hop), rounded(n*hop)])
            last, n = None, 0
        if missing:
            if last is None:
                start = i
            last, n = i, n+1
    # Only separated vocal starts, not every percussion transient.
    starts = sorted(w.s for w in seq)
    quiet, voiced = math.ceil(.39/hop), math.ceil(.29/hop)
    rises, nearest = 0, {}
    for i in range(quiet, len(active)-voiced+1):
        if not active[i] or any(active[i-quiet:i]) or not all(active[i:i+voiced]):
            continue
        rises += 1
        center = i*hop
        k = bisect_left(starts, center)
        if starts:
            d = min(starts[max(0, k-1):k+1], key=lambda x: abs(x-center))-center
            if abs(d) <= 1:
                nearest[i] = d
    return {"active_seconds": rounded(hop*sum(active)),
            "covered_seconds": rounded(hop*sum(a and b for a, b in zip(active, covered))),
            "gaps": gaps, "gap_count": len(gaps), "gap_seconds": rounded(sum(g[2] for g in gaps)),
            "rise_count": rises, "rise_hits": sum(abs(d) <= .25 for d in nearest.values()),
            "supported_words": sum(activity(w, stem) >= .08 for w in seq)}, nearest


def validate_refined(row, lines, duration, original):
    if row["approved"] is False and not row["words"] and not row["lines"]:
        return []
    if not (row["approved"] is True and .62 <= row["confidence"] <= 1 and row["lines"]
            and 0 < len(row["words"]) <= duration*35+20):
        raise ValueError
    timed = words(row["words"])
    if row.get("reason") == "phonetic" and any(w.c >= .75 for w in timed):
        raise ValueError
    by_id = {i: tokens for i, _, tokens in lines}
    pos, prev, end = 0, -1, 0
    consumed = {}
    for i, group in enumerate(row["lines"]):
        idx, count = group["sourceIndex"], group["wordCount"]
        part = timed[pos:pos+count]
        if not (i == group["index"] and 0 <= group["confidence"] <= 1
                and pos == group["firstWord"] and 0 < count == len(part)
                and part[0].s == group["start"] and part[-1].e == group["end"]
                and pieces(group["text"]) == [token(w.text) for w in part]):
            raise ValueError
        if idx == -1:
            # Supplementary speech may bridge a hole in another edition.
            # Verify every token against the specific transcript it cites.
            origin = group["origin"]
            indices = group["sourceWordIndices"]
            if origin not in ("VOCALS", "MIX", "VDJ") or len(indices) != count or group["confidence"] >= .75:
                raise ValueError
            for j, w in zip(indices, part):
                if type(j) is not int or not consumed.get(origin, -1) < j < len(original[origin]):
                    raise ValueError
                event = original[origin][j]
                if event.text != w.text or w.c >= .75 or abs(event.s-w.s) > .551:
                    raise ValueError
                consumed[origin] = j
        else:
            if not (prev < idx and pieces(group["text"]) == by_id[idx]):
                raise ValueError
            prev = idx
        for w in part:
            entry = row["words"][pos]
            if not (end <= w.s < w.e <= duration+.00001 and .4 <= w.c <= 1 and 0 < len(w.text) < 256
                    and entry["line"] == i and entry["timing"] in ("anchor", "estimated", "line")
                    and (w.c >= .75) == (entry["timing"] == "anchor")
                    and (idx != -1 or entry["timing"] == "estimated")):
                raise ValueError
            end, pos = w.e, pos+1
    if pos != len(timed):
        raise ValueError
    return timed


def candidate(root, key, stat, duration, stamps, original, notes):
    src = root/"synced-lyrics"/(key+".json")
    dest = root/"refined-lyrics"/src.name
    if not src.is_file():
        if dest.is_file():
            notes.append("orphan_refinement")
        return [], [], "absent"
    try:
        if not 0 < src.stat().st_size < 4_000_000:
            raise ValueError
        blob = src.read_bytes()
        data = json.loads(blob)
        if not (fresh(data, stat) and data["source"] == "LRCLIB" and data["key"] == key
                and data["approved"] is True and .8 <= data["confidence"] <= 1
                and abs(data["duration"]-duration) < .06 and type(data["id"]) is int):
            raise ValueError
        if abs(data["resultDuration"]-duration) > 2.5:
            notes.append("different_duration")
        lines = []
        for i, line in enumerate(data["lines"]):
            t, text = line["start"], line["text"].strip()
            keys = pieces(text)
            if not math.isfinite(t):
                raise ValueError
            if keys and not re.fullmatch(r"\[[^\]]+\]", text):
                lines.append((i, t, keys))
        if not lines:
            raise ValueError
    except BAD:
        notes.append("invalid_synced")
        return [], [], "invalid"
    if not dest.is_file():
        return lines, [], "pending"
    try:
        if not 0 < dest.stat().st_size < 8_000_000:
            raise ValueError
        row = read(dest)
        if not (fresh(row, stat) and type(row["algorithm"]) is int and row["algorithm"] >= MIN_ALGORITHM
                and row["source"] == data["source"]
                and row["id"] == data["id"] and row["key"] == key and row["sourceSize"] == len(blob)
                and row["sourceSHA256"] == hashlib.sha256(blob).hexdigest()
                and same(row["sourceModified"], mtime(src)) and same(row["duration"], data["duration"])
                and all(same(row[k], v) for k, v in stamps.items())):
            notes.append("stale_refined")
            return lines, [], "stale"
        proposed = validate_refined(row, lines, data["duration"], original)
        if not proposed and row.get("reason") in REJECTIONS:
            notes.append("rejected_"+row["reason"].replace("-", "_"))
        return lines, proposed, "approved" if proposed else "rejected"
    except BAD:
        notes.append("invalid_refined")
        return lines, [], "invalid"


def withheld_fit(data, duration, stem, speech):
    """Fit only the two raw recognition passes. No imports or corrected clocks."""
    if __package__:
        from . import refine_lyrics as fit
    else:
        import refine_lyrics as fit
    activity = fit.Activity(stem["activity"], stem["hop"])
    local = {}
    for name in ("VOCALS", "MIX"):
        rows = [dict(word=w.text, start=w.s, end=w.e, confidence=w.c) for w in speech[name]]
        if rows:
            local[name] = fit.transcript(rows, duration, activity)
    result = fit.refine(data["lines"], local, activity, duration, data.get("words", []))
    return fit.ALGORITHM, words(result["words"]) if result["approved"] else []


def compare_import(reference, before, after):
    lines = [(0, 0, [token(w.text) for w in reference])]
    truth = anchors(reference)
    estimates = {"before": anchors(before), "after": anchors(after)}
    both = estimates["before"].keys() & estimates["after"].keys() & truth.keys()
    residuals = {}
    result = {"reference_words": len(reference), "reference_phrases": len(truth)}
    for label, seq in (("before", before), ("after", after)):
        known = truth.keys() & estimates[label].keys()
        timing = [estimates[label][k]-truth[k] for k in both]
        residuals["holdout", label] = timing
        result[label] = {
            "words": len(seq), "matched_words": matched_lines(lines, seq, {})[0]["matched_tokens"],
            "recognized_phrases": len(known),
            "phrases_within_250ms": sum(abs(estimates[label][k]-truth[k]) <= .25 for k in known),
            "paired_timing": clock_summary(timing)}
    return result, residuals


def assess(root, path, imported, hidden, labels, holdout):
    key, stat = digest(path), path.stat()
    notes = []
    report = {"key": key, "hidden": canonical(path) in hidden, "flags": notes}
    ref = root/"analysis-v1"/(key+".plist")
    if ref.exists():
        meta = plistlib.loads(ref.read_bytes())
        size, date = meta["stamp"].split("-", 1)
        if int(size) == stat.st_size and same(float(date), stat.st_mtime):
            report["duration_s"] = meta["frames"]/44100
    if "duration_s" not in report:
        fallback = read(root/"stems-audio"/(path.name+".json"))
        if fresh(fallback, stat) and canonical(fallback["path"]) == canonical(path):
            report["duration_s"] = fallback["frames"]/fallback["sampleRate"]
        else:
            notes.append("no_duration")
            report["candidate"] = "unscored"
            return report, {}
    duration = report["duration_s"]
    stem, stamps, original, raw, sources = inputs(root, path, stat, imported, duration, notes)
    lines, fresh_words, report["candidate"] = candidate(root, key, stat, duration, stamps, original, notes)
    landmarks = landmark_times(labels.get(key), lines, duration)
    kind, before = baseline(sources, duration)
    use = bool(fresh_words and kind not in ("LRC", "VDJ"))
    after = fresh_words if use else before
    report["changed"] = use
    any_ref, consensus = transcript_anchors(raw)
    if lines:
        report["source_clock"] = shift = edition(lines, any_ref)
        if shift.get("split_clock"):
            notes.append("check_edition")
        if shift["n"] < 6:
            notes.append("few_line_anchors")
    if stem and (stem.get("voicedSeconds", 0) < 2 or stem.get("lyricStatus") == "no sustained vocal"):
        notes.append("little_vocal_activity")
    if not after:
        notes.append("no_words")
    sets = [("before", kind, before), ("after", "REFINED" if use else kind, after)]
    if fresh_words and not use:
        sets.append(("shadow", "REFINED", fresh_words))
    phrase_hits, rise_hits, measured = {}, {}, {}
    for name, label, seq in sets:
        m = report[name] = {"source": label, "word_count": len(seq),
                            "strong_words": sum(w.c >= .75 for w in seq)}
        activity_stats, rise = vocal_metrics(seq, stem)
        m.update(activity_stats)
        rise_hits[name] = rise
        if lines:
            counts, measured[name] = matched_lines(lines, seq, landmarks)
            m.update(counts)
        marked = anchors(seq)
        phrase_hits[name] = marked
        for f, refmap in (("transcript", any_ref), ("consensus", consensus)):
            offsets = [marked[k]-refmap[k] for k in marked.keys() & refmap.keys()]
            m[f] = clock_summary(offsets)
    old, new = report["before"], report["after"]
    if new.get("gap_count"):
        notes.append("check_vocal_gaps")
    if new.get("missing_lines", 0) >= max(2, len(lines)*.15):
        notes.append("check_missing_lines")
    if use:
        if stem:
            lost = old["covered_seconds"] - new["covered_seconds"]
            if lost > max(8, .08*new["active_seconds"]):
                notes.append("less_vocal_coverage")
            if new["gap_seconds"] > old["gap_seconds"]+2:
                notes.append("more_vocal_gaps")
        if new["matched_tokens"] < old["matched_tokens"]:
            notes.append("fewer_source_tokens")
        if new["transcript"]["n"] < 6:
            notes.append("few_phrase_anchors")
        elif new["transcript"]["p90_abs_s"] > .5:
            notes.append("check_phrase_timing")
        if new.get("rise_hits", 0)+2 < old.get("rise_hits", 0):
            notes.append("fewer_rise_hits")
    paired = report["paired"] = {}
    samples = {}
    if holdout and raw["VDJ"] and lines and stem:
        speech = {name: original[name] for name in ("VOCALS", "MIX")}
        data = read(root/"synced-lyrics"/(key+".json"))
        version, trial = withheld_fit(data, duration, stem, speech)
        local = baseline(dict(raw, VDJ=[], LRC=[]), duration)[1]
        test, deltas = compare_import(raw["VDJ"], local, trial or local)
        test.update(fit_applied=bool(trial), algorithm=version,
                    duration_difference_s=rounded(duration-data["resultDuration"]),
                    imported_offset_s=rounded(imported[canonical(path)].get("offset", 0)))
        report["holdout"] = test
        samples.update(deltas)
    metrics = [("transcript", phrase_hits, any_ref), ("consensus", phrase_hits, consensus),
               ("vocal_rise", rise_hits, None)]
    if landmarks:
        metrics.append(("human", measured, None))
    for name, values, targets in metrics:
        both = values["before"].keys() & values["after"].keys()
        if targets is not None:
            both &= targets.keys()
        paired[name] = {}
        for group in ("before", "after"):
            residuals = [values[group][k]-(targets[k] if targets else 0) for k in both]
            paired[name][group] = clock_summary(residuals)
            samples[name, group] = residuals
    return report, samples


def readiness(report):
    if "after" not in report:
        return "unscored"
    if report["after"]["word_count"]:
        return "has_text"
    if "little_vocal_activity" in report["flags"]:
        return "little_voice"
    if "no_fresh_stem" in report["flags"]:
        return "needs_stem"
    return "no_reliable_words"


def aggregate(items):
    rows = [r for r, _ in items]
    out = {"tracks": len(rows), "hidden": sum(r["hidden"] for r in rows),
           "readiness": dict(Counter(map(readiness, rows))),
           "candidates": dict(Counter(r["candidate"] for r in rows)),
           "flags": dict(Counter(f for r in rows for f in r["flags"]))}
    tests = [r["holdout"] for r in rows if "holdout" in r]
    if tests:
        evaluation = out["holdout"] = {
            "tracks": len(tests), "fit_applied": sum(r["fit_applied"] for r in tests),
            "with_import_offset": sum(bool(r["imported_offset_s"]) for r in tests),
            "reference_words": sum(r["reference_words"] for r in tests),
            "reference_phrases": sum(r["reference_phrases"] for r in tests)}
        for group in ("before", "after"):
            totals = evaluation[group] = {
                field: sum(r[group][field] for r in tests)
                for field in ("words", "matched_words", "recognized_phrases", "phrases_within_250ms")}
            totals["ordered_word_recall"] = fraction(totals["matched_words"], evaluation["reference_words"])
            totals["ordered_word_precision"] = fraction(totals["matched_words"], totals["words"])
            totals["paired_timing"] = clock_summary([x for _, d in items for x in d.get(("holdout", group), ())])
    for group in ("before", "after"):
        data = [r[group] for r in rows if group in r]
        totals = Counter()
        for row in data:
            totals.update({k: v for k, v in row.items() if isinstance(v, (int, float))})
        summary = out[group] = {k: rounded(v) for k, v in totals.items()}
        summary["sources"] = dict(Counter(r["source"] for r in data))
        summary["tracks_with_words"] = sum(bool(r["word_count"]) for r in data)
        summary["active_coverage"] = fraction(totals["covered_seconds"], totals["active_seconds"])
        summary["vocal_rises_within_250ms"] = fraction(totals["rise_hits"], totals["rise_count"])
        summary["ordered_token_retention"] = fraction(totals["matched_tokens"], totals["reference_tokens"])
        metrics = ["vocal_rise", "transcript", "consensus"]
        if totals["human_labels"]:
            metrics.append("human")
        for metric in metrics:
            residuals = [value for _, d in items for value in d.get((metric, group), ())]
            summary[metric+"_paired"] = clock_summary(residuals)
    return out


def recordings(root):
    """Include the active cue index, plus locally known files without a cue."""
    known = {}
    for raw in read(root/"hot-cues.json", {}):
        path = Path(raw)
        if path.is_absolute() and path.is_file():
            known[canonical(path)] = path
    for src in (root/"stems-audio").glob("*.json"):
        raw = read(src, {}) or {}
        path = Path(raw.get("path", ""))
        if path.is_absolute() and path.is_file():
            known.setdefault(canonical(path), path)
    return sorted(known.values())


def save(path, obj):
    temp = path.parent/(path.stem+"."+str(os.getpid())+".tmp")
    temp.write_text(json.dumps(obj, ensure_ascii=True, sort_keys=True,
                               allow_nan=False, indent=2)+"\n")
    temp.replace(path)


def triage(path, rows):
    """Sort unscored and active voice gaps first, retaining the full recording index."""
    def rank(row):
        m = row.get("after", {})
        severe = {"less_vocal_coverage", "more_vocal_gaps", "fewer_rise_hits", "invalid_refined"}
        return (row["hidden"], readiness(row) not in ("unscored", "no_reliable_words", "needs_stem"),
                not severe.intersection(row["flags"]), -m.get("gap_seconds", 0), row["key"])

    output = ["key\thidden\treadiness\tsource\tcandidate\twords\tcovered_s\tactive_s\tlongest_gap_start_s"
              "\tlongest_gap_end_s\tmissing_lines\treference_lines\tdual_anchors\tdual_p90_s\tflags"]
    for report in sorted(rows, key=rank):
        after = report.get("after", {})
        clock = after.get("consensus", {})
        start, end, _ = max(after.get("gaps", ()), key=lambda g: g[2], default=(None, None, None))
        values = (report["key"], int(report["hidden"]), readiness(report), after.get("source"),
                  report["candidate"], after.get("word_count"), after.get("covered_seconds"),
                  after.get("active_seconds"), start, end, after.get("missing_lines"),
                  after.get("reference_lines"), clock.get("n"), clock.get("p90_abs_s"),
                  ",".join(report["flags"]))
        output.append("\t".join("" if x is None else str(x) for x in values))
    temp = path.parent/("review."+str(os.getpid())+".tmp")
    temp.write_text("\n".join(output)+"\n", encoding="utf-8")
    temp.replace(path)


def load_labels(root, paths, file):
    if file is None:
        return {}
    try:
        entries = read(file)
        if not isinstance(entries, dict) or not entries or not entries.keys() <= {digest(p) for p in paths}:
            raise ValueError
        for key, entry in entries.items():
            source = root/"synced-lyrics"/(key+".json")
            if (not isinstance(entry, dict) or not isinstance(entry["events"], list)
                    or not entry["events"]
                    or entry["source_sha256"] != hashlib.sha256(source.read_bytes()).hexdigest()):
                raise ValueError
        return entries
    except BAD:
        raise SystemExit("Landmarks are invalid or refer to another recording or lyric edition.") from None


def run(root, paths, label_file=None, holdout=False):
    paths = paths or recordings(root)
    labels = load_labels(root, paths, label_file)
    imported = {canonical(k): v for k, v in read(root/"speech"/"virtualdj.json", {}).items()}
    hidden = {canonical(k) for k in read(root/"hidden-tracks.json", [])}
    items = []
    for path in paths:
        try:
            items.append(assess(root, path, imported, hidden, labels, holdout))
        except BAD as exc:
            items.append(({"key": digest(path), "hidden": canonical(path) in hidden,
                           "candidate": "unscored", "flags": ["invalid_input", type(exc).__name__]}, {}))
    visible = [(r, d) for r, d in items if not r["hidden"]]
    summary = {"schema": 1, "all": aggregate(items), "visible": aggregate(visible),
               "changed": aggregate([(r, d) for r, d in items if r.get("changed")]),
               "visible_changed": aggregate([(r, d) for r, d in visible if r.get("changed")])}
    if labels and summary["all"]["after"].get("human_labels") != sum(len(x["events"]) for x in labels.values()):
        raise SystemExit("Some timing labels could not be scored. Check source indices, order and duration.")
    out = root/"lyrics-quality"
    out.mkdir(exist_ok=True, parents=True)
    save(out/"tracks.json", [r for r, _ in items])
    save(out/"summary.json", summary)
    triage(out/"review.tsv", [r for r, _ in items])
    for name in ("all", "visible", "changed", "visible_changed"):
        result = summary[name]
        print(name, result["tracks"], "tracks,", result["candidates"])
        for label in ("before", "after"):
            m = result[label]
            print(" ", label, m["tracks_with_words"], "with text,", m.get("word_count", 0),
                  "words, active coverage", m["active_coverage"], "rises within 250ms",
                  m["vocal_rises_within_250ms"], "source token retention", m["ordered_token_retention"])
    print("Changed-track flags", summary["changed"]["flags"])
    if holdout:
        print("VDJ withheld at fit time", summary["all"].get("holdout", {"tracks": 0}))
    return int(not items or any(k in summary["all"]["flags"] for k in
                                ("invalid_input", "invalid_refined", "invalid_synced")))


def self_test():
    import contextlib
    import io
    import tempfile

    assert canonical("café") == canonical("cafe\u0301") and digest("café") != digest("cafe\u0301")
    assert token("फ़िल्म") != token("फलम") and token("हिंदी") != token("हद")
    assert token("ਪੰਜਾਬੀ") != token("ਪਜਬ")
    assert token("फ़िल्म") == token("फ़िल्म")
    assert not pieces("♪ ♦")
    samples = lrc("[offset:+250]\n[00:02.0][00:05.0]<00:02.0>धुन<00:02.5>ਰੰਗ", 10)
    assert [w.s for w in samples] == [1.75, 2.25, 4.75, 5.25]
    assert lrc("[offset:-1000]\n[00:05]alpha", 12)[0].s == 6
    seq = [W(k, i/4, (i+1)/4, .95) for i, k in enumerate("a b c d e f g h".split())]
    lines = [(0, 0, list("abc")), (1, 2, list("def")), (2, 4, list("abc"))]
    labels = landmark_times({"events": [
        {"line": 0, "word": 1, "seconds": .15},
        {"line": 2, "word": 1, "seconds": 2.25}]}, lines, 3)
    counts, delta = matched_lines(lines, seq, labels)
    assert counts["missing_indices"] == [2] and counts["human_labels"] == 2
    assert counts["human_matched"] == 1 and counts["human_within_250ms"] == 1
    assert len(delta) == 1 and abs(delta[0, 1]-.1) < 1e-8
    assert not matched_lines(lines, seq, {})[1]
    test, _ = compare_import(seq, seq[1:], [w._replace(s=w.s+.1, e=w.e+.1) for w in seq])
    assert test["reference_phrases"] == 6 and test["before"]["matched_words"] == 7
    assert test["after"]["paired_timing"]["n"] == 5 and test["after"]["paired_timing"]["median_abs_s"] == .1
    assert test["after"]["phrases_within_250ms"] == 6
    assert not anchors(seq+seq+seq)
    assert not select([W("test", i/5, (i+1)/5, 1) for i in range(15)], 5, asr=True)
    assert len(select(seq[:1]+[seq[1]._replace(c=.23)]+seq[2:], 3, asr=True)) == 8
    line_test = [(i, i*3, [str(i), "qa", "test"]) for i in range(12)]
    times = {tuple(k): t+5 for _, t, k in line_test}
    assert not edition(line_test, times)["split_clock"]
    times.update({tuple(k): t+9 for _, t, k in line_test[6:]})
    assert edition(line_test, times)["split_clock"]
    stem = {"hop": .1, "activity": [0]*10+[1]*25+[0]*10+[1]*34}
    metrics, _ = vocal_metrics([W("test", 1.1, 3.5, 1)], stem)
    assert metrics["rise_count"] == 2 and metrics["rise_hits"] == 1 and metrics["gap_seconds"] == 3.4
    assert not vocal_metrics([], None)[0]
    row = {"approved": True, "confidence": .8, "lines": [
        dict(firstWord=0, sourceIndex=0, index=0, text="alpha", wordCount=1, confidence=.8, start=1, end=2)],
        "words": [dict(word="alpha", start=1, end=2, confidence=.8, timing="anchor", line=0)]}
    assert len(validate_refined(row, [(0, 1, ["alpha"])], 3, {})) == 1
    for key, value in (("end", float("nan")), ("confidence", .5), ("start", -1),
                       ("line", 2), ("word", "beta")):
        bad = dict(row, words=[dict(row["words"][0], **{key: value})])
        try:
            validate_refined(bad, [(0, 1, ["alpha"])], 3, {})
        except ValueError:
            continue
        raise AssertionError("Corrupt timeline accepted")
    extra = dict(row, lines=[dict(row["lines"][0], sourceIndex=-1, origin="VOCALS", confidence=.6,
                                  sourceWordIndices=[0])],
                 words=[dict(row["words"][0], confidence=.6, timing="estimated")])
    original = {"VOCALS": [W("alpha", 1, 2, .9)]}
    assert len(validate_refined(extra, [], 3, original)) == 1
    for bad in ({"VOCALS": [W("beta", 1, 2, .9)]}, {"VOCALS": [W("alpha", 2, 3, .9)]}):
        try:
            validate_refined(extra, [], 3, bad)
        except ValueError:
            continue
        raise AssertionError("Invalid supplementary transcript accepted")
    assert corrected(seq, seq, {"count": 8, "changes": [[1, .25, .5, .1, .5, .9]]}, 3) == seq
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        media = root/"test"
        media.write_bytes(b"synthetic")
        key, stat = digest(media), media.stat()
        src = root/"synced-lyrics"/(key+".json")
        dest = root/"refined-lyrics"/src.name
        src.parent.mkdir()
        dest.parent.mkdir()
        base = dict(version=1, approved=True, key=key, source="LRCLIB", size=stat.st_size,
                    modified=stat.st_mtime, duration=3, id=9)
        save(src, dict(base, resultDuration=3, confidence=.9, lines=[dict(start=1, text="alpha")]))
        stamps = dict.fromkeys(("vocalModified", "mixModified", "vdjModified",
                                "stemModified", "alignmentModified"), 0)
        data = dict(base, **stamps, algorithm=MIN_ALGORITHM, sourceSize=src.stat().st_size,
                    sourceModified=mtime(src), sourceSHA256=hashlib.sha256(src.read_bytes()).hexdigest())
        data.update(row)
        save(dest, data)
        file = root/"labels.json"
        hand = {key: {"source_sha256": data["sourceSHA256"],
                      "events": [dict(line=0, word=0, seconds=.95)]}}
        save(file, hand)
        assert load_labels(root, [media], file) == hand
        (root/"analysis-v1").mkdir()
        save(root/"hot-cues.json", {str(media): {}})
        index = {"stamp": f"{stat.st_size}-{stat.st_mtime}", "frames": 3*44100}
        (root/"analysis-v1"/(key+".plist")).write_bytes(plistlib.dumps(index))
        with contextlib.redirect_stdout(io.StringIO()) as log:
            assert run(root, [], file) == 0
        summary = read(root/"lyrics-quality"/"summary.json")["changed"]
        assert summary["before"]["human_matched"] == 0 and summary["after"]["human_matched"] == 1
        assert summary["after"]["human_within_250ms"] == 1 and summary["after"]["human_paired"]["n"] == 0
        report = "".join(p.read_text() for p in (root/"lyrics-quality").iterdir())
        assert not any(value in log.getvalue()+report for value in ("alpha", str(media)))
        assert candidate(root, key, stat, 3, stamps, {}, [])[2] == "approved"
        assert candidate(root, key, stat, 3, {"vocalModified": 124}, {}, [])[2] == "stale"
        for field, value in (("key", "wrong"), ("sourceSHA256", "0"*64), ("id", 10),
                             ("size", 0), ("algorithm", MIN_ALGORITHM-1)):
            save(dest, dict(data, **{field: value}))
            assert candidate(root, key, stat, 3, stamps, {}, [])[2] == "stale"
        src.write_bytes(b"not JSON")
        assert candidate(root, key, stat, 3, stamps, {}, [])[2] == "invalid"
        try:
            load_labels(root, [media], file)
        except SystemExit:
            pass
        else:
            raise AssertionError("Stale human labels were accepted")
    print("Lyric quality synthetic cases passed")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--self-test", action="store_true")
    parser.add_argument("--root", type=Path, default=ROOT, help="Cache directory (defaults to .build)")
    parser.add_argument("--landmarks", type=Path, help="Optional private human onset labels")
    parser.add_argument("--holdout-vdj", action="store_true", help="Fit eligible tracks in memory without VDJ, then compare")
    parser.add_argument("files", nargs="*", type=Path, help="Optional subset of indexed local recordings")
    args = parser.parse_args()
    if args.self_test:
        self_test()
    else:
        raise SystemExit(run(args.root, [p.expanduser().absolute() for p in args.files],
                             args.landmarks, args.holdout_vdj))
