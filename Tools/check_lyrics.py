"""Compare local ASR caches with imported word transcripts without printing any lyrics."""
from pathlib import Path
import json
import re
import statistics
from import_lyrics import OUTPUT, phrase_times


def normalized(rows):
    terms = [re.sub(r"[^\w]", "", row["word"].casefold()) for row in rows]
    return [term for term in terms if term]


def distance(a,b):
    # Levenshtein distance with unit word insertion, deletion and substitution.
    prev=list(range(len(b)+1))
    for i,x in enumerate(a,1):
        curr=[i]
        for j,y in enumerate(b,1):
            curr.append(min(prev[j]+1,curr[-1]+1,prev[j-1]+(x!=y)))
        prev=curr
    return prev[-1]


def benchmark(entry, rows):
    ref=normalized(entry["words"])
    wer=distance(ref,normalized(rows))/max(1,len(ref))
    # Use the unshifted imported timeline here. These timings may include
    # intros, cuts or independent drift. They are a cross-check, not truth.
    anchors=phrase_times(entry["words"])
    local=phrase_times(rows)
    delta=[local[k]-anchors[k]+entry.get("offset",0) for k in anchors.keys() & local.keys()]
    display="n/a"
    if delta:
        center=statistics.median(delta)
        display=f"{statistics.median(abs(x-center) for x in delta):.3f}s"
    return f"word edit distance / reference length {wer:.1%} | unique phrase matches {len(delta)} | timing MAD {display}"


def test_short_words():
    from transcribe import words
    # A zero-duration word and an unusually long sung word survive alignment.
    tokens = [
        dict(text=" I",id=1,p=.99,offsets={"from":1000,"to":1000},t_dtw=115),
        dict(text=" go",id=2,p=.98,offsets={"from":1000,"to":4000},t_dtw=135),
        dict(text=" again",id=3,p=.97,offsets={"from":4000,"to":5000},t_dtw=385),
    ]
    doc={"transcription":[{"text":" I go again","tokens":tokens}]}
    aligned=words(doc,6,align=True)
    assert len(aligned)==3 and aligned[0]["start"]==1.15 and aligned[0]["end"]==1.35
    assert all(r["start"]<r["end"]<=6 for r in aligned)
    assert all(a["end"]<=b["start"] for a,b in zip(aligned,aligned[1:]))


if __name__=="__main__":
    test_short_words()
    if not OUTPUT.exists():
        raise SystemExit("Import local reference lyrics first.")
    entries=json.loads(OUTPUT.read_text())
    for path,entry in entries.items():
        file=Path(path).name+".json"
        source=[OUTPUT.parent/name/file for name in ["words","vocals"]]
        if all(f.is_file() for f in source):
            print(Path(path).name)
            for cache in source:
                print(cache.parent.name, benchmark(entry,json.loads(cache.read_text())))
