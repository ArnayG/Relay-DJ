"""Small isolated tests for matching a structural cue to a real attack."""
import unittest

import numpy as np

from landing import local_bars, decide, local_pulse, local_result


class MeasuredLanding(unittest.TestCase):
    def setUp(self):
        self.ticks = np.arange(0, 50, .5)
        self.bars = self.ticks[::4]

    def test_correct_early_or_late(self):
        self.assertEqual(local_bars([4.09, 7.87, 10.012], .5, self.ticks,
                                    self.bars, []), [4., 8., 10.])

    def test_disputed_and_ambiguous_slots(self):
        self.assertEqual(local_bars([4., 5., 6.18, 8.], .5, self.ticks,
                                    self.bars, self.bars), [4., None, None, 8.])

    def test_half_time(self):
        self.assertEqual(local_bars([3.91, 6.01], .5, self.ticks, self.bars[::2],
                                    self.bars + .01), [4., 6.])
        self.assertEqual(local_bars([6.], .5, self.ticks, self.bars[::2], []), [None])

    def test_no_pulse_measurement(self):
        self.assertEqual(local_bars([4.05, 6.], .5, [], self.bars, []), [4., 6.])
        self.assertEqual(local_bars([4.05, 6.], .5, [], [], []), [4.05, 6.])

    def test_beat_is_too_far_away_at_high_bpm(self):
        self.assertEqual(local_bars([4.10], .25, self.ticks, self.bars, []), [None])

    def test_prefer_first_equivalent_drop(self):
        a = dict(at=35., name="inst", release=True, impact=.78, hook=False)
        b = dict(a, at=118., impact=.83)
        self.assertEqual(decide([a,b]), (a, "drop"))
        self.assertEqual(decide([]), (None,"none"))


