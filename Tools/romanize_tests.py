"""Run offline with .build/stems/bin/python Tools/romanize_tests.py."""
from __future__ import annotations
import contextlib
import hashlib
import io
import json
import os
from pathlib import Path
import platform
import shutil
import subprocess
import tempfile
import unittest
from unittest.mock import patch

if __package__:
    from . import romanize as r
else:
    import romanize as r

p = r.phon


def apply(text, table=None):
    result = ""
    at = 0
    for start, end, key in p.runs(text):
        value = p.convert(key, table or {})[0]
        result += text[at:start] + (value or key)
        at = end
    return result+text[at:]


class Spellings(unittest.TestCase):
    def test_schwas_and_clusters(self):
        # Independent words, including medial schwa loss and explicit vowels.
        self.assertEqual(apply("नमस्ते, किताब, आदमी, भारत, अपना, सपना, गीत"),
                         "namaste, kitaab, aadmi, bhaarat, apna, sapna, geet")
        self.assertEqual(apply("दिल्ली, फ़िल्म, बादल, इंसान, खुशी, खेलना"),
                         "dilli, film, baadal, insaan, khushi, khelna")
        self.assertEqual(apply("फ़िल्म"), apply("फ़िल्म"))

    def test_gurmukhi_addak_nasal_and_aspirates(self):
        self.assertEqual(apply("ਪੱਤਾ, ਲੱਭੋ, ਪੰਜਾਬੀ, ਸ਼ਹਿਰ, ਸੰਗੀਤ, ਦਿੱਲੀ"),
                         "patta, labbho, punjabi, shahir, sangeet, dilli")
        self.assertEqual(apply("ख, भ, झ, ਧ, ਥ"), "kha, bha, jha, dha, tha")

    def test_mixed(self):
        self.assertEqual(apply("A+हिन्दी—ਪੰਜਾਬੀ 🎚️ Tamil: தமிழ்; اردو"),
                         "A+hindi—punjabi 🎚️ Tamil: tamil; urdu")
        self.assertEqual(apply("दिलਪੰਜਾਬੀ"), "dilpunjabi")
        text = "CAFÉ / DJ 2.0, dj's + São ● C'est l’e\u0301te\u0301 🕺🏽✨"
        self.assertEqual(apply(text).encode("utf-8"), text.encode("utf-8"))
        self.assertEqual(apply("क्\u200dलब"), "klab")

    def test_urdu_spellings_and_dictionary(self):
        self.assertEqual(apply("کتاب / دنیا / شکریہ"), "kitaab / duniya / shukriya")
        with tempfile.TemporaryDirectory() as name:
            src = Path(name)/"dictionary.tsv"
            src.write_text("گھر\tghar\t3\nگھر\tghr\t1\nباغ\tbaagh\t3\n", encoding="utf-8")
            dictionary = p.lexicon([src], {"گھر"})
            self.assertEqual(set(dictionary), {"گھر"})
            self.assertEqual(apply("گھر", dictionary), "ghar")

    def test_urdu_vowels_keep_written_consonants(self):
        with tempfile.TemporaryDirectory() as name:
            src = Path(name)/"examples.tsv"
            src.write_text("بات\tbaat\t3\nبات\tunrelated\t99\n", encoding="utf-8")
            restored = r.urdu.restore(src, {"باد", "123"})
            self.assertEqual(restored, {"باد":"baad"})
            self.assertEqual(p.convert("باد", {}, restored), ("baad", "vowels"))
            self.assertEqual(p.convert("باد", {"باد":{"bad":2}}, restored), ("bad", "lexicon"))
            src.write_text("بن\tbn\t3\nبن\tban\t2\nبھ\tbh\t3\nبھ\tbah\t2\n", encoding="utf-8")
            self.assertEqual(r.urdu.restore(src, {"بن", "بھ"}), {"بن":"ban"})

    def test_unknown_script_passes_through_when_unavailable(self):
        with patch.object(p, "uroman", return_value=None):
            self.assertEqual(apply("世界 한국어"), "世界 한국어")
            self.assertEqual(apply("पंजाब!"), "punjab!")

    def test_installed_universal_romanizer(self):
        if not p.uroman():
            self.skipTest("Optional uroman not installed")
        self.assertEqual(apply("Привет / 한국어"), "Privet / hangugeo")
        self.assertTrue(apply("កៜ").isascii())
        self.assertEqual(p.convert("كَتَبَ", {}, {"کتب":"kutub"}), ("kataba", "vocalized"))


