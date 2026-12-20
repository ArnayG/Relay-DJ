"""Synthetic regressions by default. --holdout checks existing caches read-only.

The optional comparison excludes VirtualDJ and derived alignment tables while
fitting. A previously imported VirtualDJ line can already have a track-wide
offset based on local speech, so also report never-shifted recordings alone.
None of these clocks are human timing labels. Output is aggregate numbers only.
"""
import json
import math
from pathlib import Path
from statistics import median
import sys
import tempfile
import time
import unicodedata
import unittest

if __package__:
    from . import refine_lyrics as engine
else:
    import refine_lyrics as engine


def fixture(lines=18, shift=lambda j: 0., omit=(), cut=(), repeated=False):
    """Arbitrary IDs make order, omission, repetition and word identity testable."""
    reference, speech, provider = [], [], []
    duration = lines*4+70.
    activity = [0.] * int(duration*10)
    for j in range(lines):
        offset = shift(j)
        at = 3+j*4
        tag = 999 if repeated and j%3==1 else j
        keys = [f"code{tag}x{i}" for i in range(6)]
        reference.append(dict(start=at,text=" ".join(keys)))
        for i,key in enumerate(keys):
            t = at+i*.38
            provider.append(dict(start=t,end=t+.37,word=key))
            if j in cut:
                continue
            observed = t+offset
            for b in range(int(observed*10),int((observed+.4)*10)):
                activity[b] = .92
            if i not in omit:
                speech.append(dict(start=observed,end=observed+.34,word=key,confidence=.93))
    return reference, speech, provider, engine.Activity(activity), duration


def fit(data, with_provider=False):
    lines, speech, provider, voice, duration = data
    sources = {"VOCALS":engine.transcript(speech,duration,voice)}
    result = engine.refine(lines,sources,voice,duration,provider if with_provider else None)
    engine.validate(dict(result,duration=duration),dict(duration=duration),dict(lines=lines))
    return result


