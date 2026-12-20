"""Synthetic pulse and metadata tests. No tracker, recording or decoder is used."""
from contextlib import redirect_stdout
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, patch
import io
import json
import plistlib
import sys
import tempfile
import unittest

import numpy as np

import phrase_analysis as phrases


def pulses(bpm, start=0.16, count=480):
    # Quantization on the tracker clock can alternate between two intervals.
    perfect = start + np.arange(count) * (60 / bpm)
    return np.rint(50 * perfect) / 50


class GridTests(unittest.TestCase):
    def test_native_timing_preserved_with_new_bar_origin(self):
        for offset in range(4):
            beats = pulses(128)
            row = phrases.fit_grid(beats, beats[offset::4], 226, 128, 0.151)
            self.assertEqual(row["bpm"], 128)
            self.assertAlmostEqual(row["grid"], 0.151 + offset * (60/128))
            self.assertEqual(row["agreement"], 1.0)
            self.assertGreater(row["confidence"], 0.95)

    def test_offbeat_and_fractional_drift(self):
        for actual, native in [(113, 113), (132, 132.2), (124.82, 125)]:
            beats = pulses(actual)
            row = phrases.fit_grid(beats, beats[::4], beats[-1]+1, native, 0.16+30/native)
            self.assertAlmostEqual(row["bpm"], actual, delta=0.012)
            self.assertAlmostEqual(row["grid"], 0.16, delta=0.02)
            self.assertGreater(row["agreement"], 0.98)

    def test_jitter_and_missing_pulses_across_tempo_range(self):
        rng = np.random.default_rng(8)
        for bpm in (61, 75.5, 87.5, 95.85, 110, 122.2, 128, 144.4, 160, 175.6, 195, 219):
            for offset in range(4):
                with self.subTest(bpm=bpm, offset=offset):
                    period = 60/bpm
                    anchor = (0.75 + 0.46*offset)*period % period
                    truth = anchor + offset*period
                    ideal = anchor + np.arange(380)*period
                    ticks = np.rint((ideal + rng.normal(0, 0.006, len(ideal)))*50) / 50
                    beats = ticks[rng.random(len(ticks)) > 0.05]
                    down = ticks[offset::4][rng.random(len(ticks[offset::4])) > 0.05]
                    wrong = (anchor + period/2) % period
                    row = phrases.fit_grid(beats, down, ideal[-1]+0.5, bpm, wrong)
                    error = phrases._wrap(row["grid"] - truth, 4*period)
                    self.assertLess(abs(error), 0.026)
                    self.assertAlmostEqual(row["bpm"], bpm, delta=0.015)
                    self.assertGreater(row["confidence"], 0.70)
                    fallback = 60 if bpm > 100 else 120
                    partial = phrases.fit_grid(ticks[:70], down[:16], ideal[-1], fallback, 0.1)
                    self.assertEqual((partial["bpm"], partial["grid"]), (fallback, 0.1))

    def test_numeric_alias_requires_real_four_beat_bars(self):
        for actual, native in [(84, 168), (168, 84)]:
            beats = pulses(actual)
            row = phrases.fit_grid(beats, beats[::4], beats[-1]+1, native, 0.16)
            self.assertAlmostEqual(row["bpm"], actual, delta=0.01)
            self.assertGreater(row["confidence"], 0.9)
            # Same beat pulses but ambiguous or missing bar evidence.
            for down in [beats[::2], [], beats[:32:4]]:
                uncertain = phrases.fit_grid(beats, down, beats[-1]+1, native, 0.16)
                self.assertEqual(uncertain["bpm"], native)

    def test_uncertain_intro_dropout_and_extras(self):
        beats = pulses(126)
        noisy = np.sort(np.r_[pulses(157, count=65), np.delete(beats[60:], np.arange(0, 420, 17)),
                              beats[80::45] + 0.21])
        down = np.sort(np.r_[noisy[:60:4], beats[61::4]])
        row = phrases.fit_grid(noisy, down, beats[-1]+1, 126, 0.16)
        self.assertEqual(row["bpm"], 126)
        self.assertAlmostEqual(row["grid"], 0.16+60/126, delta=0.02)
        self.assertGreater(row["confidence"], 0.65)
        self.assertLess(row["agreement"], 0.95)

    def test_short_intro_alone_cannot_override_native(self):
        beats = pulses(173, count=90)
        row = phrases.fit_grid(beats, beats[::4], 241, 115, 0.39)
        self.assertEqual((row["bpm"], row["grid"], row["confidence"]), (115, 0.39, 0))

    def test_conflicting_bar_phases_keep_native(self):
        beats = pulses(120)
        down = np.r_[beats[:240:4], beats[242::4]]
        row = phrases.fit_grid(beats, down, 241, 120, 11.16)
        self.assertAlmostEqual(row["grid"], 1.16)
        self.assertEqual(row["confidence"], 0)
        self.assertEqual(row["agreement"], 1)

    def test_unknown_tempo_requires_near_unanimous_support(self):
        beats = pulses(128)
        strong = phrases.fit_grid(beats, beats[3::4], 226, 0, 0)
        self.assertAlmostEqual(strong["bpm"], 128, delta=0.01)
        self.assertAlmostEqual(strong["grid"], 0.16+3*60/128, delta=0.015)
        moving = np.cumsum(60 / np.linspace(90, 130, 480))
        for values in [moving, beats[:48], []]:
            result = phrases.fit_grid(values, values[::4], 270, 0, 0)
            self.assertEqual(result, dict(bpm=0, grid=0, agreement=0, confidence=0))

    def test_covered_bars_recover_missing_clock_with_noisy_upbeats(self):
        truth = pulses(132)
        ticks = truth.copy()
        ticks[1::12] += .06
        row = phrases.fit_grid(ticks, truth[::4], truth[-1]+.33, 0, 0)
        self.assertAlmostEqual(row["bpm"], 132, delta=.01)
        self.assertAlmostEqual(row["grid"], .16, delta=.015)
        self.assertLess(row["agreement"], .95)
        self.assertGreater(row["agreement"], .90)
        self.assertGreater(row["confidence"], .85)

    def test_half_time_sections_share_one_quarter_note_grid(self):
        for bpm in (112,136,154):
            with self.subTest(bpm=bpm):
                ideal = pulses(bpm,count=576)
                slots = np.arange(len(ideal))
                fast = ((160<=slots)&(slots<184)) | ((448<=slots)&(slots<472))
                heard = ideal[(slots%2==0)|fast]
                bars = ideal[(slots%8==0)|(fast&(slots%4==0))]
                duration = ideal[-1]+.18
                fitted = phrases.fit_grid(heard,bars,duration,0,0)
                self.assertAlmostEqual(fitted["bpm"],bpm,delta=.01)
                self.assertAlmostEqual(fitted["grid"],.16,delta=.015)
                self.assertGreater(fitted["agreement"],.99)
                self.assertGreater(fitted["confidence"],.68)
                # Respect a known native tempo and its legitimate half-time reading.
                existing = phrases.fit_grid(heard,bars,duration,bpm/2,.16)
                self.assertEqual(existing["bpm"],bpm/2)

    def test_extra_upbeats_require_complete_matching_downbeats(self):
        ideal = pulses(136,count=576)
        slots = np.arange(len(ideal))
        fast = ((160<=slots)&(slots<184)) | ((448<=slots)&(slots<472))
        heard = ideal[(slots%2==0)|fast]
        for bars in (ideal[::8],ideal[1::8],ideal[(slots%8==0)|((slots<64)&(slots%4==0))]):
            with self.subTest(n=len(bars)):
                fit = phrases.fit_grid(heard,bars,ideal[-1]+.1,0,0)
                self.assertNotAlmostEqual(fit["bpm"],136,delta=.01)
        shifted = ideal.copy()
        shifted[fast&(slots%2==1)] += .11
        moved = phrases.fit_grid(shifted[(slots%2==0)|fast],
                                 ideal[(slots%8==0)|(fast&(slots%4==0))],ideal[-1]+.1,0,0)
        self.assertNotAlmostEqual(moved["bpm"],136,delta=.01)

    def test_extra_downbeat_every_five_bars(self):
        for actual, native in ((90, 0), (92, 164.8)):
            with self.subTest(actual=actual):
                ticks = pulses(actual)
                bars = np.sort(np.r_[ticks[::4], ticks[2::20]])
                row = phrases.fit_grid(ticks, bars, ticks[-1]+.33, native, .10)
                self.assertAlmostEqual(row["bpm"], actual, delta=.01)
                self.assertAlmostEqual(row["grid"], .16, delta=.015)
                self.assertEqual(row["agreement"], 1)
                # The extra bar detections must still lower reported confidence.
                self.assertTrue(.75 < row["confidence"] < .85)

    def test_pickups_repair_wrong_subdivision_but_not_ambiguous_octaves(self):
        for actual, native, expected in ((130, 97.5, 130), (130, 65, 65), (65, 130, 130)):
            with self.subTest(actual=actual, native=native):
                truth = pulses(actual)
                ticks = truth.copy()
                ticks[1::12] += .06 if actual > 100 else .08
                ticks = np.sort(np.r_[ticks, truth[240:270]+.20])
                row = phrases.fit_grid(ticks, truth[::4], truth[-1]+.33, native, .10)
                self.assertAlmostEqual(row["bpm"], expected, delta=.01)
                if expected == actual:
                    self.assertGreater(row["agreement"], .85)
                    self.assertAlmostEqual(row["grid"], .16, delta=.015)

    def test_partial_bar_consensus_cannot_create_a_grid(self):
        truth = pulses(132)
        ticks = truth.copy()
        ticks[1::12] += .06
        for label, beats, down in (
            ("missing section", np.delete(ticks, np.s_[160:196]),
             np.delete(truth[::4], np.s_[40:49])),
            ("downbeats miss first pulses", ticks, truth[1::4]),
            ("short recording", ticks[:80], truth[:80:4]),
        ):
            with self.subTest(label=label):
                row = phrases.fit_grid(beats, down, beats[-1]+.33, 0, 0)
                self.assertEqual((row["bpm"], row["confidence"]), (0, 0))


class CacheTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.file = self.root / "fixture"
        self.file.write_bytes(b"metadata placeholder")
        stat = self.file.stat()
        key = phrases._key(self.file)
        self.neural = self.root / "beat-analysis" / (key + ".json")
        self.native = self.root / "analysis-v1" / (key + ".plist")
        self.target = self.root / "phrases" / (key + ".json")
        self.neural.parent.mkdir()
        self.native.parent.mkdir()
        beats = pulses(120).tolist()
        self.input = dict(version=1, modified=stat.st_mtime, size=stat.st_size,
                          frames=241*44100, weights="a"*64, beats=beats, downbeats=beats[::4])
        self.base = dict(stamp=f"{stat.st_size}-{stat.st_mtime}", frames=self.input["frames"],
                         bpm=120.0, grid=0.16)
        self.save()
        self.wait = Mock(return_value=True)
        def switches(_file, row):
            return [dict(at=row["grid"] + 4*240/row["bpm"], novelty=0.84,
                         salience=0.8, period=0.6, rise=-0.7, bass=0.85)]
        self.decode = Mock(side_effect=switches)
        for context in (patch.object(phrases, "BUILD", self.root),
                        patch.object(phrases, "_switches", self.decode),
                        patch.dict(sys.modules, {"prepare_stems": SimpleNamespace(wait_for_booth=self.wait)})):
            context.start()
            self.addCleanup(context.stop)

    def save(self):
        self.neural.write_text(json.dumps(self.input))
        self.native.write_bytes(plistlib.dumps(self.base, fmt=plistlib.FMT_BINARY))

    def analyze(self, verify=False):
        with redirect_stdout(io.StringIO()):
            return phrases.analyze_tracks([self.file], verify)

    def test_uses_wait_then_reuses_unchanged_inputs(self):
        self.assertEqual(self.analyze()["generated"], 1)
        self.wait.assert_called_once_with(self.root / "beat-analysis")
        old = self.target.read_bytes()
        self.assertEqual(self.analyze(True)["cached"], 1)
        self.assertEqual(self.analyze()["cached"], 1)
        self.assertEqual(self.target.read_bytes(), old)
        self.decode.assert_called_once()
        self.wait.return_value = False
        self.assertTrue(self.analyze()["paused"])
        self.decode.assert_called_once()

    def test_native_and_neural_input_must_both_match(self):
        self.assertEqual(self.analyze()["generated"], 1)
        for values, key, new in [(self.base, "grid", 0.15), (self.base, "bpm", 120.01),
                                 (self.input, "downbeats", self.input["beats"][2::4]),
                                 (self.input, "weights", "b"*64)]:
            previous = self.target.read_bytes()
            values[key] = new
            self.save()
            self.assertEqual(self.analyze(True)["failures"], [self.file.name])
            self.assertEqual(previous, self.target.read_bytes())
            self.assertEqual(self.analyze()["generated"], 1)

    def test_bad_inputs_never_reach_the_decoder(self):
        for values, key, bad in [(self.base, "stamp", "3-100"), (self.base, "frames", 3),
                                 (self.input, "beats", [0.2, 0.1]), (self.input, "beats", [float("nan")]),
                                 (self.input, "downbeats", [260]), (self.input, "size", 900)]:
            old = values[key]
            values[key] = bad
            self.save()
            self.assertEqual(self.analyze()["failures"], [self.file.name])
            values[key] = old
        self.decode.assert_not_called()
        self.assertFalse(self.target.exists())

    def test_corrupt_points_are_rejected_without_writing(self):
        self.assertEqual(self.analyze()["generated"], 1)
        row = json.loads(self.target.read_text())
        row["points"][0]["at"] += 0.25
        row["pointsDigest"] = phrases._point_digest(row["points"])
        self.target.write_text(json.dumps(row))
        old = self.target.read_bytes()
        self.assertEqual(self.analyze(True)["failures"], [self.file.name])
        self.assertEqual(old, self.target.read_bytes())
        self.decode.assert_called_once()
        self.assertEqual(self.analyze()["generated"], 1)

    def test_changed_grid_during_analysis_cannot_replace_a_valid_cache(self):
        self.assertEqual(self.analyze()["generated"], 1)
        old = self.target.read_bytes()
        self.base["grid"] = 0.15
        self.save()

        def change_inputs(*_):
            self.base["grid"] = 0.17
            self.save()
            return []
        self.decode.side_effect = change_inputs
        self.assertEqual(self.analyze()["failures"], [self.file.name])
        self.assertEqual(old, self.target.read_bytes())

    def test_moving_tempo_keeps_raw_beats_without_fixed_switches(self):
        self.base["bpm"] = 0
        self.input["beats"] = np.cumsum(60/np.linspace(90, 130, 370)).tolist()
        self.input["downbeats"] = self.input["beats"][::4]
        self.save()
        self.assertEqual(self.analyze()["generated"], 1)
        row = json.loads(self.target.read_text())
        self.assertEqual(row["beats"], self.input["beats"])
        self.assertEqual(row["points"], [])
        self.decode.assert_not_called()


if __name__ == "__main__":
    unittest.main()