class LocalTable(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.path = self.root/"recording.wav"
        self.path.touch()
        self.cache = self.root/r.CACHE
        self.source = self.path.with_suffix(".lrc")
        (self.root/"hot-cues.json").write_text(json.dumps({str(self.path):{}}))
        self.source.write_text("[00:01.00] किताब, ਸੁਖ\n[00:04] DJ!\n", encoding="utf-8")

    def test_incremental_private_and_read_only(self):
        before = self.source.read_bytes()
        self.assertEqual(r.prepare(self.root, verify=True)["unprepared"], 2)
        self.assertFalse(self.cache.exists())
        with contextlib.redirect_stdout(io.StringIO()) as output:
            first = r.prepare(self.root)
        self.assertFalse(output.getvalue())
        self.assertEqual(first["prepared"], 2)
        self.assertEqual(self.cache.stat().st_mode & 0o777, 0o600)
        clock = self.cache.stat().st_mtime_ns
        with patch.object(p, "convert", side_effect=AssertionError("no repeat conversion")):
            second = r.prepare(self.root)
        self.assertEqual(second["reused"], 2)
        self.assertEqual(self.cache.stat().st_mtime_ns, clock)
        self.assertEqual(self.source.read_bytes(), before)
        self.source.write_text("[00:04] किताब, नमस्ते\n", encoding="utf-8")
        self.assertEqual(r.prepare(self.root, verify=True)["unprepared"], 1)
        self.assertEqual(self.cache.stat().st_mtime_ns, clock)
        self.assertEqual(r.prepare(self.root)["reused"], 1)
        self.assertEqual(json.loads(self.cache.read_text())["forms"], {"किताब":"kitaab","नमस्ते":"namaste"})

    def test_selected_track_keeps_other_readings_and_obeys_live_pause(self):
        r.prepare(self.root)
        other = self.root/"second.wav"
        other.touch()
        other.with_suffix(".lrc").write_text("[00:02] नमस्ते\n", encoding="utf-8")
        with patch.object(r.quality,"recordings",side_effect=AssertionError("unexpected full scan")):
            summary = r.prepare(self.root, tracks=[other,other])
        self.assertEqual(summary["recordings"],1)
        self.assertEqual(summary["prepared"],1)
        self.assertEqual(set(json.loads(self.cache.read_text())["forms"]),{"किताब","ਸੁਖ","नमस्ते"})
        marker = self.root/"on-air"
        marker.touch()
        with patch.object(r.time,"sleep",side_effect=lambda _: marker.unlink()) as pause:
            r.prepare(self.root, tracks=[other])
        pause.assert_called_once()
        (self.root/"phonetics").mkdir(exist_ok=True)
        (self.root/"phonetics/.pause").touch()
        with self.assertRaises(InterruptedError):
            r.prepare(self.root, tracks=[other])

    def test_corruption_and_algorithm_change(self):
        r.prepare(self.root)
        row = json.loads(self.cache.read_text())
        row["forms"]["किताब"] = "wrong"
        self.cache.write_text(json.dumps(row))
        self.assertEqual(r.prepare(self.root, verify=True)["unprepared"], 2)
        self.assertEqual(r.prepare(self.root)["reused"], 0)
        with patch.object(r,"model_id",return_value="new-model"):
            self.assertEqual(r.prepare(self.root)["reused"], 0)
        self.assertEqual(json.loads(self.cache.read_text())["forms"]["किताब"], "kitaab")

    def test_dictionary_installer_bounds_and_digest(self):
        payload = b"demo\treading\t2\n"
        start, end = 512, 512+len(payload)-1
        part = (start, len(payload), hashlib.sha256(payload).hexdigest())
        def response(data, status=206):
            file = io.BytesIO(data)
            file.status = status
            file.headers = {"Content-Range": f"bytes {start}-{end}/2008340480"}
            return file
        with patch.dict(r.lex.PARTS, {"demo":part}):
            dest = r.lex.filename(self.root, "demo")
            for invalid in [response(payload, status=200), response(payload[:-1]+b"x")]:
                with patch.object(r.lex.urllib.request, "urlopen", return_value=invalid):
                    with self.assertRaises(ValueError):
                        r.lex.install(self.root,"demo")
                self.assertFalse(dest.exists())
            with patch.object(r.lex.urllib.request, "urlopen", return_value=response(payload)) as get:
                r.lex.install(self.root,"demo")
                r.lex.install(self.root,"demo")
                self.assertEqual(get.call_count, 1)
                request = get.call_args.args[0]
                self.assertEqual(request.full_url, r.lex.URL)
                self.assertEqual(request.get_header("Range"),f"bytes={start}-{end}")
                self.assertEqual(dest.read_bytes(),payload)

    def test_speech_import_and_refinements(self):
        speech = self.root/"speech"
        item = {"words":[{"word":"नमस्ते"}],"modified":self.path.stat().st_mtime}
        for folder, value in (("words","दिल"),("vocals","ਪੰਜਾਬ")):
            (speech/folder).mkdir(parents=True)
            src = speech/folder/(self.path.name+".json")
            src.write_text(json.dumps([{"word":value}]))
        (speech/"virtualdj.json").write_text(json.dumps({str(self.path):item}))
        folder = self.root/"refined-lyrics"
        folder.mkdir()
        dest = folder/(r.quality.digest(self.path)+".json")
        dest.write_text(json.dumps({"approved":True,"words":[{"word":"اردو"}]}))
        self.assertEqual(r.prepare(self.root)["prepared"], 6)
        old = self.path.stat().st_mtime-100
        os.utime(speech/"words"/(self.path.name+".json"), (old,old))
        dest.write_text(json.dumps({"approved":False,"words":[{"word":"اردو"}]}))
        self.assertEqual(r.prepare(self.root)["prepared"], 4)

    @unittest.skipUnless(platform.system()=="Darwin" and shutil.which("swiftc"), "macOS Swift bridge")
    def test_native_display_preserves_index_and_time(self):
        # Build only the data bridge. No app, render window or audio device.
        self.source.write_text("[00:00] किताब ਪੰਜਾਬੀ دنیا\n", encoding="utf-8")
        r.prepare(self.root)
        swift = self.root/"main.swift"
        swift.write_text(r"""
import Foundation
let root = URL(fileURLWithPath: CommandLine.arguments[1])
let reader = RomanLyrics(root: root)
let phrase = "café—किताब, ਪੰਜਾਬੀ! دنیا 🎤"
let source = [Word(word: phrase, start: 3.23, end: 3.76, confidence: 0.71, line: 6),
              Word(word: "DJ", start: 3.8, end: 4.1, confidence: 1)]
let display = reader.display(source)
precondition(source.count == display.count && source[0].word == phrase)
precondition(display[0].word == "café—kitaab, punjabi! duniya 🎤" && display[1].word == "DJ")
for (a,b) in zip(source,display) {
    precondition(a.line == b.line && a.confidence.bitPattern == b.confidence.bitPattern &&
                 a.start.bitPattern == b.start.bitPattern && a.end.bitPattern == b.end.bitPattern)
}
let notes = root.appendingPathComponent("readings.json")
let bytes = Data(#"[{"original":["एक"],"reading":["ek"]},{"original":["एक","दो"],"reading":["a","b"]},{"original":["दो"],"reading":[]},{"original":["एक"],"reading":["a b"]}]"#.utf8)
try bytes.write(to:notes)
let rules = RomanLyrics.corrections(notes,size:bytes.count)
precondition(rules.count == 2)
let pair = [Word(word:"एक",start:1,end:1.4,confidence:0.91,line:0),Word(word:"दो",start:1.5,end:1.9,confidence:0.88,line:0)]
let revised=reader.display(pair,using:rules)
precondition(revised.map(\.word)==["a","b"] && reader.display(pair)[0].word != "a")
precondition(pair[0].word=="एक" && revised[1].start==pair[1].start && revised[1].confidence==pair[1].confidence)
let after = Word(word:"दो",start:6,end:7,confidence:1,line:1)
precondition(reader.display([pair[0],after],using:rules)[0].word=="ek")
let path = root.appendingPathComponent("roman-lyrics.json")
try Data("{}".utf8).write(to:path, options:.atomic)
let empty = RomanLyrics(root:root)
precondition(empty.stamp != reader.stamp && empty.text("दिल") == "dil")
""", encoding="utf-8")
        native = Path(__file__).resolve().parents[1]/"Native"
        exe = self.root/"bridge"
        subprocess.run(["swiftc","-j","1","-module-cache-path",str(r.ROOT/"roman-test-cache"),
                        native/"LyricSources.swift", native/"RomanLyrics.swift", swift, "-o", exe],
                       check=True)
        subprocess.run([exe,self.root], check=True)


if __name__ == "__main__":
    unittest.main()
