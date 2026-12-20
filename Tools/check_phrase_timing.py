"""Synthetic phrase-time tests and an optional offline corpus challenge.

The library mode reads only cached scores and anonymous counts. It never
writes lyrics or opens a network connection.
"""
from collections import Counter
import json
from random import Random
import sys
import tempfile
from pathlib import Path
import unittest
from unittest.mock import patch

if __package__:
    from . import check_indic_timing as fixtures, phrase_timing as fit, recover_indic
else:
    import check_indic_timing as fixtures
    import phrase_timing as fit
    import recover_indic


class PhraseTests(unittest.TestCase):
    def test_latin_recovery_requires_explicit_genre(self):
        with tempfile.TemporaryDirectory() as folder:
            pool = Path(folder)/"record-pool.json"
            pool.write_text(json.dumps({"vocals":{"genres":["Rap","Latin"]},
                                        "mix":{"genres":["Reggaeton"]},
                                        "other":{"genres":["Latin House"]},
                                        "broken":{"genres":"Latin"},"new":{}}))
            self.assertEqual(recover_indic.latin_tracks(pool,1),{"vocals","mix"})
            self.assertFalse(recover_indic.latin_tracks(pool,0))

    def test_english_frame_alphabet(self):
        import numpy as np
        labels = fit.indic.ENGLISH_LABELS
        scores = np.full((8,len(labels)),-20.)
        for j,letter in enumerate("--he-ya|"):
            scores[j,labels.index(letter)] = 0.
        self.assertEqual(fit.indic.bursts(scores,6,alphabet=labels)[0].key,"heya")
        with self.assertRaises(ValueError):
            fit.indic.bursts(scores,6)
        item,sources,voice = fixtures.fixture()
        with patch.object(fit.indic,"bursts",return_value=sources["VOCALS"]) as decode:
            result = fit.fit(item,sources,voice,None,model="english")
            decode.assert_called_once_with(None,6,alphabet=labels)
            self.assertEqual(result["metrics"]["frameModel"],"english")
            self.assertGreaterEqual(result["metrics"]["uniqueBlocks"],4)

    def test_one_repeating_verse_cannot_identify_the_playthrough(self):
        rows = [dict(start=2*j,text=body) for j,body in enumerate(
            ["jam mu se ko","za ni chao pe","jo ka yi raa","mira ke yee","tuk bo la na"]*6)]
        _,words = fit.timing.reference(rows)
        reference = fit.indic.Stream(words)
        self.assertIsNone(fit.locate(reference,[reference]))

    def test_contrast_and_order(self):
        self.assertAlmostEqual(fit.similarity("kriastom","kriastom"),1)
        self.assertLess(fit.similarity("kriastom","motsairk"),.4)
        self.assertEqual(fit.similarity("ktg","ktg"),0.)
        self.assertEqual(fit.similarity("abcde","z"*20),0.)

    def test_release_and_voice_guards(self):
        item,sources,voice = fixtures.fixture()
        with patch.object(fit.indic,"bursts",return_value=sources["VOCALS"]):
            result = fit.fit(item,sources,voice,None)
            self.assertTrue(result)
            self.assertTrue(all(w["confidence"]<.75 for w in result["words"]))
            self.assertFalse(fit.fit(item,dict(sources,VDJ=sources["VOCALS"]),voice,None))
            self.assertFalse(fit.fit(dict(item,approved=False),sources,voice,None))
            self.assertFalse(fit.fit(dict(item,resultDuration=90),sources,voice,None))
            self.assertFalse(fit.fit(item,sources,fit.timing.Activity(),None))

    def test_wrong_words_and_distractors(self):
        item,sources,voice = fixtures.fixture()
        rows = item["lines"]
        with patch.object(fit.indic,"bursts",return_value=sources["VOCALS"]):
            for block in range(3):
                altered = [dict(r,text="ki ba lu ta dum ni") if i//8==block else r
                           for i,r in enumerate(rows)]
                self.assertFalse(fit.fit(dict(item,lines=altered),sources,voice,None))
            reordered = [dict(row,text=donor["text"]) for row,donor in zip(rows,reversed(rows))]
            self.assertFalse(fit.fit(dict(item,lines=reordered),sources,voice,None))
            displaced = [dict(row,start=row["start"]+13) for row in rows]
            self.assertFalse(fit.fit(dict(item,lines=displaced),sources,voice,None))
        with patch.object(fit.indic,"bursts",return_value=[]):
            self.assertFalse(fit.fit(item,sources,voice,None))

    def test_clock_can_correct_uniform_intro_offset(self):
        item,sources,voice = fixtures.fixture(offset=.18)
        moved = dict(item,lines=[dict(row,start=row["start"]+4) for row in item["lines"]])
        with patch.object(fit.indic,"bursts",return_value=sources["VOCALS"]):
            result = fit.fit(moved,sources,voice,None)
            self.assertTrue(result)
            self.assertAlmostEqual(result["metrics"]["phoneticOffset"],-3.82,delta=.08)
            self.assertAlmostEqual(result["words"][0]["start"],2.18,delta=.15)

    def test_short_calls_need_silences(self):
        rows = [dict(start=2*j,text="ko ki") for j in range(10)]
        lines,ref = fit.timing.reference(rows)
        voice = fit.timing.Activity([.9]*220,.1)
        self.assertFalse(fit.repeated_pickup("ko ki",lines,ref,voice,0))
        level = [0.]*220
        for j in range(10):
            level[20*j+4:20*j+16] = [.95]*12
        voice = fit.timing.Activity(level,.1)
        self.assertEqual(10,len(fit.repeated_pickup("ko ki",lines,ref,voice,0)))
        self.assertFalse(fit.repeated_pickup("ni ko",lines,ref,voice,0))


