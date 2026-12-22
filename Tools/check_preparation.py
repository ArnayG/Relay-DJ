"""Check local library selection without installing models or starting any workers."""
from contextlib import redirect_stdout
from io import StringIO
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import prepare_library as prep


class PreparationTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name).resolve()
        self.first = self.root / "Album 1" / "Introducción.wav"
        self.other = self.root / "Album 2" / "INTRODUCCIO\u0301N.WAV"
        self.clean = self.root / "Live Set.CAF"
        for path in (self.first, self.other, self.clean):
            path.parent.mkdir(exist_ok=True)
            path.touch()
        self.output = StringIO()

    def run_batch(self, paths, stage_result=0):
        with patch.object(prep, "BUILD", self.root), \
                patch.object(prep, "STATUS", self.root / "stage.json"), \
                patch.dict(prep.os.environ, RELAY_LEAD_WORKER=str(self.clean)), \
                patch.object(prep, "run_stage", return_value=stage_result) as worker, \
                redirect_stdout(self.output):
            status = prep.run(paths)
        return status, [call.args for call in worker.call_args_list]

    def test_duplicate_names_skip_both_and_prepare_caf_in_every_stage(self):
        status, stages = self.run_batch([self.first, self.clean, self.other])
        self.assertEqual(status, 1)
        self.assertIn("--measure-leads", [flag for stage in stages for flag in stage[3]])
        self.assertTrue(all(stage[4] == [self.clean] for stage in stages))
        for path in (self.first, self.other):
            self.assertIn(path.name, self.output.getvalue())

    def test_empty_selection_never_expands_to_the_full_library(self):
        for paths in ([], [self.first, self.other], [self.root / "gone.wav"]):
            self.assertEqual(self.run_batch(paths), (1, []))

    def test_repeated_argument_and_same_source_do_not_block(self):
        alias = self.root / self.first.name
        alias.symlink_to(self.first)
        status, stages = self.run_batch([self.first, self.first, alias])
        self.assertEqual(status, 0)
        self.assertTrue(stages)
        self.assertTrue(all(stage[4] == [self.first] for stage in stages))

    def test_busy_or_stopped_worker_still_takes_priority(self):
        for result in (2, 130):
            status, stages = self.run_batch([self.first, self.other, self.clean], result)
            self.assertEqual(status, result)
            self.assertEqual(len(stages), 1)


if __name__ == "__main__":
    unittest.main()
