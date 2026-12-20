"""Synthetic tests for acoustic adjustments. No recordings or model weights required."""
import copy
import hashlib
import math
from pathlib import Path
import tempfile
import unittest

import numpy as np

from check_lyrics_quality import W
import sung_words as sw


class Timing(unittest.TestCase):
    def setUp(self):
        self.words=[W(f"sound{i}",round(i*.25,5),round((i+1)*.25,5),.55) for i in range(16)]
        self.record=dict(version=sw.VERSION,key="single",model="english",source="SYNC",
                         duration=4.,size=40,modified=2.,vocalModified=3.,reference="fit",
                         wordsSHA256=sw.word_digest(self.words))
        self.data=dict(self.record,times=sw.clocks(self.words,self.words,4.))

    def test_display_order_and_confidence(self):
        proposed={i:(w.s+.08,w.e+.04,.85,.94,5,.71) for i,w in enumerate(self.words)}
        updated,chosen=sw.correct(self.words,proposed,4,"english")
        self.assertGreater(len(chosen),10)
        self.assertTrue(all(w.text==j.text and w.c==j.c for w,j in zip(updated,self.words)))
        self.assertTrue(sw.verify(dict(self.record,times=sw.clocks(self.words,updated,4)),self.record,self.words))

    def test_weak_groups_and_bad_edges_stay_put(self):
        proposals={2:(.60,.80,.12,.9,5,.9),3:(.63,.9,.82,.8,4,.1),4:(1.10,1.20,.9,.01,2,.7),
                   5:(1.13,1.26,.95,.50,1,.7),8:(3.6,3.8,.9,.9,2,.9)}
        self.assertEqual(sw.correct(self.words,proposals,4,"english"),(self.words,{}))

    def test_crossing_and_closing(self):
        proposals={4:(1.38,1.50,.9,.9,3,.9),5:(.9,1.25,.9,.9,3,.9),15:(4.1,4.25,.92,.99,4,.86)}
        self.assertEqual(sw.correct(self.words,proposals,4,"english"),(self.words,{}))

    def test_signature_mismatch(self):
        self.assertTrue(sw.verify(self.data,self.record,self.words))
        for key in self.record:
            with self.subTest(key=key):
                value=copy.deepcopy(self.data)
                value[key]=None
                self.assertFalse(sw.verify(value,self.record,self.words))

    def test_destructive_cache_rows(self):
        for row in ([0.0],[0,.25,0,-.2],[0,.25,-.1,.2],[0,.25,0,.4],
                    [0,.25,math.nan,.2],[0,.25,0,math.inf],[0,.25,True,.25],
                    [0,.25,0,0],[.1,.25,0,.25]):
            item=copy.deepcopy(self.data)
            item["times"][0]=row
            self.assertFalse(sw.verify(item,self.record,self.words))

    def test_script_and_unicode(self):
        a=[W("café",0,.1,1),W("किताब",.1,.2,.72)]
        b=[a[0]._replace(text="cafe\u0301"),a[1]]
        self.assertEqual(sw.word_digest(a),sw.word_digest(b))
        self.assertNotEqual(sw.word_digest(a),sw.word_digest(list(reversed(a))))
        self.assertEqual(sw.language(Path("sample"),a,{}, {},False),"multilingual")
        self.assertEqual(sw.latin("don't"),"don't")

    def test_no_text_in_output(self):
        with tempfile.TemporaryDirectory() as temp:
            file=Path(temp)/"cue.json"
            sw.write_file(file,self.data)
            self.assertNotIn(b"sound0",file.read_bytes())
            self.assertEqual(sw.read(file),self.data)

    def test_alignment_regions_are_bounded(self):
        for n in (1,2,3,101):
            words=[W("test",i/6,i/6+.1,.8) for i in range(n)]
            seen=[]
            for l,r,left,right in sw.groups(words):
                self.assertTrue(0<=left<=l<r<=right<=n)
                self.assertLessEqual(right-left,24)
                seen.extend(range(l,r))
            self.assertEqual(seen,list(range(n)))

    def test_random_evidence_never_shuffles(self):
        rng=np.random.default_rng(0xA672)
        for _ in range(100):
            candidates={i:(w.s+float(rng.uniform(-.8,.8)),w.e,.9,.8,3,.9)
                        for i,w in enumerate(self.words)}
            updated,_=sw.correct(self.words,candidates,4,"english")
            self.assertTrue(all(0<=v.s<v.e<=4 and abs(v.s-w.s)<=.30001 for w,v in zip(self.words,updated)))
            self.assertTrue(all(u.e<=v.s for u,v in zip(updated,updated[1:])))


if __name__=="__main__":
    unittest.main()
