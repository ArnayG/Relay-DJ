#!/usr/bin/env python3
"""Check rejected lyric clocks against cached local vocals.

Run with the stem Python environment after sung_words.py has prepared the
multilingual frame cache. The default is an offline preview. Pass --apply to
publish only verified improvements and run sung_words.py again to retime them.
By default examine Hindi, Punjabi, Latin and Reggaeton. --all-languages also
checks the remaining recordings using the corresponding word timing model.

An optional --reviewed JSON sheet maps a recording's path hash to a reviewed
alternate credit. Beside it, official-{key}-{providerID}.json must be an
approved fetch_synced candidate for exactly that local file. Keep both private.
By default this reads only local caches. --fill-frames permits offline inference
on missing vocal scores. There are no network queries or lyric text outputs.
"""
import argparse
from collections import Counter
from functools import lru_cache
import hashlib
import json
import os
from pathlib import Path
import shutil
import tempfile

if __package__:
    from . import check_lyrics_quality as qa, fetch_synced as fetch, indic_timing, refine_lyrics as timing, sung_words
else:
    import check_lyrics_quality as qa
    import fetch_synced as fetch
    import indic_timing
    import refine_lyrics as timing
    import sung_words


@lru_cache(maxsize=2)
def latin_tracks(pool, modified):
    """Use the same explicit tags as the multilingual word aligner.

    A few Spanish words in another song don't establish the language of
    an entire release. Never use Indic-only matching on these candidates.
    """
    if not modified:
        return frozenset()
    return frozenset(qa.canonical(path) for path,item in fetch.as_dict(pool).items()
                     if isinstance(item,dict) and isinstance(item.get("genres"),list)
                     and any(g in ("Latin","Reggaeton") for g in item["genres"]))


def frame_model(path, stamp, candidate, *, all_languages=False):
    pool = timing.ROOT/"record-pool.json"
    if stamp["regional"] or qa.canonical(path) in latin_tracks(pool,timing.mtime(pool)):
        return "multilingual"
    if not all_languages:
        return None
    _,words = timing.reference(candidate["lines"])
    return sung_words.language(path,words,qa.read(timing.ROOT/"genres.json",{}),{},False)


class VocalFrames:
    """One model at a time and no inference when only checking stored scores."""
    def __init__(self, device, infer):
        self.device = device
        self.infer = infer
        self.loaded = None

    def read(self, path, name):
        # Don't evict a loaded model just to read the other model's cache.
        try:
            return sung_words.Frames(name,"cpu").scores(path,only_cached=True)[0]
        except FileNotFoundError:
            if not self.infer or not (timing.ROOT/"phonetics"/sung_words.MODELS[name][0]).is_file():
                raise
        if self.loaded is None or self.loaded.name!=name:
            self.loaded = sung_words.Frames(name,self.device)
        return self.loaded.scores(path)[0]


def match(candidate, sources, activity, scores):
    """Test a close and a looser division of the same independent CTC stream."""
    choices = []
    for gap in (6,20):
        observed = indic_timing.bursts(scores,gap)
        result = timing.phonetic_fit(candidate,sources,activity,True,acoustic=observed)
        if not result:
            continue
        m = result["metrics"]
        # Matching an intro and outro cannot certify a different verse in
        # the middle. Check the largest gap in independent phrase matches.
        if (m["unheardRun"]>.25*m["inputLines"] or m["phoneticBlocks"]<20 or m["uniqueBlocks"]<8 or
                m["phoneticMAD"]>.20 or m["phoneticLines"]<10):
            continue
        m.update(decoder="MMS_FA",groupGapFrames=gap)
        choices.append(result)
    if not choices:
        return None
    # When recognition produced no usable words, require both segmentations
    # to support the same recording clock across the song.
    offsets = [x["metrics"]["phoneticOffset"] for x in choices]
    if max(offsets)-min(offsets)>.15 or (not sources.get("VOCALS") and len(choices)<2):
        return None

    def support(result):
        m = result["metrics"]
        return m["phoneticBlocks"]*(1-m["phoneticMAD"])*m["wordCoverage"]

    return max(choices,key=support)


