"""Cross-script timing checks. Synthetic by default. --library reads caches only.

The corpus checks deliberately simulate incorrect reference clocks and lyrics.
Only aggregate statistics are printed. No lyrics or model data leave memory.
"""
from __future__ import annotations

from collections import Counter, defaultdict
from dataclasses import replace
import json
from random import Random
from statistics import median
import sys
import unittest

if __package__:
    from . import refine_lyrics as engine, indic_timing, check_lyrics_quality as qa
else:
    import refine_lyrics as engine
    import indic_timing
    import check_lyrics_quality as qa


def fixture(script="latin",offset=.34):
    """Deterministic non-lyrical syllables with paired transliterations."""
    rng = Random(12)
    alpha = "kgtdpnmrls"
    consonants = {"hindi":"कगतदपनमरलस", "punjabi":"ਕਗਤਦਪਨਮਰਲਸ", "latin":alpha}
    symbols = consonants[script]
    duration = 105.
    rows,speech = [],[]
    level = [0.]*int(duration*10)
    for j in range(24):
        t = 2.+j*4
        words = []
        for i in range(6):
            a,b,c = rng.sample(range(len(symbols)),3)
            raw = alpha[a]+"a"+alpha[b]+"a"+alpha[c]
            words.append(raw if script=="latin" else symbols[a]+symbols[b]+symbols[c])
            start = t+offset+.46*i
            for ix in range(int(10*start),int(10*(start+.5))):
                level[ix] = .93
            speech.append(engine.Word(raw,raw,start,start+.42,.91,len(speech)))
        rows.append(dict(start=t,text=" ".join(words)))
    candidate = dict(source="LRCLIB",approved=True,confidence=.99,duration=duration,
                     resultDuration=duration-.4,lines=rows)
    return candidate,{"VOCALS":speech},engine.Activity(level)


def check_fit(candidate,sources,activity,tagged=True):
    result = engine.phonetic_fit(candidate,sources,activity,tagged)
    if result:
        duration = candidate["duration"]
        engine.validate(dict(result,duration=duration),dict(duration=duration),candidate,sources)
        lines = [(i,w["start"],qa.pieces(w["text"])) for i,w in enumerate(candidate["lines"])]
        qa.validate_refined(result,lines,duration,{})
    return result