class Refine(unittest.TestCase):
    def test_long_intro_and_drift(self):
        data = fixture(shift=lambda j:21.3517+.012*j,repeated=True)
        r = fit(data)
        self.assertTrue(r["approved"])
        self.assertEqual(len(r["words"]),len(data[1]))
        error = max(abs(a["start"]-b["start"]) for a,b in zip(r["words"],data[1]))
        self.assertLess(error,.000001)

    def test_video_break_does_not_stretch_words(self):
        data = fixture(shift=lambda j:1.5 if j<9 else 14.65)
        r = fit(data)
        self.assertTrue(r["approved"])
        self.assertEqual(r["metrics"]["cuts"],1)
        self.assertGreater(r["lines"][9]["start"]-r["lines"][8]["end"],12)
        self.assertEqual(r["lines"][9]["start"],53.65)

    def test_removed_verse_is_not_sung_over_following_chorus(self):
        data = fixture(shift=lambda j:0 if j<10 else -8.,cut=(8,9))
        r = fit(data)
        self.assertTrue(r["approved"])
        self.assertEqual([x["sourceIndex"] for x in r["lines"]],[i for i in range(18) if i not in (8,9)])
        self.assertEqual(r["metrics"]["cuts"],1)

    def test_short_words_in_asr_gap_recovered_but_not_cues(self):
        data = fixture(omit=(2,3))
        for line in data[0]:
            text = line["text"].split()
            text[2:4] = ["a","I"]
            line["text"] = " ".join(text)
        r = fit(data)
        self.assertTrue(r["approved"])
        self.assertEqual(len(r["words"]),18*6)
        self.assertEqual(sum(w["confidence"]<.75 for w in r["words"]),36)

    def test_native_provider_clock_with_omitted_syllable(self):
        data = fixture(shift=lambda j:8.123456,omit=(2,))
        for row in data[2][2::6]:
            row["start"] += .11234
        r = fit(data,True)
        self.assertTrue(r["approved"])
        self.assertEqual(r["metrics"]["providerWords"],18*6)
        self.assertAlmostEqual(r["words"][2]["start"],data[2][2]["start"]+8.123456,places=6)
        self.assertLess(r["words"][2]["confidence"],.75)

    def test_noisy_optional_provider_does_not_change_text(self):
        data = fixture()
        data[2][3]["word"] = "substitution"
        r = fit(data,True)
        self.assertTrue(r["approved"])
        self.assertEqual(r["metrics"]["providerWords"],17*6)
        self.assertEqual(r["words"][3]["word"],"code0x3")

    def test_low_information_or_different_release_rejected(self):
        data = fixture()
        for item in data[1]:
            item["word"] = "unknown"
        self.assertFalse(fit(data)["approved"])
        data = fixture(repeated=True)
        for row in data[1]:
            if not row["word"].startswith("code999"):
                row["word"]="replacement"
        self.assertFalse(fit(data)["approved"])

    def test_source_order_reversal_rejected(self):
        data = fixture()
        words = [w["word"] for w in reversed(data[1])]
        for w,key in zip(data[1],words):
            w["word"] = key
        self.assertFalse(fit(data)["approved"])

    def test_ambiguous_chorus_in_second_source_cannot_pull_the_clock(self):
        lines,speech,_,voice,duration = fixture(repeated=True,shift=lambda j:32.)
        other = [dict(w) for w in speech]
        for w in other:
            if w["word"].startswith("code999"):
                w["start"] -= 24
                w["end"] -= 24
        sources = {key:engine.transcript(feed,duration,voice)
                   for key,feed in (("VOCALS",speech),("MIX",other))}
        result=engine.refine(lines,sources,voice,duration)
        self.assertTrue(result["approved"])
        self.assertEqual(len(result["words"]),len(speech))
        self.assertEqual(result["metrics"]["cuts"],0)
        self.assertLess(max(abs(w["start"]-s["start"]) for w,s in zip(result["words"],speech)),.001)

    def test_only_unique_phrases_receive_consensus(self):
        lines,speech,_,voice,duration = fixture(repeated=True)
        _,ref = engine.reference(lines)
        local = engine.transcript(speech,duration,voice)
        pairs = engine.consensus(ref,{"VOCALS":local,"MIX":local})
        self.assertIn(0,pairs)
        self.assertNotIn(8,pairs)
        self.assertEqual(engine.consensus(ref,{"VOCALS":local}),{})

    def test_disjoint_local_supplements_are_caption_only(self):
        lines,speech,_,voice,duration = fixture(shift=lambda j:0 if j<9 else 13.)
        sources = {}
        for n,(origin,start) in enumerate((("VOCALS",39.),("MIX",45.))):
            additions = [dict(word=f"cue{n}part{i}",start=start+.4*i,end=start+.4*i+.35,confidence=.98)
                         for i in range(5)]
            for i in range(int(start*10),int((start+2)*10)):
                voice.x[i]=.95
            ordered = sorted(speech+additions,key=lambda row:row["start"])
            sources[origin] = engine.transcript(ordered,duration,voice)
        result = engine.refine(lines,sources,voice,duration)
        self.assertTrue(result["approved"])
        extra = [l for l in result["lines"] if l["sourceIndex"]==-1]
        self.assertEqual([l["origin"] for l in extra],["VOCALS","MIX"])
        self.assertEqual(result["metrics"]["localWords"],10)
        for line in extra:
            i = line["firstWord"]
            self.assertTrue(all(w["confidence"]<.75 and w["timing"]=="estimated"
                                for w in result["words"][i:i+line["wordCount"]]))
        engine.validate(dict(result,duration=duration),dict(duration=duration),dict(lines=lines),sources)
        extra[0]["sourceWordIndices"][0] += 1
        with self.assertRaises(ValueError):
            engine.validate(dict(result,duration=duration),dict(duration=duration),dict(lines=lines),sources)

    def test_incomplete_source_does_not_replace_the_show(self):
        data = fixture(lines=30)
        del data[0][8:]
        result = fit(data)
        self.assertFalse(result["approved"])
        self.assertEqual(result["words"],[])
        self.assertEqual(result["lines"],[])

    def test_identical_duplicate_lines_do_not_double_emit(self):
        data = fixture()
        data[0].insert(2,data[0][1].copy())
        result = fit(data)
        self.assertTrue(result["approved"])
        self.assertEqual(len(result["words"]),len(data[1]))

    def test_repeated_noise_is_not_a_local_gap_phrase(self):
        data = fixture(shift=lambda j:0 if j<9 else 14.)
        data[1].extend(dict(word="repeat",start=40+.4*i,end=40+.4*i+.35,confidence=.98)
                       for i in range(16))
        data[1].sort(key=lambda w:w["start"])
        data[3].x[400:470]=[.9]*70
        result = fit(data)
        self.assertEqual(result["metrics"]["localWords"],0)

    def test_runaway_recognizer_token_does_not_drop_a_recording(self):
        data = fixture()
        data[1][4]["word"] = "noise"*66
        result = fit(data)
        self.assertTrue(result["approved"])
        self.assertEqual(len(result["words"]),len(data[1]))
        self.assertEqual(result["words"][4]["word"],"code0x4")
        self.assertLess(result["words"][4]["confidence"],.75)

    def test_delayed_last_word_needs_a_matching_suffix(self):
        words = [dict(start=i*.3,end=i*.3+.2,word=f"item{i}",timing="estimated")
                 for i in range(3)]
        lines = [dict(firstWord=0,wordCount=3,start=0.,end=.8)]
        sound = engine.Activity([.98]*30)
        heard = [engine.Word("item1","item1",.3,1.64,.95,0),
                 engine.Word("item2","item2",1.65,2.42,.97,1)]
        isolated = {"VOCALS":heard[-1:]}
        self.assertEqual(engine.resolve_endings(words,lines,isolated,sound,3.),0)
        self.assertEqual(engine.resolve_endings(words,lines,{"VOCALS":heard},sound,3.),1)
        self.assertEqual(words[-1]["start"],1.65)
        self.assertEqual(lines[0]["end"],2.42)

    def test_opening_gap_requires_two_source_confirmation_for_single_word(self):
        lines,speech,_,voice,duration=fixture()
        voice.x[:10]=[.85]*10
        speech.insert(0,dict(word="call",start=.1,end=.82,confidence=.99))
        source=engine.transcript(speech,duration,voice)
        single=engine.refine(lines,{"VOCALS":source},voice,duration)
        both=engine.refine(lines,{"VOCALS":source,"MIX":source},voice,duration)
        self.assertEqual(single["metrics"]["localWords"],0)
        self.assertEqual(both["metrics"]["localWords"],1)
        self.assertEqual(both["lines"][0]["sourceIndex"],-1)
        self.assertEqual(both["words"][0]["timing"],"estimated")

    def test_silent_stem_rejected(self):
        data = fixture()
        data[3].x[:] = [0.]*len(data[3].x)
        self.assertFalse(fit(data)["approved"])

    def test_silence_trim_cannot_create_a_trigger_in_a_rest(self):
        lines,ref=engine.reference([dict(start=0.,text="first next")])
        voice=engine.Activity([0.]*4+[.9]*12)
        hits={0:(engine.Word("first","first",0.,.8,.99),True,3),
              1:(engine.Word("next","next",.8,1.1,.99),True,3)}
        words,_=engine.render(lines,ref,{0:0.},hits,1.6,voice)
        self.assertLess(words[0]["confidence"],.75)
        self.assertEqual(words[0]["timing"],"estimated")
        self.assertEqual(words[1]["timing"],"anchor")

    def test_unicode_graphemes_remain_distinct(self):
        for first,second in (("कि","की"),("क","क्"),("ਪ","ਪੂ"),("ਤ","ਤਂ"),("का","क")):
            self.assertNotEqual(engine.token(first),engine.token(second))
        for first,second in (("E\u0301","é"),("DON’T","don't"),("क़","क़")):
            self.assertEqual(engine.token(first),engine.token(second))
        lines=[dict(start=3,text="♪ कि की ¡go! ਤਂ …")]
        _,words = engine.reference(lines)
        self.assertEqual([x.key for x in words],["कि","की","go","ਤਂ"])
        self.assertEqual(" ".join(x.text for x in words),lines[0]["text"])

    def test_stamps_and_collisions(self):
        with tempfile.TemporaryDirectory() as folder:
            root=Path(folder)
            lines,speech,provider,activity,duration = fixture()
            track = root/"session"/"sample.mp3"
            track.parent.mkdir()
            track.write_bytes(b"metadata fixture")
            key = engine.digest(track)
            source=root/"synced-lyrics"/(key+".json")
            target=root/"refined-lyrics"/(key+".json")
            base=track.name+".json"
            stamp=dict(size=track.stat().st_size,modified=track.stat().st_mtime,version=1)
            candidate=dict(stamp,approved=True,key=key,source="LRCLIB",duration=duration,id=71,
                           confidence=.9,lines=lines,words=provider)
            stem=dict(stamp,path=str(track),frames=int(duration*44100),sampleRate=44100,
                      hop=.1,activity=activity.x)
            engine.atomic_json(source,candidate)
            engine.atomic_json(root/"stems-audio"/base,stem)
            engine.atomic_json(root/"speech"/"vocals"/base,speech)
            opts=dict(paths=[track],root=root)
            self.assertFalse(target.is_file())
            self.assertEqual(engine.refine_library(**opts,verify=True)["failed"],1)
            self.assertFalse(target.is_file())
            self.assertEqual(engine.refine_library(**opts)["approved"],1)
            self.assertEqual(engine.refine_library(**opts,verify=True)["cached"],1)
            candidate["id"]=72
            engine.atomic_json(source,candidate)
            self.assertEqual(engine.refine_library(**opts,verify=True)["failed"],1)
            self.assertEqual(engine.refine_library(**opts)["approved"],1)
            record=json.loads(target.read_bytes())
            self.assertEqual(record["id"],72)
            record["words"][4]["start"] = 0
            engine.atomic_json(target,record)
            self.assertEqual(engine.refine_library(**opts,verify=True)["failed"],1)
            self.assertEqual(engine.refine_library(**opts)["approved"],1)
            engine.atomic_json(root/"stems-audio"/base,dict(stem,path=str(root/"other"/track.name)))
            self.assertEqual(engine.refine_library(**opts)["failed"],1)
            track.write_bytes(b"different")
            self.assertEqual(engine.refine_library(**opts)["failed"],1)

