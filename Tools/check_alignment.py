"""Local checks for word-timing corrections. Never print or export lyrics."""
import os
for name in ("OMP_NUM_THREADS", "OPENBLAS_NUM_THREADS", "VECLIB_MAXIMUM_THREADS"):
    os.environ[name] = "1"

import argparse
import json
from pathlib import Path
import tempfile
import time
import unicodedata
import unittest

import numpy as np
import soundfile as sf
import align_words as aw


def synthetic(path):
    rng = np.random.default_rng(913)
    sr = aw.RATE
    starts = 1 + np.cumsum(rng.uniform(.51, .85, 60))
    lengths = rng.uniform(.13, .31, len(starts))
    x = np.zeros(sr*54, dtype="float32")
    for t, length in zip(starts, lengths):
        start = round(sr*t)
        s = np.arange(round(length*sr))/sr
        gain = np.minimum(1,s/.006)*np.clip((length-s)/.012,0,1)
        x[start:start+len(s)] = gain*.31*np.sin(s*2*np.pi*rng.uniform(90,470))
    sf.write(path, np.column_stack([x,x]), sr)
    return starts, lengths, len(x)


def transcript(starts, lengths, shift=0.):
    return [dict(word="test"+str(i),start=round(t,5),end=round(t+lengths[i],5),confidence=.97)
            for i,t in enumerate(starts+shift)]


class WordTimingTests(unittest.TestCase):
    def setUp(self):
        store = aw.ROOT/"alignment"
        store.mkdir(parents=True,exist_ok=True)
        temp = tempfile.TemporaryDirectory(dir=store)
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.track = self.root/"sample.mp3"
        self.track.touch()
        for folder in ("stems-audio", "speech/vocals", "speech/words"):
            (self.root/folder).mkdir(parents=True,exist_ok=True)
        self.audio = self.root/"stems-audio/sample.mp3.wav"
        self.starts,self.lengths,self.frames = synthetic(self.audio)
        self.evidence = aw.Evidence.read(self.audio,self.frames)

    def test_known_shifts_with_jitter(self):
        rng = np.random.default_rng(512)
        for shift in (-.48,-.21,0.,.15,.28,.44):
            error = rng.normal(0,.030,len(self.starts))+shift
            rows=transcript(self.starts,self.lengths,error)
            offset=aw.estimate(rows,self.evidence,"VDJ")
            self.assertLess(abs(offset.seconds+shift),.035)
            changes=aw.correct(rows,54.,self.evidence,offset)
            adjusted={c[0]:c[3] for c in changes}
            residual=[abs(adjusted.get(i,rows[i]["start"])-t) for i,t in enumerate(self.starts)]
            self.assertLess(np.median(residual),.017)
            self.assertLess(np.percentile(residual,90),.045)
            self.assertTrue(all(.65<=c[5]<=1 for c in changes))

    def test_no_false_corrections(self):
        rows=transcript(self.starts,self.lengths)
        silence=aw.Evidence(np.zeros(5400),np.zeros(5400))
        flat=aw.Evidence(np.zeros(5400),np.ones(5400)*.8)
        for evidence in (silence,flat):
            off=aw.estimate(rows,evidence,"VOCALS",prior=.23)
            self.assertEqual(off.seconds,0)
            self.assertEqual(aw.correct(rows,54.,evidence,off),[])
        shifts=aw.estimate(rows,self.evidence,"VDJ")
        self.assertEqual(shifts.seconds,0)
        self.assertEqual(aw.correct(rows,54.,self.evidence,shifts),[])

    def test_unique_context_and_refrains(self):
        a=transcript(self.starts,self.lengths)
        b=transcript(self.starts,self.lengths,.24)
        pairs,delta=aw.anchors(a,b)
        self.assertGreater(len(pairs),40)
        self.assertAlmostEqual(delta,.24,places=4)
        for i in range(len(a)):
            a[i]["word"]=b[i]["word"]=str(i%4)
        self.assertEqual(aw.anchors(a,b),({},None))

    def test_full_mix_only_moves_with_corroboration(self):
        rows=transcript(self.starts,self.lengths,.08)
        off=aw.estimate(rows,self.evidence,"MIX",prior=-.08)
        self.assertEqual(off.seconds,0)
        self.assertEqual(aw.correct(rows,54.,self.evidence,off,require_peer=True),[])
        confirmed={i:self.starts[i] for i in range(5,21)}
        changes=aw.correct(rows,54.,self.evidence,off,confirmed,require_peer=True)
        self.assertGreater(len(changes),12)
        for c in changes:
            self.assertIn(c[0],confirmed)
            self.assertLess(abs(confirmed[c[0]]-c[3]),.06)

    def test_contact_and_confidence(self):
        rows=transcript(self.starts,self.lengths,.12)
        for x,y in zip(rows,rows[1:]):
            x["end"]=y["start"]
        rows[9]["confidence"]=.21
        changes=aw.correct(rows,54.,self.evidence,aw.Offset(-.12,.86))
        self.assertEqual(len(changes),len(rows))
        self.assertTrue(all(c[4]==n[3] for c,n in zip(changes,changes[1:])))
        self.assertTrue(all(c[2]>c[1] and c[4]>c[3] for c in changes))

    def test_imported_offsets_and_preservation(self):
        stamp=self.track.stat().st_mtime
        row=dict(version=1,path=str(self.track),frames=self.frames,sampleRate=aw.RATE,
                 modified=stamp,size=0,lyricStatus="estimated")
        self.audio.with_suffix(".json").write_text(json.dumps(row))
        vd=self.root/"speech/virtualdj.json"
        values=transcript(self.starts,self.lengths,-.27)
        vd.write_text(json.dumps({str(self.track):dict(modified=stamp,words=values,offset=2.17)}))
        vocals=self.root/"speech/vocals/sample.mp3.json"
        vocals.write_text(json.dumps(transcript(self.starts,self.lengths,.14)))
        lrc=self.track.with_suffix(".lrc")
        lrc.write_text("[00:01.11]manual")
        originals=[p.read_bytes() for p in (vd,vocals,lrc)]
        summary=aw.align_library(root=self.root,low_impact=False)
        self.assertEqual(summary["aligned"],1)
        self.assertEqual(summary["changes"],2*len(self.starts))
        target=self.root/"alignment/sample.mp3.json"
        parsed=json.loads(target.read_text())
        self.assertNotIn("test0",target.read_text())
        self.assertEqual(set(parsed["sources"]),{"VDJ","VOCALS"})
        for entry in parsed["sources"].values():
            for idx, _, _, new, _, _ in entry["changes"]:
                self.assertLess(abs(new-self.starts[idx]),.025)
        self.assertEqual([p.read_bytes() for p in (vd,vocals,lrc)],originals)
        self.assertEqual(aw.align_library(root=self.root,verify=True)["cached"],1)
        self.assertEqual(aw.align_library(root=self.root)["cached"],1)
        parsed["sources"]["VDJ"]["changes"][0][1]+=.01
        target.write_text(json.dumps(parsed))
        self.assertEqual(aw.align_library(root=self.root,verify=True)["failed"],1)
        self.assertEqual(aw.align_library(root=self.root,low_impact=False)["aligned"],1)
        os.utime(vocals,(stamp+12.,stamp+12.))
        self.assertEqual(aw.align_library(root=self.root,verify=True)["failed"],1)

    def test_mismatched_stem_frames(self):
        with self.assertRaises(ValueError):
            aw.Evidence.read(self.audio,self.frames+1)


