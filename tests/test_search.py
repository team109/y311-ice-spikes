"""Offline checks for range partitioning and verifier input formats."""

import unittest
from pathlib import Path

from search import intervals
from verify.verify import columns


class RangeTests(unittest.TestCase):
    def test_partition_across_zero(self):
        self.assertEqual(intervals(-4, 8, 3), [(-4, 3), (-1, 3), (2, 2)])

    def test_signed_endpoints(self):
        for seed in (-(2**63), 2**63 - 1):
            self.assertEqual(intervals(seed, 1, 1), [(seed, 1)])

    def test_invalid_ranges(self):
        for args in [(0, 0, 1), (0, 1, 2), (2**63 - 1, 2, 1), (0, 3, 0)]:
            with self.subTest(args=args), self.assertRaises(ValueError):
                intervals(*args)


class ColumnTests(unittest.TestCase):
    def test_known_column(self):
        example = Path(__file__).resolve().parents[1] / "examples" / "y311.csv"
        with example.open(encoding="utf-8") as data:
            self.assertEqual(columns(data), [["3143662758199079 14144250 -15338345\n"]])

    def test_scanner_markers_and_unsigned_seed(self):
        rows = ["# done 10", "18446744073709551615 2 3 259 52", "-1,4,5"]
        self.assertEqual(columns(rows), [["-1 2 3\n", "-1 4 5\n"]])

    def test_hit_file_has_height_before_z(self):
        rows = ["seed,x,packed_ice_y,z", "1,2,310,-4"]
        self.assertEqual(columns(rows), [["1 2 -4\n"]])

    def test_invalid_coordinates(self):
        with self.assertRaises(SystemExit):
            columns(["1 30000000 0"])
