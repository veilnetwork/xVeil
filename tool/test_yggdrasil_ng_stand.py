"""Local checks for the embedded worker restart stand."""

from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
import yggdrasil_ng_stand as stand


class CachedRestartTest(unittest.TestCase):
    def test_requires_path_and_old_session_on_the_survivor(self):
        first = stand.require_cached(b"first", b"0.10", 0, initial=True)
        before = stand.require_cached(b"same", b"22.15", first + 22)
        attached = stand.require_cached(b"same", b"23.15", before)
        self.assertEqual(stand.require_cached(b"same", b"23.31", attached), 23.31)
        for path in (b"first", b"changed", b"absent"):
            with self.subTest(path=path), self.assertRaises(RuntimeError):
                stand.require_cached(path, b"25.20", attached)
        with self.assertRaises(RuntimeError):
            stand.require_cached(b"same", b"0.12", 0, initial=True)

    def test_rejects_reset_or_invalid_age_even_when_coordinates_match(self):
        for age in (b"absent", b"0.15", b"23.11", b"nan", b"inf", b"?"):
            with self.subTest(age=age), self.assertRaises(RuntimeError):
                stand.require_cached(b"same", age, 23.12)


if __name__ == "__main__":
    unittest.main()
