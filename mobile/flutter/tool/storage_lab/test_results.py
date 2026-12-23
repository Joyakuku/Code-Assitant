"""Host-side validation of the Lab's machine-readable samples."""
import unittest

from run import EXPECTED, parse, strategy_counts


class MetricsTest(unittest.TestCase):
    def setUp(self):
        self.lines = [f"metric {name} 15 29 {list(range(30, 0, -1))}" for name in sorted(EXPECTED)]

    def test_recomputes_nearest_rank_without_reordering_samples(self):
        self.assertEqual(parse(self.lines)["append"], list(range(30, 0, -1)))

    def test_variable_write_counts(self):
        lines = []
        for name, n in strategy_counts().items():
            samples = list(range(1, n + 1))
            lines.append(f"metric {name} {(n + 1) // 2} {(n * 95 + 99) // 100} {samples}")
        data = parse(lines, strategies=True)
        self.assertEqual(sum(map(len, data.values())), 998)
        with self.assertRaises(ValueError):
            parse(lines[:-1], strategies=True)

    def test_rejects_incomplete_or_inconsistent_measurements(self):
        for lines in [
            self.lines[:-1],
            self.lines + self.lines[:1],
            [self.lines[0].replace("append", "other")] + self.lines[1:],
            [self.lines[0].replace("15 29", "15 28")] + self.lines[1:],
            [self.lines[0].replace("30, ", "")] + self.lines[1:],
            [self.lines[0].replace("30, ", "-1, ")] + self.lines[1:],
        ]:
            with self.subTest(keys=len(lines)), self.assertRaises(ValueError):
                parse(lines)


if __name__ == "__main__":
    unittest.main()