class Recovery(unittest.TestCase):
    def test_local_letter_scores(self):
        try:
            import numpy as np
            if __package__:
                from . import recover_indic
            else:
                import recover_indic
        except ImportError:
            self.skipTest("Optional stem Python environment unavailable")
        candidate,sources,voice = fixture()
        scores = np.full((int(candidate["duration"]*50),28),-30.,dtype=np.float32)
        scores[:,0] = 0
        for w in sources["VOCALS"]:
            for n,ch in enumerate(w.key):
                start = round((w.t-.0125)*50)+n*4
                scores[start:start+2,0] = -30
                scores[start:start+2,indic_timing.MMS_LABELS.index(ch)] = 0
        observed = indic_timing.bursts(scores,6)
        self.assertEqual([w.key for w in observed],[w.key for w in sources["VOCALS"]])
        self.assertFalse(engine.phonetic_fit(candidate,{},voice,False,acoustic=observed))
        self.assertFalse(recover_indic.match(candidate,dict(VDJ=sources["VOCALS"]),voice,scores))
        for local in (sources,{}):
            result = recover_indic.match(candidate,local,voice,scores)
            self.assertTrue(result and result["approved"])
            self.assertEqual(result["metrics"]["decoder"],"MMS_FA")
            self.assertTrue(all(w["confidence"]<.75 and w["timing"]!="anchor" for w in result["words"]))
            stamp = dict(duration=candidate["duration"])
            engine.validate(dict(result,**stamp),stamp,candidate,local)
        rows = candidate["lines"]
        for bad in ([dict(x,start=x["start"]+3) for x in rows],
                    [dict(x,text=y["text"]) for x,y in zip(rows,reversed(rows))]):
            self.assertFalse(recover_indic.match(dict(candidate,lines=bad),sources,voice,scores))
        for third in range(3):
            mixed = [dict(row,text="test one two three four five") if i//8==third else row
                     for i,row in enumerate(rows)]
            self.assertFalse(recover_indic.match(dict(candidate,lines=mixed),sources,voice,scores))
        self.assertFalse(recover_indic.match(candidate,sources,voice,np.zeros_like(scores)))
        with self.assertRaises(ValueError):
            indic_timing.bursts(scores[:,:27],6)
        scores[1,2] = np.nan
        with self.assertRaises(ValueError):
            indic_timing.bursts(scores,6)

    def test_review_is_bound_to_recording_and_exact_credit(self):
        import hashlib
        from pathlib import Path
        import tempfile
        from unittest.mock import patch
        try:
            if __package__:
                from . import recover_indic as tool
            else:
                import recover_indic as tool
        except ImportError:
            self.skipTest("Optional stem Python environment unavailable")
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            path = root/"recording"
            path.write_bytes(b"synthetic")
            key = engine.digest(path)
            release = dict(size=path.stat().st_size,modified=path.stat().st_mtime,
                           title="Test",artist="Singer")
            clock = "\n".join("[00:%02d.00]mock%d"%(i*4,i) for i in range(4))
            official = root/f"official-{key}-17.json"
            item = dict(release,key=key,id=17,version=1,source="LRCLIB",approved=True,
                        duration=24,resultDuration=24,syncedLyrics=clock,
                        lines=tool.fetch.lines_for(clock,24))
            item["artist"] = "Composer, Singer"
            qa.save(official,item)
            review = dict(release,providerID=17,providerArtist=item["artist"],providerTitle=item["title"],
                          sha256=hashlib.sha256(official.read_bytes()).hexdigest())
            self.assertEqual(tool.alternate(root,review,release,path,24),official)
            for edit in (dict(sha256="0"*64),dict(modified=0),dict(size=0),
                         dict(providerArtist="Wrong"),dict(providerTitle="Test remix")):
                with self.assertRaises(ValueError):
                    tool.alternate(root,dict(review,**edit),release,path,24)
            with self.assertRaises(ValueError):
                tool.alternate(root,review,release,path,23)
            target = root/"refined-lyrics"/(key+".json")
            target.parent.mkdir()
            target.write_bytes(b'{"approved":true}')
            with patch.object(engine,"ROOT",root):
                self.assertEqual(tool.recover(path,{},{},None,{},True)[0],"preserved")
            self.assertEqual(target.read_bytes(),b'{"approved":true}')

    def test_reconstruction_and_offset(self):
        c,s,v = fixture()
        self.assertFalse(check_fit(c,s,v,tagged=False))
        trial = check_fit(c,s,v)
        self.assertTrue(trial and trial["approved"])
        self.assertLess(abs(trial["metrics"]["phoneticOffset"]-.34),.06)
        self.assertTrue(all(w["confidence"]<.75 for w in trial["words"]))
        self.assertGreaterEqual(len(trial["words"]),135)
        self.assertLess(max(abs(x["start"]-y.t) for x,y in zip(trial["words"],s["VOCALS"])),.04)

    def test_scripts_preserved(self):
        try:
            indic_timing.romanizer()
        except (ImportError,OSError):
            self.skipTest("Optional transliterator unavailable")
        for script in ("hindi","punjabi"):
            with self.subTest(script=script):
                c,s,v = fixture(script)
                trial = check_fit(c,s,v,tagged=False)
                self.assertTrue(trial and trial["approved"])
                self.assertTrue(all(w["timing"]!="anchor" for w in trial["words"]))
                self.assertTrue(all(row["text"]==c["lines"][row["sourceIndex"]]["text"]
                                    for row in trial["lines"]))

    def test_unverified_or_different_release(self):
        c,s,v = fixture()
        for change in (dict(source="other"),dict(approved=False),dict(confidence=.81),
                       dict(resultDuration=c["duration"]+1.5),dict(resultDuration=None)):
            self.assertFalse(check_fit(dict(c,**change),s,v))
        self.assertFalse(check_fit(c,dict(s,VDJ=s["VOCALS"]),v))
        self.assertFalse(check_fit(c,{"MIX":s["VOCALS"]},v))
        self.assertFalse(check_fit(c,s,engine.Activity([0.]*len(v.x))))
        self.assertFalse(check_fit(*fixture(offset=4.)))

    def test_reordered_or_partial_verse(self):
        c,s,v = fixture()
        rows = c["lines"]
        rev = [dict(w,text=z["text"]) for w,z in zip(rows,reversed(rows))]
        self.assertFalse(check_fit(dict(c,lines=rev),s,v))
        for block in range(3):
            mixed = [dict(w,text=rev[i]["text"]) if i//8==block else w for i,w in enumerate(rows)]
            self.assertFalse(check_fit(dict(c,lines=mixed),s,v))

    def test_repetition_is_not_independent_support(self):
        c,s,v = fixture()
        same = [dict(w,text=c["lines"][0]["text"]) for w in c["lines"]]
        observed = [replace(w,key=s["VOCALS"][i%6].key) for i,w in enumerate(s["VOCALS"])]
        self.assertFalse(check_fit(dict(c,lines=same),{"VOCALS":observed},v))

    def test_corrupt_trigger_is_rejected(self):
        c,s,v = fixture()
        trial = check_fit(c,s,v)
        self.assertTrue(bool(trial))
        trial["words"][0].update(timing="anchor",confidence=.92)
        with self.assertRaises(ValueError):
            engine.validate(trial,{},c,s)
        with self.assertRaises(ValueError):
            qa.validate_refined(trial,[],c["duration"],{})

    def test_sustain_stops_at_pause_and_preserves_provider(self):
        lines = [dict(start=2.,text="alpha beta"),dict(start=7.,text="gamma delta")]
        events = [dict(start=7.3,end=7.6,word="gamma"),dict(start=7.6,end=7.8,word="delta")]
        marks,ref = engine.reference(lines,events)
        levels = [.92]*43+[0.]*12+[.94]*50
        voice = engine.Activity(levels)
        held = indic_timing.sustained(marks,ref,voice,10.5,0.,1.)
        self.assertGreater(held[1].end,ref[1].end+.4)
        self.assertLessEqual(held[1].end,4.3)
        self.assertEqual(held[2:],ref[2:])
        silent = indic_timing.sustained(marks,ref,engine.Activity([0.]*105),10.5,0.,1.)
        self.assertEqual(silent,ref)


def local_records():
    root = engine.ROOT
    vdj = root/"speech/virtualdj.json"
    imported = engine.read_json(vdj) if vdj.is_file() else {}
    for path in engine.recordings(root):
        data,stamp,files = engine.file_inputs(root,path)
        if not stamp["regional"] and not any(indic_timing.INDIC.search(row["text"]) for row in data["lines"]):
            continue
        sources,voice = engine.load_sources(path,files,stamp,imported)
        if not sources.get("VOCALS"):
            continue
        yield data,sources,voice,stamp["regional"]



def holdout(data,sources,voice,tagged):
    """Hide one word at each unique paired phrase and compare its position.

    This measures agreement with local ASR, never human timing accuracy.
    """
    def distinct(stream):
        hits = defaultdict(list)
        for j,(w,v) in enumerate(zip(stream,stream[1:])):
            key = indic_timing.folded(w.key),indic_timing.folded(v.key)
            if "#" not in "".join(key) and len("".join(key))>=5 and key[0]!=key[1]:
                hits[key].append(j)
        return {key:at[0] for key,at in hits.items() if len(at)==1}

    lines,ref = engine.reference(data["lines"],data.get("words"))
    speech = sources["VOCALS"]
    a,b = distinct(ref),distinct(speech)
    pairs = []
    for key in sorted(a.keys() & b.keys()):
        i,j = a[key],b[key]
        if (ref[i].line==ref[i+1].line and min(speech[j].conf,speech[j+1].conf)>=.45
                and speech[j+1].t-speech[j].t<1.8):
            pairs.append((i,j))
    error = []
    for fold in range(min(5,len(pairs))):
        hidden = pairs[fold::5]
        ids = {j for _,j in hidden}
        local = [w for j,w in enumerate(speech) if j not in ids]
        check = check_fit(data,dict(sources,VOCALS=local),voice,tagged)
        if not check:
            continue
        first = {row["sourceIndex"]:row["firstWord"] for row in check["lines"]}
        for i,j in hidden:
            line = lines[ref[i].line]
            if line.index in first:
                predicted = check["words"][first[line.index]+i-line.left]["start"]
                error.append((abs(ref[i].t-speech[j].t),abs(predicted-speech[j].t)))
    return len(pairs),error


def library():
    """Reject unrelated tracks even when duration and metadata are held fixed."""
    rng = Random(461)
    corpus = list(local_records())
    attempts,accepted,results = Counter(),Counter(),Counter()
    withheld,errors = 0,[]

    def negative(label,reference,local,activity):
        attempts[label] += 1
        if check_fit(reference,local,activity):
            accepted[label] += 1

    for i,(data,sources,voice,tagged) in enumerate(corpus):
        rows = data["lines"]
        original = engine.refine(rows,sources,voice,data["duration"],data.get("words"))
        if not original["approved"]:
            fitted = check_fit(data,sources,voice,tagged)
            if fitted:
                m = fitted["metrics"]
                results.update(recovered=1,words=len(fitted["words"]),reference=m["inputWords"],
                               beforeGaps=m["priorGaps"],gaps=m["remainingGaps"],
                               beforeOnsets=m["priorOnsets"],onsets=m["onsets"])
                total,sample = holdout(data,sources,voice,tagged)
                withheld += total
                errors.extend(sample)
        for j,(other,_,_,_) in enumerate(corpus):
            if i==j or data["id"]==other["id"] or rows==other["lines"]:
                continue
            negative("unrelated",dict(data,lines=other["lines"],words=()),sources,voice)
        for _ in range(2):
            tokens = [word for row in rows for word in row["text"].split()]
            rng.shuffle(tokens)
            shuffled = [dict(row,text=" ".join(tokens.pop() for _ in row["text"].split()))
                        for row in rows]
            negative("scrambled",dict(data,lines=shuffled,words=()),sources,voice)
        for shift in (-8.,-3.,3.,8.):
            displaced = [dict(row,start=row["start"]+shift) for row in rows]
            negative("shifted",dict(data,lines=displaced,words=()),sources,voice)
        for block in range(3):
            # Keep every timestamp and the other two thirds of the text.
            donor = corpus[(i+1)%len(corpus)][0]["lines"]
            if donor==rows:
                continue
            mixed = [dict(row,text=donor[j%len(donor)]["text"]) if j*3//len(rows)==block else row
                     for j,row in enumerate(rows)]
            negative("wrongVerse",dict(data,lines=mixed,words=()),sources,voice)
    comparison = dict(requested=withheld,comparable=len(errors))
    for label,sample in zip(("provider","phonetic"),zip(*errors)):
        comparison[label] = dict(medianAbsMS=round(1000*median(sample),2),
                                 within250MS=sum(v<=.25 for v in sample))
    print(json.dumps(dict(tracks=len(corpus),additional=results,asrComparison=comparison,attempts=attempts,
                          falseApprovals=accepted),sort_keys=True))
    if not corpus or accepted:
        raise SystemExit(1)


if __name__=="__main__":
    if sys.argv[1:]==["--library"]:
        library()
    else:
        unittest.main()