def more_complete(standard, contrast):
    """Keep the stricter clock unless both agree and more singing is covered."""
    if not standard or not contrast:
        return standard or contrast
    a,b = standard["metrics"],contrast["metrics"]
    if (abs(a["phoneticOffset"]-b["phoneticOffset"])<.16 and
            b["remainingGaps"]+1<a["remainingGaps"] and b["onsets"]>=a["onsets"]
            and b["voiceCoverage"]+.01>=a["voiceCoverage"]
            and len(contrast["words"])>len(standard["words"])):
        return contrast
    return standard


def alternate(folder, row, record, path, duration):
    """A soundtrack may credit its composer first. Only accept an explicit
    per-file, per-release review with a pinned hash of the approved result.
    """
    key = timing.digest(path)
    if (not fetch.release(record,path) or not fetch.valid_file(row,path) or
            row.get("artist")!=record["artist"] or row.get("title")!=record["title"] or
            type(row.get("providerID")) is not int or row["providerID"]<=0):
        raise ValueError("Release review is stale")
    source = folder/f"official-{key}-{row['providerID']}.json"
    if (source.is_symlink() or not 0<source.stat().st_size<4_000_000 or
            hashlib.sha256(source.read_bytes()).hexdigest()!=row["sha256"]):
        raise ValueError("Provider file differs from review")
    data = timing.read_json(source)
    alias = dict(record,artist=row["providerArtist"],title=row["providerTitle"])
    if (data["id"]!=row["providerID"] or data["title"]!=alias["title"] or
            data["artist"]!=alias["artist"] or not fetch.release(alias,path) or
            fetch.title_key(data["title"])!=fetch.title_key(record["title"]) or
            not fetch.cached(data,key,path,alias,duration) or
            fetch.lines_for(data["syncedLyrics"],data["resultDuration"])!=data["lines"]):
        raise ValueError("Provider metadata mismatch")
    return source