def holdout(limit):
    """Fit only on training regions, then judge unused time regions.

    The comparison is an acoustic proxy, not a reference transcript. All
    lyric matching and local edge snapping are deliberately disabled here.
    """
    folder=aw.ROOT/"speech"
    imported=json.loads((folder/"virtualdj.json").read_text()) if (folder/"virtualdj.json").exists() else {}
    originals=list(aw.recordings(aw.ROOT))
    originals.sort(key=lambda p:unicodedata.normalize("NFC",str(p)) not in imported)
    scores={key:[] for key in ("VDJ","VOCALS","MIX")}
    for path in originals[:limit]:
        stem=aw.ROOT/"stems-audio"/(path.name+".wav")
        meta=json.loads(stem.with_suffix(".json").read_text())
        inputs=aw._transcripts(aw.ROOT,path,path.stat().st_mtime,imported,meta)
        if not inputs:
            continue
        e=aw.Evidence.read(stem,meta["frames"])
        for source,(_,rows) in inputs.items():
            if source=="MIX":
                continue    # no independent track shift is fitted to MIX
            starts,_=aw._stable_words(rows,len(e.rise))
            test=starts[(starts%1800>=1250)&(starts%1800<1750)]
            if len(test)<12:
                continue
            fit=aw.estimate(rows,e,source,train=lambda t:(t%1800>=50)&(t%1800<1150))
            def contrast(shift):
                ix=test+round(shift*aw.HZ)
                after=e.level[ix[:,None]+np.arange(1,9)].mean(axis=1)
                before=e.level[ix[:,None]-np.arange(2,10)].mean(axis=1)
                return float((after-before).mean())
            scores[source].append((len(test),fit.seconds,contrast(0),contrast(fit.seconds)))
        time.sleep(.08)
    for key,rows in scores.items():
        if not rows:
            continue
        terms=np.asarray(rows)
        n,move,a,b=terms.T
        active=np.abs(move)>.001
        print(key,"songs",len(n),"held-out starts",int(n.sum()),"fitted",int(active.sum()),
              "improved",int((b>a).sum()),"declined",int((b<a).sum()),
              "weighted contrast",round(float(np.average(a,weights=n)),4),
              "to",round(float(np.average(b,weights=n)),4))


if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--verify",action="store_true",help="Also verify all available timing caches without audio.")
    parser.add_argument("--holdout",type=int,default=0,help="Test out-of-sample onset evidence on the first N cached recordings.")
    args=parser.parse_args()
    runner=unittest.TextTestRunner(verbosity=1)
    if not runner.run(unittest.defaultTestLoader.loadTestsFromTestCase(WordTimingTests)).wasSuccessful():
        raise SystemExit(1)
    if args.verify:
        result=aw.align_library(verify=True)
        print("Timing integrity",result)
        if result["failed"]:
            raise SystemExit(1)
    if args.holdout>0:
        holdout(args.holdout)
