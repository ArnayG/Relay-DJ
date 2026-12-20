"""Offline checks for repeated calls. Fixtures contain generated syllables only."""
from pathlib import Path
import plistlib
from random import Random
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

import numpy as np

if __package__:
    from . import refrain_timing as clock, indic_timing as indic, refine_lyrics as timing, sung_words
else:
    import refrain_timing as clock
    import indic_timing as indic
    import refine_lyrics as timing
    import sung_words


class RefrainTests(unittest.TestCase):
    def test_recurring_attacks_reject_steady_beats_and_wrong_bar(self):
        starts = {i:2.+4*i for i in range(5)}
        def phrase(pattern):
            flux = np.zeros(2600)
            for t in starts.values():
                for step in pattern:
                    flux[int(t*100)+round(step*12.5)-1] = 85.
            return flux
        flux = phrase([2,6,10,13,17,22,25,29])
        self.assertEqual(clock.repeated_attacks(flux,starts,.5),starts)
        self.assertEqual(clock.repeated_attacks(phrase(range(0,32,4)),starts,.5),{})
        self.assertEqual(clock.repeated_attacks(phrase([2,4,6,10,13]),starts,.5),{})
        self.assertEqual(clock.repeated_attacks(flux,{0:2,1:6,2:10},.5),{})
        self.assertEqual(clock.repeated_attacks(flux,starts,.6),{})
        self.assertEqual(clock.repeated_attacks(np.ones(2600)*90,starts,.5),{})

    def test_restore_only_absent_vocalizations(self):
        rows = [dict(start=0,text="intro")]
        for t in (2,6,10,14):
            rows.extend([dict(start=t,text="namamana namamana"),dict(start=t+2,text="namamana mana mana")])
        rows.append(dict(start=19,text="end"))
        lines,ref = timing.reference(rows)
        self.assertEqual(clock.calls(lines,ref),[[1,3,5,7]])
        stem = timing.Activity([1.]*220,.1)
        words,output = timing.render(lines,ref,{0:0.,9:0.},{},22,stem)
        data = dict(approved=True,reason="phonetic",confidence=.65,words=words,lines=output,
                    duration=22,metrics=dict(uniqueBlocks=21,phoneticOffset=.02,phoneticMAD=.12,
                                             remainingGaps=22,onsets=0))
        item = dict(lines=rows,source="LRCLIB",confidence=.99,duration=22,resultDuration=22)
        grid = dict(grid=0,bpm=120)
        with patch.object(clock,"verified_grid",return_value=grid),patch.object(clock,"attacks"), \
                patch.object(clock,"repeated_attacks",return_value={1:2.,3:6.,5:10.,7:14.}):
            result = clock.restore_calls(Path("fx"),item,data,stem,Path("cache"))
            timing.validate(result,{"duration":22},item)
            self.assertEqual(len(result["words"]),22)
            self.assertEqual(result["words"][0],words[0])
            self.assertEqual(result["words"][-1],dict(words[-1],line=9))
            self.assertTrue(all(w["confidence"]<.75 for w in result["words"]))
            self.assertIsNone(clock.restore_calls(Path("fx"),item,result,stem,Path("cache")))
            self.assertIsNone(clock.restore_calls(Path("fx"),dict(item,resultDuration=20),data,stem,Path("cache")))

    def test_two_matching_calls_per_line(self):
        import soundfile as sf
        with TemporaryDirectory() as directory:
            root = Path(directory)
            path = root/"synth"
            path.write_bytes(b"fixture")
            (root/"stems-audio").mkdir()
            (root/"analysis-v2").mkdir()
            grid = dict(grid=0,bpm=120,frames=22*44100,stamp=f"7-{path.stat().st_mtime}")
            (root/"analysis-v2"/(timing.digest(path)+".plist")).write_bytes(plistlib.dumps(grid))
            starts = [2,6,10,14]
            rows = [dict(start=t-.05,text="ay ahah ay ahah") for t in starts]
            lines,ref = timing.reference(rows)
            wave = np.zeros((grid["frames"],2),dtype="float32")
            audio = root/"stems-audio/synth.wav"
            for t in starts:
                for offset in (0,2):
                    for begin,end in ((.02,.25),(.71,1.2)):
                        wave[round((t+offset+begin)*44100):round((t+offset+end)*44100)] = .2
            sf.write(audio,wave,44100)
            measured = clock.responses(path,root,lines,ref,22)
            self.assertEqual(len(measured),4)
            np.testing.assert_allclose(measured[0][:4],[2.02,2.71,4.02,4.71],atol=.011)
            self.assertFalse(clock.responses(path,root,lines,ref,23))
            wave[:4*44100] = 0.
            sf.write(audio,wave,44100)
            self.assertFalse(clock.responses(path,root,lines,ref,22))

    def test_pattern(self):
        call = ["ki", "ki", "ro"]
        valid = call*3 + ["pa"]*3
        self.assertTrue(clock.pattern(valid))
        self.assertFalse(clock.pattern(call*4))
        self.assertFalse(clock.pattern(valid[:-1]))
        self.assertFalse(clock.pattern(valid[:5]+["ki"]+valid[6:]))
        self.assertFalse(clock.pattern(["ki"]*12))

    def test_shared_phase(self):
        flux = np.zeros(900)
        steps = 300 + 11*np.array(clock.STEPS)
        flux[steps] = 80
        # A few weak syllables and unrelated isolated peaks must not
        # shift the remainder of this phrase by a syllable.
        flux[steps[3:6]] = 0
        flux[417:420] = 500
        found = clock.taps(flux, 3.22, .11)
        self.assertIsNotNone(found)
        np.testing.assert_allclose(found, steps*.01+.012, atol=1e-6)
        self.assertIsNone(clock.taps(flux, 6, .11))
        self.assertIsNone(clock.taps(np.zeros(900),3,.11))
        self.assertIsNone(clock.taps(np.ones(900)*99,3,.11))
        self.assertIsNone(clock.taps(np.zeros(8),.01,.11))
        self.assertIsNone(clock.taps(flux,3,.23))

    def test_consistent_clock_requires_independent_verses(self):
        rng = Random(424)
        fake = lambda: "".join(rng.choices("kgpnbtml", k=4))
        rows = [dict(start=4.*j,text=" ".join(fake() for _ in range(6))) for j in range(24)]
        lines, ref = timing.reference(rows)
        guide = [indic.Burst(w.key,w.t+.04,w.end+.04,.86) for w in ref]
        result = clock.verse_evidence(lines,ref,guide,set())
        self.assertIsNotNone(result)
        self.assertAlmostEqual(result[1]["phoneticOffset"],.04,places=3)
        self.assertIsNone(clock.verse_evidence(lines,ref,guide,set(range(len(lines)))))
        self.assertIsNone(clock.verse_evidence(lines,ref,guide[:50],set()))
        self.assertIsNone(clock.verse_evidence(lines,ref,
                          [indic.Burst(w.key,w.t+1.,w.end+1.,.86) for w in ref],set()))

    def test_no_guess_from_an_unverified_reference(self):
        with patch.object(clock, "attacks", side_effect=AssertionError("Read a protected stem")):
            self.assertIsNone(clock.fit(Path("x"),{"duration":50},{},None,None,None))
            row = dict(duration=50,resultDuration=50,source="LRCLIB",approved=True,confidence=.99)
            activity = timing.Activity([1.]*500,.1)
            self.assertIsNone(clock.fit(Path("x"),row,{"VDJ":True},activity,None,None))
            self.assertIsNone(clock.fit(Path("x"),dict(row,resultDuration=56),{},activity,None,None))

    def test_untagged_spanish_uses_multilingual_model(self):
        from types import SimpleNamespace
        def classify(text):
            seq = [SimpleNamespace(text=t) for t in text.split()]
            return sung_words.language(Path("fixture"),seq,{},{},False)
        self.assertEqual(classify("cuando ella otra también siempre desde para "*6),"multilingual")
        self.assertEqual(classify("la la la "*12), "english")
        self.assertEqual(classify("when the rain arrives "*45+" aquí cuando ella otra siempre para"),"english")


if __name__ == "__main__":
    unittest.main()