def recover(path, imported, records, sheet, reviews, apply=False, model=None, *,
            all_languages=False, restore_calls=False):
    root = timing.ROOT
    key = timing.digest(path)
    source = root/"synced-lyrics"/(key+".json")
    target = root/"refined-lyrics"/source.name
    old = target.read_bytes() if target.exists() else None
    prior_report = json.loads(old) if old is not None else {}
    augment = (restore_calls and prior_report.get("approved") is True and
               prior_report.get("reason")=="phonetic" and
               not prior_report.get("metrics",{}).get("rhythmicSourceLines"))
    if old is not None and prior_report.get("approved") is not False and not augment:
        return "preserved",0,0
    if path.with_suffix(".lrc").exists() or qa.canonical(path) in imported:
        return "authored",0,0
    reviewed = None
    if not source.exists():
        if not sheet or key not in reviews or old is not None:
            return "no-reference",0,0
        reviewed = alternate(sheet.parent,reviews[key],records.get(key),path,fetch.duration(key,path))
    elif old is None:
        return "needs-refinement",0,0
    candidate,stamp,files = timing.file_inputs(root,path,reviewed=reviewed)
    name = frame_model(path,stamp,candidate,all_languages=all_languages)
    if not name:
        return "untagged",0,0
    if reviewed and stamp["sourceSHA256"]!=reviews[key]["sha256"]:
        raise ValueError("Review changed while checking")
    if old is not None:
        timing.validate(prior_report,stamp,candidate)
    sources,activity = timing.load_sources(path,files,stamp,imported)
    if __package__:
        from . import phrase_timing, refrain_timing
    else:
        import phrase_timing
        import refrain_timing
    if augment:
        data = prior_report
    else:
        try:
            # Validate file and stem mtimes, size, shape and score values.
            scores = (model or VocalFrames("cpu",False)).read(path,name)
        except FileNotFoundError:
            return "no-frames",0,0
        fit = match(candidate,sources,activity,scores) if stamp["regional"] else None
        if stamp["regional"] and not fit:
            # A multi-bar attack pattern plus independent verse sounds
            # can identify a call occurring throughout the song.
            fit = refrain_timing.fit(path,candidate,sources,activity,scores,root)
        if not fit or (fit["metrics"]["wordCoverage"]<.96 and
                       not fit["metrics"].get("rhythmicSourceLines")):
            fit = more_complete(fit,phrase_timing.fit(candidate,sources,activity,scores,model=name,path=path))
        if not fit:
            return "insufficient",0,0
        data = dict(stamp,**fit)
    if restore_calls and not data["metrics"].get("rhythmicSourceLines"):
        restored = refrain_timing.restore_calls(path,candidate,data,activity,root)
        if restored:
            data = restored
        elif augment:
            return "preserved",0,0
    timing.validate(data,stamp,candidate,sources)
    duration = candidate["duration"]
    stem,_,raw,_,before = qa.inputs(root,path,path.stat(),imported,duration,[],
                                    word_length=sung_words.native_length)
    if not stem or before["LRC"] or before["VDJ"]:
        return "protected",0,0
    lines = [(i,x["start"],qa.pieces(x["text"])) for i,x in enumerate(candidate["lines"])]
    verified = qa.validate_refined(data,lines,duration,raw)
    prior = prior_report["words"] if augment else qa.baseline(before,duration)[1]
    if len(verified)<=len(prior):
        return "no-gain",0,0
    if apply:
        if (timing.file_inputs(root,path,reviewed=reviewed)[1]!=stamp or
                (target.read_bytes() if target.exists() else None)!=old):
            raise ValueError("Lyrics changed during recovery")
        if reviewed:
            # Publish the reviewed bytes unchanged, preserving the precise
            # stamp. An existing provider file must never be overwritten.
            with tempfile.TemporaryDirectory(dir=source.parent) as tmp:
                staged = Path(tmp)/"approved.json"
                shutil.copy2(reviewed,staged)
                staged.chmod(0o600)
                if hashlib.sha256(staged.read_bytes()).hexdigest()!=stamp["sourceSHA256"]:
                    raise ValueError("Staged data differs from review")
                os.link(staged,source)
        if timing.file_inputs(root,path)[1]!=stamp:
            raise ValueError("Recording changed during recovery")
        timing.atomic_json(target,data)
    return "recovered" if apply else "eligible",len(prior),len(verified)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("tracks",type=Path,nargs="*",help="Process only these local recordings")
    parser.add_argument("--all-languages",action="store_true",help="Check other languages using their own word timing models")
    parser.add_argument("--restore-calls",action="store_true",help="Fill missing repeated vocalizations without moving any approved words")
    parser.add_argument("--fill-frames",action="store_true",help="Analyze missing vocal scores with locally installed models")
    parser.add_argument("--device",choices=("auto","cpu","mps"),default="auto",
                        help="Device for missing local acoustic scores")
    parser.add_argument("--reviewed",type=Path,help="Private sheet for alternate soundtrack credits")
    parser.add_argument("--apply",action="store_true",help="Publish newly verified clocks")
    args = parser.parse_args()
    root = timing.ROOT
    sheet = timing.read_json(args.reviewed) if args.reviewed else {}
    records = fetch.as_dict(root/"synced-lyrics/state/releases.json")
    imported = {qa.canonical(k):v for k,v in fetch.as_dict(root/"speech/virtualdj.json").items()}
    pool = root/"record-pool.json"
    modified = timing.mtime(pool)
    regional = timing.regional_tracks(pool,modified) | latin_tracks(pool,modified)
    totals = Counter()
    prior = updated = 0
    tracks = list(dict.fromkeys(t.resolve() for t in args.tracks)) if args.tracks else qa.recordings(root)
    if args.all_languages:
        tracks.sort(key=lambda path:qa.canonical(path) in regional)
    else:
        tracks = [path for path in tracks if qa.canonical(path) in regional]
    model = VocalFrames(args.device,args.fill_frames)
    for i,path in enumerate(tracks,1):
        try:
            sung_words.ready()
            status,before,after = recover(path,imported,records,args.reviewed,sheet,args.apply,model,
                                          all_languages=args.all_languages,restore_calls=args.restore_calls)
            print(f'{i}/{len(tracks)} {timing.digest(path)[:10]} {status}',flush=True)
            totals[status]+=1
            prior+=before
            updated+=after
        except (InterruptedError,KeyboardInterrupt):
            return 130
        except (*qa.BAD,RuntimeError,ImportError) as error:
            totals["failed"]+=1
            print(timing.digest(path)[:10],type(error).__name__,flush=True)
    print(json.dumps(dict(status=totals,previousWords=prior,verifiedWords=updated)))
    return int(bool(totals["failed"]))


if __name__=="__main__":
    raise SystemExit(main())
