"""Run with .build/stems/bin/python Tools/check_switch_points.py.

All fixtures are synthesized locally. Boundaries stay in the evaluator.
The detector gets only the mix, tempo, grid and optional downbeat sequence.
"""
import json
import os
import unittest

for name in ("OPENBLAS_NUM_THREADS", "OMP_NUM_THREADS", "VECLIB_MAXIMUM_THREADS"):
    os.environ[name] = "1"

import numpy as np

from switch_points import switch_points


SR = 22050


def fixture(parts, bpm=120, grid=0.143, seed=23, pickup=False):
    """Synthesize a short score using pitched pads, bass and per-beat drums."""
    rng = np.random.default_rng(seed)
    beat = 60 / bpm
    bar = 4 * beat
    boundaries = grid + np.cumsum([0] + [bars for _, bars in parts]) * bar
    audio = np.zeros(round(SR * boundaries[-1]), dtype=np.float32)
    strong = np.arange(grid, boundaries[-1] - 0.001, bar)
    t = np.arange(round(0.25 * SR)) / SR
    kick = (np.sin(2 * np.pi * (49 * t + 4.3 * (1 - np.exp(-45*t)))) *
            np.exp(-20 * t)).astype("f")
    hat = (np.sin(2 * np.pi * 7265 * t) * np.exp(-56 * t)).astype("f")
    snare = (rng.standard_normal(len(t)) * np.exp(-22 * t)).astype("f")

    def play(when, sound, level):
        start = round(SR * when)
        take = min(len(sound), len(audio) - start)
        audio[start:start+take] += level * sound[:take]

    for (section, bars), start in zip(parts, boundaries):
        heavy = section in ("chorus", "halftime", "four")
        tone = {"chord": 261.63, "answer": 392, "bridge": 330}.get(section, 220)
        length = round(SR * (bars * bar))
        u = np.arange(length) / SR
        # Continuous chord and a per-bar sustain. Chord-only changes have
        # identical levels and identical rhythm on both sides of a boundary.
        pad = np.sin(2 * np.pi * tone * u) + 0.6 * np.sin(2 * np.pi * 1.25 * tone * u)
        play(start, pad, 0.155 if heavy else 0.04 if section == "bridge" else 0.07)
        for b in range(bars * 4):
            at = start + b * beat
            if heavy:
                base = 55 if section != "chorus" else (55, 65.41, 55, 49)[b // 4 % 4]
                x = np.arange(round(SR * beat * 0.84)) / SR
                play(at, np.sin(2 * np.pi * base * x) * np.exp(-2.5*x), 0.29)
                if section != "halftime" or b % 2 == 0:
                    play(at, kick, 0.65)
                if b % 2:
                    play(at, snare, 0.16)
                play(at + 0.5 * beat, hat, 0.23)
            elif section == "intro":
                play(at, hat, 0.12)
            elif section == "bridge" and b % 4 == 0:
                play(at, snare, 0.04)
        if pickup and start > grid:
            play(start - 0.45 * beat, kick, 0.72)
    return audio, strong, boundaries[1:-1]


def check(audio, bpm, grid, downbeats):
    result = switch_points(audio, SR, bpm, grid, downbeats)
    json.dumps(result, allow_nan=False)
    last = -1
    for point in result:
        assert set(point) == {"at", "novelty", "salience", "period", "rise", "bass"}
        assert last < point["at"] < len(audio) / SR
        offset = (point["at"] - grid) * bpm / 240
        assert abs(offset - round(offset)) < 1e-7
        last = point["at"]
        for key, value in point.items():
            if key != "at":
                assert (-1 if key == "rise" else 0) <= value <= 1
    return result


class SwitchCheck(unittest.TestCase):
    def test_withheld_changes(self):
        for tempo, phase, bars in ((93, 0.137, 7), (126, 0.571, 10), (158, 0.081, 5)):
            with self.subTest(tempo=tempo):
                sections = [("intro", bars), ("chorus", 12), ("bridge", 8), ("chorus", 12), ("intro", 6)]
                audio, starts, expected = fixture(sections, tempo, phase, pickup=True)
                neural = starts + np.random.default_rng(5).normal(0, 0.018, len(starts))
                points = check(audio, tempo, phase, neural)
                found = {round(p["at"], 4): p for p in points}
                matched = [found.get(round(float(t), 4)) for t in expected]
                self.assertTrue(all(matched), (found.keys(), expected))
                self.assertLessEqual(len(points), len(expected) + 2)
                for i in (0, 2):
                    self.assertGreater(matched[i]["rise"], 0.3)
                    self.assertGreater(matched[i]["bass"], 0.5)
                    self.assertGreater(matched[i]["salience"], 0.4)
                    self.assertGreater(matched[i]["period"], 0.60)
                for i in (1, 3):
                    self.assertLess(matched[i]["rise"], -0.30)
                    self.assertLess(matched[i]["salience"], 0.4)

    def test_harmony_at_constant_volume(self):
        audio, _, expected = fixture([("chord", 7), ("answer", 8), ("chord", 8)])
        points = check(audio, 120, 0.143, [])
        self.assertEqual(len(points), 2)
        for point, at in zip(points, expected):
            self.assertAlmostEqual(point["at"], at)
            self.assertLess(abs(point["rise"]), 0.1)
            self.assertGreater(point["salience"], 0.6)

    def test_rhythm_only(self):
        audio, _, expected = fixture([("four", 6), ("halftime", 8), ("four", 6)])
        points = check(audio, 120, 0.143, [])
        self.assertEqual(len(points), 2)
        np.testing.assert_allclose([p["at"] for p in points], expected)

    def test_bridge_phase_shift(self):
        sections = [("intro", 7), ("chorus", 8), ("bridge", 6), ("chorus", 8), ("intro", 7)]
        audio, starts, expected = fixture(sections, bpm=103)
        # A missing neural passage cannot force the cue onto a different bar.
        neural = np.r_[starts[:6], starts[12:]]
        points = check(audio, 103, 0.143, neural)
        self.assertEqual(len(points), len(expected))
        np.testing.assert_allclose([p["at"] for p in points], expected)

    def test_no_fabricated_events(self):
        audio, starts, _ = fixture([("four", 24)])
        self.assertFalse(check(audio, 120, 0.143, starts))
        # A single anomalous hit on a downbeat is not a new rhythmic section.
        i = round(starts[12] * SR)
        audio[i:i+1600] += np.random.default_rng(52).normal(0, 0.8, 1600)
        self.assertFalse(check(audio, 120, 0.143, starts))
        self.assertFalse(check(np.zeros_like(audio), 120, 0.143, starts))
        self.assertFalse(check(audio[:100], 120, 0, []))
        self.assertFalse(check(audio, 0, 0, []))
        self.assertFalse(check(audio, 120, float("nan"), []))

    def test_scale_and_grid_equivalence(self):
        audio, _, _ = fixture([("intro", 8), ("chorus", 8), ("bridge", 8)])
        reference = check(audio, 120, 0.143, [])
        other = check(audio * 0.01, 120, 4.143, [])
        self.assertEqual(len(reference), len(other))
        for first, second in zip(reference, other):
            for key in first:
                self.assertAlmostEqual(first[key], second[key], delta=0.02)

    def test_stationary_noise_and_chord_vamp(self):
        noise = np.random.default_rng(0).normal(0, 0.13, SR * 90).astype("f")
        self.assertFalse(check(noise, 129.85, 0.143, []))
        loop = [("chord", 4), ("answer", 4)] * 3
        audio, _, times = fixture(loop + [("four", 12)] + loop, bpm=129.85)
        points = check(audio, 129.85, 0.143, [])
        self.assertEqual(len(points), 2)
        np.testing.assert_allclose([p["at"] for p in points], times[5:7])

    def test_downbeat_uncertainty(self):
        audio, bars, _ = fixture([("intro", 8), ("chorus", 12), ("bridge", 8)])
        good = check(audio, 120, 0.143, bars)
        weak = check(audio, 120, 0.143, bars + 1)
        self.assertEqual(len(good), 2)
        self.assertEqual(len(good), len(weak))
        for supported, uncertain in zip(good, weak):
            self.assertEqual(supported["at"], uncertain["at"])
            self.assertGreater(supported["period"], uncertain["period"])


if __name__ == "__main__":
    unittest.main()