def landmarks(words):
    result = {}
    for i in range(len(words)-2):
        group = words[i:i+3]
        keys = tuple(w[0] for w in group)
        if len(set(keys))>=2 and group[2][1]-group[0][1]<=2.7:
            result[keys] = group[0][1] if keys not in result else None
    return {k:v for k,v in result.items() if v is not None}


def holdout(root=engine.ROOT):
    """Compare only the same unique phrase starts across all four clocks."""
    path = root/"speech"/"virtualdj.json"
    imported = engine.read_json(path) if path.is_file() else {}
    hidden = {unicodedata.normalize("NFC",k):v for k,v in imported.items()}
    def bucket():
        return dict(candidates=0,approved=0,comparable=0,provider=[],stem=[],refined=[])
    groups = {"all":bucket(),"unshifted":bucket()}
    for source in engine.recordings(root):
        item = hidden.get(unicodedata.normalize("NFC",str(source)))
        if not item or abs(item["modified"]-source.stat().st_mtime)>=.001:
            continue
        time.sleep(.055)
        c,s,f = engine.file_inputs(root,source)
        inputs,voice = engine.load_sources(source,f,dict(s,alignmentModified=0),{})
        if "VDJ" in inputs:
            raise ValueError("Held-out source entered the fit")
        fitted = engine.refine(c["lines"],inputs,voice,c["duration"],c.get("words"))
        reference = landmarks([(engine.token(w["word"]),w["start"]) for w in item["words"]])
        text = engine.reference(c["lines"],c.get("words"))[1]
        provider = landmarks([(w.key,w.t) for w in text])
        stem = landmarks([(w.key,w.t) for w in inputs.get("VOCALS",[])])
        refined = landmarks([(engine.token(w["word"]),w["start"]) for w in fitted["words"]])
        common = set(reference)&set(provider)&set(stem)&set(refined)
        for key,group in groups.items():
            if key=="unshifted" and item.get("offset"):
                continue
            group["candidates"]+=1
            group["approved"]+=int(fitted["approved"])
            if len(common)<4:
                continue
            group["comparable"]+=1
            for name,clock in (("provider",provider),("stem",stem),("refined",refined)):
                group[name].extend(abs(clock[k]-reference[k]) for k in common)
    for group in groups.values():
        for label in ("provider","stem","refined"):
            values = sorted(group[label])
            group[label] = dict(n=len(values))
            if values:
                group[label].update(median_ms=round(1000*median(values)),
                                    p90_ms=round(1000*values[math.ceil(.9*len(values))-1]))
    return groups


if __name__=="__main__":
    if sys.argv[1:]==["--holdout"]:
        print(json.dumps(holdout(),sort_keys=True))
    else:
        unittest.main()
