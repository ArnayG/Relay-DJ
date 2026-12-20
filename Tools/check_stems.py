"""Offline regression checks. Uses synthetic PCM and simulated speech output."""
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch
from contextlib import redirect_stdout
import io
import json
import os
import tempfile
import unittest

import numpy as np
import soundfile

import isolate
import prepare_stems as batch
import transcribe
from bass_map import ensure_map


def transcript(parts):
    tokens = [
        dict(id=123, text=part, p=0.93, offsets={"from": 100*i, "to": 100*(i+1)}, t_dtw=10*i)
        for i, part in enumerate(parts)
    ]
    return dict(transcription=[dict(text="synthetic line", tokens=tokens)])


class StemTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        base = Path(tmp.name).resolve()
        cache, speech = base / "stems-audio", base / "speech"
        model = Path(__file__).resolve()  # Signature for the receipt. No model is loaded.
        self.signal = np.random.default_rng(42).normal(0, 0.1, (44100*4 + 211, 2)).astype("float32")
        self.path = base / "sample.wav"
        soundfile.write(self.path, self.signal, 44100, subtype="FLOAT")
        self.args = SimpleNamespace(cpu=True, verify=False, low_impact=True)
        self.parts = [" alpha", " beta", " gamma"]
        self.commands = []

        def original(_):
            return isolate.torch.from_numpy(self.signal.T)

        def infer(command, *_):
            self.commands.append(command)
            output = Path(command[command.index("-of") + 1]).with_suffix(".json")
            output.write_text(json.dumps(transcript(self.parts)))

        self.patch(isolate, CACHE=cache, BASS_CACHE=base / "bass", original=original,
                   separate=lambda audio, cpu: audio*0.65)
        self.patch(batch, CACHE=cache, BUILD=base, ROOT=speech, original=original, CLI=model)
        self.patch(transcribe, ROOT=speech, STEMS=cache, infer=infer,
                   MODEL=model, PRECISE=model, MULTILINGUAL=model)

    def patch(self, module, **values):
        changes = patch.multiple(module, **values)
        changes.start()
        self.addCleanup(changes.stop)

    def test_gain_and_alignment(self):
        info = isolate.prepare(self.path)
        wav, _ = isolate.files(self.path)
        self.assertEqual(soundfile.info(wav).subtype, "PCM_16")
        voice, rate = soundfile.read(wav, dtype="float32")
        self.assertEqual(rate, 44100)
        np.testing.assert_allclose(voice, self.signal*0.65, atol=0.00004)
        self.assertEqual(len(info["activity"]), 41)  # Include the partial final bin.
        batch.audio_check(self.path, info)
        self.assertEqual(batch.alignment_check(self.path, info)["lagSamples"], 0)
        soundfile.write(wav, np.roll(voice, 432, axis=0), rate)
        with self.assertRaisesRegex(ValueError, "432 samples"):
            batch.alignment_check(self.path, info)

    def test_full_scale_peak(self):
        isolate.separate = lambda audio, cpu: audio*3
        isolate.prepare(self.path)
        wav, _ = isolate.files(self.path)
        self.assertEqual(soundfile.info(wav).subtype, "FLOAT")
        np.testing.assert_array_equal(soundfile.read(wav, dtype="float32")[0], self.signal*3)

    def test_bass_and_drums_are_distinct_and_aligned(self):
        # Place each impulse on the opposite side of a resampling boundary.
        boundary = 44100 * 4
        signal = isolate.torch.zeros((2, boundary + 211))
        signal[0, boundary-4] = 1
        signal[1, boundary+4] = -1
        result = isolate.bass_signal(signal).numpy()
        self.assertEqual(result.shape, (2, (signal.shape[1]+3)//4))
        self.assertEqual(np.argmax(np.abs(result[0])), boundary//4-1)
        self.assertEqual(np.argmax(np.abs(result[1])), boundary//4+1)
        self.assertGreater(result[0, boundary//4-1], 0)
        self.assertLess(result[1, boundary//4+1], 0)

    def test_combined_and_incremental_stems(self):
        runs = []

        def components(audio, cpu, vocals, bass):
            runs.append((vocals, bass))
            t = isolate.torch.arange(audio.shape[1]) / 44100
            mono = [0.33*isolate.torch.sin(2*np.pi*55*t), 0.09*isolate.torch.sin(2*np.pi*500*t)]
            parts = tuple(isolate.torch.stack([part*0.75, part*1.25]) for part in mono)
            return audio*0.65 if vocals else None, parts

        self.patch(isolate, components=components)
        first = isolate.prepare(self.path, bass=True)
        self.assertEqual(first, isolate.prepare(self.path, bass=True))
        self.assertEqual(runs, [(True, True)])
        wav, metadata = isolate.bass_files(self.path)
        info = isolate.bass_cached(self.path)
        self.assertEqual(info["sampleRate"], 11025)
        self.assertEqual(info["frames"], len(self.signal))
        batch.audio_check(self.path, info, bass=True)
        for file, level in zip(isolate.stereo_files(self.path), [0.33, 0.09]):
            full, sr = soundfile.read(file)
            self.assertEqual((full.shape, sr), (self.signal.shape, 44100))
            np.testing.assert_allclose(np.max(np.abs(full), axis=0),
                                       [0.75*level, 1.25*level], atol=0.0001)
        signal, rate = soundfile.read(wav)
        self.assertEqual((len(signal), rate), ((len(self.signal)+3)//4, 11025))
        np.testing.assert_allclose(np.max(np.abs(signal[100:-100]), axis=0), [0.33, 0.09], atol=0.001)
        ensure_map(wav, info)
        ensure_map(wav, info, verify=True)
        wav.with_suffix(".bass").write_bytes(b"truncated")
        with self.assertRaises(ValueError):
            ensure_map(wav, info, verify=True)
        older_voice = isolate.files(self.path)[0].stat().st_mtime_ns
        soundfile.write(wav, np.roll(signal, 1, axis=0), rate)
        with self.assertRaisesRegex(ValueError, "alignment"):
            batch.audio_check(self.path, info, bass=True)
        isolate.stereo_files(self.path)[0].write_bytes(b"truncated")
        self.assertIsNone(isolate.bass_cached(self.path))
        isolate.prepare(self.path, bass=True)
        self.assertEqual(runs[-1], (False, True))
        self.assertEqual(older_voice, isolate.files(self.path)[0].stat().st_mtime_ns)

    def test_source_and_cache_identity(self):
        with self.assertRaises(ValueError):
            isolate.isolate(self.path, self.path)
        info = isolate.prepare(self.path)
        duplicate = self.path.parent / "elsewhere" / self.path.name
        duplicate.parent.mkdir()
        duplicate.write_bytes(self.path.read_bytes())
        with self.assertRaises(ValueError):
            batch.paths([self.path, duplicate])
        with self.assertRaises(FileExistsError):
            isolate.cached(duplicate)
        self.assertEqual(isolate.cached(self.path), info)
        _, metadata = isolate.files(self.path)
        info["activity"][1] = float("nan")
        metadata.write_text(json.dumps(info))
        self.assertIsNone(isolate.cached(self.path))
        isolate.prepare(self.path)
        self.path.write_bytes(b"recording changed")
        self.assertIsNone(isolate.cached(self.path))

    def test_source_changed_during_scan(self):
        def replace_source(audio, cpu):
            self.path.write_bytes(b"changed")
            return audio
        isolate.separate = replace_source
        with self.assertRaisesRegex(ValueError, "changed"):
            isolate.prepare(self.path)
        self.assertFalse(any(file.exists() for file in isolate.files(self.path)))

    def test_default_scope(self):
        build = self.path.parent / ".build"
        build.mkdir()
        batch.BUILD = build
        party = self.path.parent / "Party" / "addition.wav"
        party.parent.mkdir()
        party.write_bytes(self.path.read_bytes())
        (self.path.parent / "unrelated.wav").write_bytes(self.path.read_bytes())
        (build / "hot-cues.json").write_text(json.dumps({
            str(self.path): [], str(party): [], "demo": [], str(self.path.parent): []
        }))
        self.assertEqual(set(batch.paths([])), {self.path, party})

    def test_model_and_language(self):
        spanish = self.path.with_name("Nieves - La Fuente.wav")
        self.path.rename(spanish)
        result = batch.estimate_words(spanish, isolate.prepare(spanish), self.args)
        self.assertEqual(result["language"], "es")
        self.assertEqual(isolate.cached(spanish)["lyricLanguage"], "es")
        cmd = self.commands[-1]
        self.assertEqual(cmd[cmd.index("-dtw") + 1], "small")
        self.assertEqual(cmd[cmd.index("-l") + 1], "es")
        self.assertEqual(cmd[cmd.index("-t") + 1], "2")
        self.assertIn("-ng", cmd)

    def test_transcript_receipt_and_recovery(self):
        result = batch.estimate_words(self.path, isolate.prepare(self.path), self.args)
        self.assertEqual((result["words"], result["lyrics"]), (3, "estimated"))
        self.parts = []
        # Removing all simulated words must have no effect on a resumed pass.
        self.assertEqual(batch.estimate_words(self.path, isolate.cached(self.path), self.args), result)
        self.args.verify = True
        self.assertEqual(batch.estimate_words(self.path, isolate.cached(self.path), self.args), result)
        self.assertEqual(len(self.commands), 1)
        words = transcribe.ROOT / "vocals" / (self.path.name + ".json")
        changed = words.stat().st_mtime_ns + 1_000_000_000
        os.utime(words, ns=(changed, changed))
        with self.assertRaisesRegex(ValueError, "receipt"):
            batch.estimate_words(self.path, isolate.cached(self.path), self.args)
        self.args.verify = False
        keep = batch.estimate_words(self.path, isolate.cached(self.path), self.args)
        self.assertEqual((keep["words"], keep["lyrics"]), (3, "retained"))

    def test_batch_alignment_and_read_only_audit(self):
        isolate.prepare(self.path)
        args = SimpleNamespace(tracks=[self.path], cpu=True, low_impact=False,
                               limit=None, bass=False, lyrics=True, alignment=False, verify=False)
        with redirect_stdout(io.StringIO()):
            self.assertEqual(batch.run(args), 0)
            timing = batch.BUILD / "alignment" / (self.path.name + ".json")
            self.assertEqual(json.loads(timing.read_text())["sources"]["VOCALS"]["count"], 3)
            args.verify = True
            self.assertEqual(batch.run(args), 0)
            timing.write_text("{}")
            self.assertEqual(batch.run(args), 1)
            self.assertEqual(timing.read_text(), "{}")

    def test_protect_existing_vocabulary(self):
        dest = transcribe.ROOT / "vocals" / (self.path.name + ".json")
        dest.parent.mkdir(parents=True)
        previous = transcribe.words(transcript([" token" + str(i) for i in range(10)]), 4, align=True)
        dest.write_text(json.dumps(previous))
        result = batch.estimate_words(self.path, isolate.prepare(self.path), self.args)
        self.assertEqual(result["lyrics"], "retained")
        self.assertEqual(json.loads(dest.read_text()), previous)

    def test_silence_and_failed_recognition(self):
        isolate.separate = lambda audio, cpu: audio*0
        info = isolate.prepare(self.path)
        result = batch.estimate_words(self.path, info, self.args)
        self.assertEqual(result["lyrics"], "no sustained vocal")
        self.assertEqual(isolate.cached(self.path)["wordCount"], 0)
        self.assertEqual(batch.alignment_check(self.path, info)["alignment"], "duration only")
        self.parts = [" ah"] * 30
        isolate.separate = lambda audio, cpu: audio
        info = isolate.extract(self.path, True)
        result = batch.estimate_words(self.path, info, self.args)
        self.assertEqual(result["lyrics"], "no reliable words")
        self.assertEqual(isolate.cached(self.path)["wordCount"], 0)

    def test_multilingual_subwords_and_silent_passages(self):
        self.assertEqual(transcribe.language_for(Path("Nin\u0303o Virtual - Sonido Lagunero.mp3")), "es")
        encoded = "곡".encode()
        parts = [" " + encoded[:1].decode(errors="surrogateescape"),
                 encoded[1:].decode(errors="surrogateescape"), " music", " now"]
        words = transcribe.words(transcript(parts), duration=2, align=True)
        self.assertEqual([item["word"] for item in words], ["곡", "music", "now"])
        self.assertTrue(all(a["end"] <= b["start"] for a, b in zip(words, words[1:])))
        self.assertEqual(transcribe.voiced_words(words, dict(activity=[0]*20, hop=0.1)), [])
        self.assertEqual(transcribe.voiced_words(words, dict(activity=[0.5]*20, hop=0.1)), words)


if __name__ == "__main__":
    unittest.main()
