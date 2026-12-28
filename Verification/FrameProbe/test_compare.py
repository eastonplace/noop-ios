import contextlib
import io
import tempfile
import unittest
from pathlib import Path

import compare


class ResponseTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.a = Path(folder.name, "old.csv")
        self.b = Path(folder.name, "new.csv")
        for dest, revision, factor in ((self.a, compare.REFERENCE, 4), (self.b, "b"*40, 1)):
            rows = [",".join(compare.FIELDS)]
            for index, tab in enumerate(compare.TABS * 10):
                scale = 100 if index < 3 else factor
                rows.append(f"{revision},{index+1},{tab},{scale*1000000},101000000,{scale*500}")
            dest.write_text("\n".join(rows)+"\n")

    def test_first_journey_removed_and_both_metrics_preserved(self):
        self.assertEqual(compare.load(self.a, True)[1], [(4, 101, 2)]*27)
        with contextlib.redirect_stdout(io.StringIO()) as report:
            self.assertTrue(compare.compare(self.a, self.b))
        self.assertEqual(report.getvalue().count("+75.0%"), 8)

    def test_incomplete_or_unmatched_runs_rejected(self):
        text = self.b.read_text()
        for invalid in (text.replace("Today", "Trends", 1), text.replace("b"*40, compare.REFERENCE, 1),
                        text.rsplit("\n", 2)[0], text + text, text.replace(",1000000,", ",-1,")):
            self.b.write_text(invalid)
            with self.assertRaises(ValueError):
                compare.load(self.b, False)

    def test_slow_sampling_is_reported_without_cpu_percentages(self):
        self.b.write_text(self.b.read_text().replace("101000000", "160000000"))
        with contextlib.redirect_stdout(io.StringIO()) as report:
            self.assertFalse(compare.compare(self.a, self.b))
        self.assertEqual(report.getvalue().count("n/a"), 4)


if __name__ == "__main__":
    unittest.main()