def library():
    """Check real release candidates against mismatched audio and false verses."""
    if __package__:
        from . import sung_words, check_lyrics_quality as qa
    else:
        import sung_words
        import check_lyrics_quality as qa
    engine = fit.timing
    random = Random(92)
    root = engine.ROOT
    cache = recover_indic.VocalFrames("cpu",False)
    imported = {qa.canonical(k):v for k,v in qa.read(root/"speech/virtualdj.json",{}).items()}
    corpus = []
    for path in engine.recordings(root):
        item,stamp,files = engine.file_inputs(root,path)
        name = recover_indic.frame_model(path,stamp,item,all_languages=True)
        if (root/"phonetics"/name/(stamp["key"]+".npz")).is_file():
            corpus.append((item,path,name))
    attempted,failures,stats = Counter(),Counter(),Counter()
    for i,(_,path,model) in enumerate(corpus):
        sung_words.ready()
        try:
            scores = cache.read(path,model)
        except FileNotFoundError:
            continue
        item,stamp,files = engine.file_inputs(root,path)
        sources,voice = engine.load_sources(path,files,stamp,imported)
        stats[model]+=1
        def negative(name,lines):
            attempted[name]+=1
            if fit.fit(dict(item,lines=lines,words=[]),sources,voice,scores,model=model,path=path):
                failures[name]+=1
        rows = item["lines"]
        positive = fit.fit(item,sources,voice,scores,model=model,path=path)
        if positive:
            stats["positive"]+=1
            stats["words"]+=len(positive["words"])
            stats["unsafe"]+=sum(w["confidence"]>=.75 for w in positive["words"])
        # Same nominal duration, metadata and local singing. Only the words
        # and supplied timestamps are changed in these tests.
        for j in (1,3,7):
            foreign = corpus[(i+j)%len(corpus)][0]["lines"]
            if foreign!=rows:
                negative("wrongSong",foreign)
        foreign = corpus[(i+1)%len(corpus)][0]["lines"]
        if foreign!=rows:
            for block in range(3):
                mixed = [dict(row,text=foreign[j%len(foreign)]["text"])
                         if j*3//len(rows)==block else row for j,row in enumerate(rows)]
                negative("wrongVerse",mixed)
        tokens = [w for row in rows for w in row["text"].split()]
        random.shuffle(tokens)
        mixed = [dict(row,text=" ".join(tokens.pop() for _ in row["text"].split())) for row in rows]
        negative("scrambled",mixed)
        # A safe realignment can repair short constant offsets. A gross
        # displacement outside the search window must never be accepted.
        negative("shifted", [dict(row,start=row["start"]+15) for row in rows])
    print(json.dumps(dict(tracks=len(corpus),stats=stats,attempts=attempted,falseApprovals=failures)))
    return int(not corpus or not stats["positive"] or stats["unsafe"] or bool(failures))


if __name__=="__main__":
    if sys.argv[1:]==["--library"]:
        sys.exit(library())
    unittest.main()