class LocalReturn(unittest.TestCase):
    def setUp(self):
        self.beats = np.arange(0., 60., .5)
        self.fit = dict(bpm=0., grid=0., frames=60*44100, beatDigest="a"*64,
                        beats=self.beats.tolist(), downbeats=self.beats[::4].tolist())
        self.parts = [dict(at=24.03, name="chorus")]
        self.data = {k:np.full(6000,-800,dtype=np.int16) for k in
                     ("bass","drums","mix","vocals","kick")}
        self.data.update(role=np.zeros((10,6000)), novelty=np.zeros(6000),
                         downbeat=np.zeros(6000))
        self.data["downbeat"][::200] = .8
        self.data["role"][9,2400:] = .82
        for channel in ("bass","drums","kick"):
            self.data[channel][2400:] = -180
        self.data["mix"][2400:] = -130

    def result(self):
        return local_result(self.data,self.parts,self.fit)

    def test_time_only_and_no_tempo_invention(self):
        row=self.result()
        self.assertEqual((row["kind"],row["at"],row["localBeats"]),("drop",24.,12))
        self.assertEqual((self.fit["bpm"],self.fit["grid"]),(0.,0.))
        self.assertNotIn("bpm", row)
        self.assertNotIn("grid", row)
        self.fit.update(bpm=87.,grid=.44)
        self.assertEqual(self.result(),row)

    def test_early_entry_and_six_pulses(self):
        self.parts[0]["name"]="intro"
        self.assertEqual(self.result()["kind"],"entry")
        self.parts[0]["name"]="chorus"
        self.fit["downbeats"]=self.beats[::6].tolist()
        self.data["downbeat"][:]=0
        self.data["downbeat"][::300]=.8
        self.assertEqual(self.result()["kind"],"entry")

    def test_extra_beat_missing_beat_and_gaps(self):
        self.assertIsNone(local_pulse(np.insert(self.beats,50,24.54),48))
        self.assertIsNone(local_pulse(np.delete(self.beats,50),48))
        self.assertIsNone(local_pulse(self.beats,len(self.beats)-8))
        self.fit["beats"]=self.beats[:54].tolist()
        self.assertIsNone(self.result())

    def test_independent_corroboration_required(self):
        self.data["downbeat"][2400]=0
        self.assertIsNone(self.result())
        self.data["downbeat"][:]=0
        self.data["downbeat"][2400]=.8
        self.assertIsNone(self.result())
        self.data["downbeat"][::200]=.8
        self.fit["downbeats"].remove(24.)
        self.assertIsNone(self.result())

    def test_quiet_stems_and_vocal_hook(self):
        for k in ("bass","drums","kick"):
            self.data[k][2400:]=-600
        self.assertIsNone(self.result())
        self.data["vocals"][2400:]=-150
        self.assertEqual(self.result()["kind"],"hook")
        self.data["role"][9,2400:]=.2
        self.assertIsNone(self.result())

    def test_one_hit_or_already_running_groove(self):
        self.data["bass"][2430:]=-800
        self.data["drums"][2430:]=-800
        self.assertIsNone(self.result())
        for channel in ("bass","drums","kick"):
            self.data[channel][:]=-180
        self.assertIsNone(self.result())

    def test_no_clock_receipt_or_far_boundary(self):
        self.parts[0]["at"]=24.15
        self.assertIsNone(self.result())
        self.parts[0]["at"]=24.
        self.fit.pop("beatDigest")
        self.assertIsNone(self.result())

    def drum_break(self, section=True):
        self.fit.update(bpm=120., agreement=.98, confidence=.55 if section else .9)
        self.data["bass"][:] = -750
        self.data["mix"][:2400] = -180
        self.data["drums"][:] = -340
        self.data["kick"][:] = -510
        for t in range(2400,3200,50):
            self.data["drums"][t:t+10] = -110
            self.data["kick"][t:t+10] = -130
        self.data["novelty"][2400] = .3
        if not section:
            self.parts = []
            self.data["novelty"][:] = 0

    def test_drum_return_without_a_bassline_is_an_entry_only(self):
        self.drum_break()
        cue = self.result()
        self.assertEqual((cue["kind"],cue["at"],cue["localBeats"]), ("entry",24.,12))
        self.data["novelty"][2400] = .1
        self.assertIsNone(self.result())

    def test_no_displacement_of_hook_or_release(self):
        self.drum_break()
        self.data["vocals"][2400:] = -180
        self.assertEqual(self.result()["kind"], "hook")
        self.data["bass"][2400:] = -180
        self.assertEqual(self.result()["kind"], "drop")

    def test_drum_entry_requires_level_change_and_repeated_attacks(self):
        for channel, start, end, level in (
                ("mix",0,2400,-150), ("drums",0,2400,-240), ("kick",0,2400,-270),
                ("kick",2400,3200,-120), ("kick",2410,3200,-650)):
            with self.subTest(channel=channel,level=level):
                self.drum_break()
                self.data[channel][start:end] = level
                self.assertIsNone(self.result())

    def test_drum_entry_rejects_ambiguous_grid_or_single_bar(self):
        for override in (dict(grid=.2),dict(bpm=0.),dict(agreement=.08)):
            self.drum_break()
            self.fit.update(override)
            self.assertIsNone(self.result())
            self.fit["grid"] = 0.
        self.drum_break()
        self.data["downbeat"][2800:3100] = 0
        self.assertIsNone(self.result())

    def test_no_section_requires_four_complete_bars_and_trusted_clock(self):
        self.drum_break(section=False)
        row = self.result()
        self.assertEqual((row["kind"],row["at"],row["section"]), ("entry",24.,None))
        self.fit["confidence"] = .4
        self.assertIsNone(self.result())
        self.fit["confidence"] = .9
        self.data["kick"][3150:3160] = -600  # Last hit missing.
        self.assertIsNone(self.result())
        self.data["kick"][3150:3160] = -130
        self.fit["beats"][63] += .1  # A late pulse outside the initial 12.
        self.assertIsNone(self.result())

    def test_offbeat_kicks_or_unchanged_mix_do_not_substitute_for_a_section(self):
        self.drum_break(section=False)
        self.data["kick"] = np.roll(self.data["kick"],25)
        self.assertIsNone(self.result())
        self.drum_break(section=False)
        self.data["mix"][2400:3200] = -160
        self.assertIsNone(self.result())


if __name__ == "__main__":
    unittest.main()
