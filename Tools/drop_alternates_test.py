"""Run with .build/form/bin/python -B Tools/drop_alternates_test.py. No library needed."""
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import drop_alternates as audit
import numpy as np


class Grid(unittest.TestCase):
    def setUp(self):
        self.fit = dict(frames=120*44100,grid=0.,bpm=120.,agreement=.98,confidence=.95,
                        beats=np.arange(0.,120.,.5),downbeats=np.arange(0.,120.,2.))
        self.downbeat = np.zeros(12000)
        self.downbeat[::200] = .8
        self.parts = [dict(name="inst",at=t) for t in (22.,64.,110.)]

    def options(self):
        return audit.candidates(self.fit,self.parts,self.downbeat,20.,.5)

    def test_distinct_later_drop_with_room_to_play(self):
        self.assertEqual(self.options(),[dict(at=64.,gridErrorMS=0,maxBeatErrorMS=0,jointBars=5)])

    def test_clock_phase_against_two_models(self):
        self.fit["grid"] = .2
        self.assertFalse(self.options())
        self.fit["grid"] = 0.
        self.downbeat[6400] = 0
        self.assertFalse(self.options())

    def test_missing_late_beat_and_free_time(self):
        self.fit["beats"][143] += .08  # Beat 15 after the proposed cue.
        self.assertFalse(self.options())
        self.fit["beats"][143] -= .08
        self.fit["bpm"] = 0.
        self.assertFalse(self.options())


class Evidence(unittest.TestCase):
    def setUp(self):
        self.data = {k:np.full(8000,-650,dtype=np.int16) for k in audit.CHANNELS}
        # Two equally loud sections in unrelated registers. One is a vocal
        # hook with an almost silent drum stem, the other a kick return.
        for t in (1000,4000):
            self.data["mix"][t:t+800] = -110
            self.data["bass"][t:t+800] = -180
            self.data["vocals"][t:t+800] = -140
        for i in range(4000,4800,50):
            self.data["kick"][i:i+10] = -130
            self.data["drums"][i:i+10] = -110

    def rows(self):
        return audit.read_levels(self.data,.5,[10.,40.])

    def test_sustained_return_keeps_an_equal_loudness_hook_distinct(self):
        old,new = self.rows()
        self.assertTrue(audit.release(new))
        self.assertEqual(audit.reasons(old,new),["drums"])

    def test_one_hit_and_continuous_sub_bass_do_not_qualify(self):
        self.data["kick"][4010:] = -700
        self.assertFalse(audit.release(self.rows()[1]))
        self.data["kick"][4000:] = -120
        self.assertFalse(audit.release(self.rows()[1]))

    def test_louder_vocals_alone_are_not_a_stronger_drop(self):
        old,new = self.rows()
        old["body"] = new["body"].copy()
        new["body"][audit.M] += 6
        new["body"][audit.V] += 6
        self.assertEqual(audit.reasons(old,new),[])
        new["body"][[audit.D,audit.B,audit.R]] += 3.
        self.assertEqual(audit.reasons(old,new),["stronger"])

    def test_vocal_pickup_in_third_bar_blocks_instrumental_label(self):
        self.data["vocals"][4000:4800] = -700
        old,new = self.rows()
        self.assertIn("instrumental",audit.reasons(old,new))
        new["bars"][2,audit.V] = -200/10
        self.assertNotIn("instrumental",audit.reasons(old,new))

    def test_stereo_disagreement_blocks_proposal(self):
        old,new = self.rows()
        mark = dict(kind="hook",at=10.)
        fit = dict(bpm=120.,frames=80*44100)
        meta = dict(parts=[])
        data = dict(self.data,downbeat=[])
        with patch.object(audit,"prepared",return_value=(mark,fit,meta,data)), \
                patch.object(audit,"candidates",return_value=[dict(at=40.)]), \
                patch.object(audit,"stereo",side_effect=[new,new]):
            stats = audit.Counter()
            self.assertIsNone(audit.inspect(Path("example"),{},stats))
            self.assertEqual(stats["rejectedStereo"],1)


class Output(unittest.TestCase):
    def test_reject_unrelated_and_link_destinations(self):
        with tempfile.TemporaryDirectory() as root:
            dest = Path(root)/"report.json"
            report = json.dumps(dict(purpose=audit.PURPOSE)).encode()
            audit.atomic_report(dest,report)
            self.assertEqual(dest.stat().st_mode & 0o777,0o600)
            linked = Path(root)/"link.json"
            linked.symlink_to(dest)
            with self.assertRaises(ValueError):
                audit.atomic_report(linked,report)
            dest.write_bytes(b'{"other":42}')
            with self.assertRaises(ValueError):
                audit.atomic_report(dest,report)
            self.assertEqual(dest.read_bytes(),b'{"other":42}')

    def test_interrupted_write_keeps_prior_and_cleans_temp(self):
        with tempfile.TemporaryDirectory() as root:
            dest = Path(root)/"report.json"
            report = json.dumps(dict(purpose=audit.PURPOSE)).encode()
            audit.atomic_report(dest,report)
            with patch.object(audit.os,"replace",side_effect=OSError), self.assertRaises(OSError):
                audit.atomic_report(dest,b'{}')
            self.assertEqual(dest.read_bytes(),report)
            self.assertEqual(list(Path(root).iterdir()),[dest])


if __name__=="__main__":
    unittest.main()
