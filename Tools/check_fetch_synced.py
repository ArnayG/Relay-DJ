#!/usr/bin/env python3
"""Offline discovery tests. Synthetic timing fixtures only, no network or music required."""
import email.message
import contextlib
import hashlib
import io
import json
from pathlib import Path
from types import SimpleNamespace
import plistlib
import tempfile
import unittest
from unittest import mock
import urllib.error

import fetch_synced as sync


def fixture():
    rows = []
    words = []
    parts = []
    for i in range(8):
        marks = []
        for j in range(5):
            t = 5 * i + 1 + j / 2
            token = "key%d" % (5 * i + j)
            words.append({"word": token, "start": t + 10, "end": t + 10.3})
            marks.append({"text": token, "start_ms": int(t*1000)})
        rows.append("[00:%02d.00]" % (5*i+1) + " ".join(w["text"] for w in marks))
        parts.append({"words": marks, "end_ms": int((5*i+4)*1000)})
    return "\n".join(rows), words, parts


class FakeResponse(io.BytesIO):
    status = 200

    def __init__(self, obj, mime="application/json"):
        super().__init__(json.dumps(obj).encode())
        self.headers = email.message.Message()
        self.headers["Content-Type"] = mime


class DiscoveryTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name)
        self.source = root / "private-label.mp3"
        self.source.write_bytes(b"private placeholder")
        self.key = sync.digest(str(self.source))
        build = root / ".build"
        cache = build / "synced-lyrics"
        state = cache / "state"
        state.mkdir(parents=True)
        patch = mock.patch.multiple(sync, BUILD=build, CACHE=cache, STATE=state,
                                    ROOT=root, MANIFEST=state / "releases.json")
        patch.start()
        self.addCleanup(patch.stop)
        self.lrc, self.words, self.parts = fixture()
        st = self.source.stat()
        self.record = {"artist": "Example Act", "title": "Test Release",
                       "localLabel": self.source.name, "size": st.st_size, "modified": st.st_mtime}
        analysis = {"stamp": f"{st.st_size}-{st.st_mtime}", "frames": 40*44100}
        (build / "analysis-v1").mkdir()
        (build / "analysis-v1" / (self.key+".plist")).write_bytes(plistlib.dumps(analysis))
        self.summary = {"id": 765, "artistName": "Example Act", "trackName": "Test Release",
                        "hasSyncedLyrics": True, "instrumental": False, "duration": 40}
        self.result = dict(self.summary, syncedLyrics=self.lrc)
        self.target = cache / (self.key + ".json")
        self.client = sync.Client()
        self.client.opener = mock.Mock()
        delay = mock.patch.object(sync.time, "sleep")
        self.wait = delay.start()
        self.addCleanup(delay.stop)

    def run_one(self, retry=False):
        return sync.process(self.client, self.key, self.source, self.record, retry)

    def test_verified_arrival_is_counted_before_stems_and_rechecked_after_file_changes(self):
        source = str(self.source)
        sync.save(sync.BUILD/"record-pool.json", {source: {"pick": "abc", "artist": "PRIVATE"}})
        sync.save(sync.BUILD/"permitted-selections.json", [{"id": "abc"}])
        self.assertEqual(sync.verified_arrivals(), {})
        st = self.source.stat()
        sync.save(sync.BUILD/"decoded-music.json", {source: [st.st_size, st.st_mtime_ns]})
        self.assertEqual(sync.verified_arrivals(), {self.key: self.source})
        self.assertEqual(sync.arrival_status(self.source, self.key, None, {}), "not_allowlisted")
        self.assertEqual(sync.arrival_status(self.source, self.key, self.record, {}), "awaiting_vocal")
        self.source.write_bytes(b"replacement")
        self.assertEqual(sync.verified_arrivals(), {})
        self.client.opener.open.assert_not_called()

    def test_arrival_checks_exact_separation_and_preserves_local_text(self):
        directory = sync.BUILD/"stems-audio"
        directory.mkdir()
        path = directory/(self.source.name + ".json")
        stem = dict(self.record, version=1, frames=40*44100, sampleRate=44100, path=str(self.source))
        ready = lambda: sync.arrival_status(self.source, self.key, self.record, {})
        sync.save(path, stem)
        self.assertEqual(ready(), "awaiting_vocal")
        with path.with_suffix(".wav").open("wb") as audio:
            audio.truncate(stem["frames"]*4+44)
        self.assertIsNone(ready())
        sync.save(path, dict(stem, path="wrong recording"))
        self.assertEqual(ready(), "awaiting_vocal")
        sync.save(path, stem)
        self.source.with_suffix(".lrc").write_text(self.lrc)
        self.assertEqual(ready(), "local_lyrics")
        self.client.opener.open.assert_not_called()

    def test_arrival_run_keeps_pending_entries_and_full_report(self):
        args = SimpleNamespace(offline=False, arrivals=True, align=False, fill_words=False, retry_rejected=False)
        sync.save(sync.MANIFEST, {self.key: self.record})
        sync.save(sync.STATE/"report.json", {"sentinel": True})
        with mock.patch.object(sync, "verified_arrivals", return_value={self.key: self.source}), \
                mock.patch.object(sync, "Client", return_value=self.client), contextlib.redirect_stdout(io.StringIO()):
            sync.run(args)
            self.client.opener.open.assert_not_called()
            checked = sync.read(sync.STATE/"arrival-report.json")
            self.assertEqual(checked["summary"], {"awaiting_vocal": 1})
            self.assertNotIn(self.source.name, json.dumps(checked))
            with mock.patch.object(sync, "arrival_status", return_value=None):
                self.client.opener.open.side_effect = [FakeResponse([self.summary]), FakeResponse(self.result)]
                sync.run(args)
            self.assertEqual(sync.read(sync.STATE/"arrival-report.json")["summary"], {"approved": 1})
            self.assertEqual(sync.read(sync.STATE/"report.json"), {"sentinel": True})

    def test_private_stale_or_malformed_files_never_trigger_a_request(self):
        for item in (None, {}, dict(self.record, title="/somewhere/file.mp3"),
                     dict(self.record, modified=0), dict(self.record, artist="")):
            got = sync.process(self.client, self.key, self.source, item)
            self.assertEqual(got["status"], "not_allowlisted")
        self.client.opener.open.assert_not_called()

    def test_exact_verified_soundtrack_suffix_only(self):
        song = dict(self.summary, trackName='Test Release (From "Cinema")')
        self.assertFalse(sync.counterpart(self.record, song))
        sync.save(sync.BUILD/"record-pool.json", {str(self.source): {"pick": "p"}})
        sync.save(sync.BUILD/"permitted-selections.json", [{"id": "p",
            "url": "https://music.apple.com/us/album/test-release-from-cinema/1?i=2"}])
        records = sync.soundtrack_credits({self.key: self.record}, {self.key: self.source})
        record = records[self.key]
        self.assertTrue(sync.counterpart(record, song))
        self.assertTrue(sync.counterpart(record, self.summary))
        for name in ('Test Release (From "Other")', 'Test Release (Remix)',
                     'Test Release (Live) (From "Cinema")', 'Test Release From Cinema'):
            self.assertFalse(sync.counterpart(record, dict(song, trackName=name)))
        self.assertFalse(sync.counterpart(record, dict(song, artistName="Another Band")))
        self.client.opener.open.assert_not_called()

    def test_whitelist_fields_only_and_private_cache(self):
        sidecar = self.source.with_suffix(".lrc")
        sidecar.write_bytes(b"unchanged")
        self.client.opener.open.side_effect = [FakeResponse([self.summary]), FakeResponse(self.result)]
        self.assertEqual(self.run_one()["status"], "approved")
        self.assertTrue(self.run_one()["cached"])
        calls = self.client.opener.open.call_args_list
        self.assertEqual(len(calls), 2)
        first, second = [c.args[0] for c in calls]
        self.assertEqual(first.full_url, sync.API+"v2/search?artist_name=Example+Act&track_name=Test+Release")
        self.assertEqual(second.full_url, sync.API+"get/765")
        self.assertTrue(all(q.get_method()=="GET" and not q.data for q in (first,second)))
        self.assertEqual(sidecar.read_bytes(), b"unchanged")
        self.assertEqual(self.target.stat().st_mode & 0o777, 0o600)
        self.assertTrue(sync.read(self.target)["requiresAlignment"])
        self.assertNotIn("syncedLyrics", self.run_one())
        self.assertNotIn(self.source.name, self.target.read_text())

    def test_skip_missing_timing_and_unapproved_edits(self):
        bad = [dict(self.summary, **change) for change in (
            {"artistName":"Similar Example Act"}, {"trackName":"Test Release (Live)"},
            {"trackName":"Test Release - Remix"}, {"hasSyncedLyrics":False},
            {"instrumental":True}, {"duration":55}, {"duration":None}, {"id":True})]
        self.assertFalse(sync.matches(self.record,bad,40))
        self.assertTrue(sync.counterpart(self.record,dict(self.summary,trackName="Test Release (feat. Guest)")))
        self.assertFalse(sync.lines_for("[01:04]fragment",40))
        self.assertFalse(sync.lines_for(self.lrc + "\n[06:00]invalid",40))
        self.assertAlmostEqual(sync.lines_for("[offset:+120]\n"+self.lrc,40)[0]["start"],.88)

    def test_live_session_search_does_not_fall_back_to_studio_lyrics(self):
        self.record.update(title="Test Release Live at Example Hall", video=True)
        live = dict(self.summary, id=901, trackName="Test Release — Live @ Example Hall")
        self.client.opener.open.side_effect = [FakeResponse([]),FakeResponse([self.summary,live]),
                                              FakeResponse(dict(live,syncedLyrics=self.lrc))]
        self.assertEqual(self.run_one(retry=True)["id"],901)
        self.assertEqual(self.client.opener.open.call_args.args[0].full_url, sync.API+"get/901")

    def test_offline_snapshot_and_no_match_never_make_a_request(self):
        self.client.offline = True
        self.assertEqual(self.run_one()["status"],"offline_pending")
        self.client.opener.open.assert_not_called()
        self.assertFalse(self.target.exists())

    def test_long_video_requires_matching_local_phrases(self):
        record = dict(self.record, video=True)
        def approve():
            return sync.approve(record, self.source, self.key, 60, self.result)
        self.assertEqual(approve()[1],"unconfirmed_cut")
        source = sync.BUILD / "speech" / "vocals"
        source.mkdir(parents=True)
        sync.save(source / (self.source.name+".json"), self.words)
        candidate, status = approve()
        self.assertEqual(status, "approved")
        self.assertEqual(candidate["duration"], 60)
        self.assertEqual(candidate["resultDuration"], 40)
        self.assertEqual(candidate["lines"][0]["start"], 1)
        self.assertEqual(candidate["evidence"]["anchors"], 40)

    def test_word_onsets_and_inferred_ends(self):
        item = {"resultDuration":40, "lines":sync.lines_for(self.lrc, 40)}
        sync.attach_times(item, self.parts)
        self.assertEqual(len(item["words"]),40)
        self.assertEqual(item["inferredWordEnds"],40)
        self.assertEqual(item["words"][0]["end"],1.5)
        self.assertEqual(item["words"][4]["end"],4)
        bad = {"resultDuration":40,"lines":item["lines"]}
        sync.attach_times(bad, [{"words":[{"text":"unknown","start_ms":200}]}])
        self.assertNotIn("words", bad)

    def test_metadata_mismatch_after_lookup(self):
        self.client.opener.open.side_effect = [
            FakeResponse([self.summary]),FakeResponse(dict(self.result,artistName="Another Act"))]
        self.assertEqual(self.run_one()["status"], "wrong_version")
        self.assertFalse(self.target.exists())
        self.assertTrue(self.run_one()["cached"])
        self.assertEqual(self.client.requests, 2)

    def test_retry_after_and_non_json_rejection(self):
        limited = urllib.error.HTTPError(sync.API, 429, "", {"Retry-After":"20"}, io.BytesIO())
        self.client.opener.open.side_effect = [limited, FakeResponse([]), FakeResponse([], "text/html")]
        self.assertEqual(self.client.get("v2/search"), [])
        self.assertGreaterEqual(self.wait.call_args.args[0],20)
        with self.assertRaises(sync.FetchError):
            self.client.get("v2/search")

    def test_alternate_only_for_rejected_source_digest(self):
        alternate = dict(self.summary,id=766,duration=41,hasWordSync=False)
        self.client.opener.open.side_effect = [
            FakeResponse([self.summary, alternate]), FakeResponse(self.result),
            FakeResponse(dict(self.result,id=766,duration=41,syncedLyrics="[offset:50]\n"+self.lrc))]
        self.assertEqual(self.run_one()["id"],765)
        self.assertEqual(self.run_one(retry=True)["id"],765)
        verified = sync.BUILD / "refined-lyrics" / self.target.name
        verified.parent.mkdir()
        feedback = {"source":"LRCLIB","key":self.key,"approved":False,"id":765,"sourceSHA256":"stale"}
        sync.save(verified,feedback)
        self.assertEqual(self.run_one(retry=True)["id"],765)
        feedback["sourceSHA256"] = hashlib.sha256(self.target.read_bytes()).hexdigest()
        sync.save(verified,feedback)
        with mock.patch.object(sync, "fits_recording", return_value=True) as fit:
            self.assertEqual(self.run_one(retry=True)["id"],766)
            fit.assert_called_once()
        self.assertEqual(sync.read(self.target)["supersedes"],765)

    def test_alternate_failing_local_alignment_does_not_replace_current_cues(self):
        alternate = dict(self.summary,id=766,duration=41,hasWordSync=False)
        self.client.opener.open.side_effect = [
            FakeResponse([self.summary, alternate]), FakeResponse(self.result),
            FakeResponse(dict(self.result,id=766,duration=41,syncedLyrics="[offset:50]\n"+self.lrc))]
        self.run_one()
        before = self.target.read_bytes()
        verified = sync.BUILD / "refined-lyrics" / self.target.name
        verified.parent.mkdir()
        sync.save(verified, {"source":"LRCLIB","key":self.key,"approved":False,"id":765,
                             "sourceSHA256":hashlib.sha256(before).hexdigest()})
        with mock.patch.object(sync, "fits_recording", return_value=False):
            verdict = self.run_one(retry=True)
        self.assertEqual(verdict["considered"][0]["result"], "failed_local_alignment")
        self.assertEqual(self.target.read_bytes(),before)
        self.assertEqual(self.run_one(retry=True)["id"],765)
        self.assertEqual(self.client.requests,3)

    def test_word_refresh_checks_id_and_retains_original_line_cues(self):
        self.client.opener.open.side_effect = [
            FakeResponse([dict(self.summary,hasWordSync=True)]),
            FakeResponse(dict(self.result,hasWordSync=True)),
            FakeResponse(dict(self.result,hasWordSync=True,syncedLyrics=self.lrc+"\n")),
            FakeResponse(dict(self.result,hasWordSync=True))]
        self.run_one()
        initial = sync.read(self.target)
        with mock.patch.object(sync, "add_words",
                               side_effect=lambda item, _: sync.attach_times(item, self.parts)):
            self.assertFalse(sync.process(self.client,self.key,self.source,self.record,enrich=True)["words"])
            self.assertEqual(sync.read(self.target),initial)
            self.assertEqual(sync.process(self.client,self.key,self.source,self.record,enrich=True)["words"],40)
        self.assertEqual(sync.read(self.target)["lines"],initial["lines"])
        self.assertEqual(sync.read(self.target)["id"],initial["id"])


if __name__ == "__main__":
    unittest.main()
