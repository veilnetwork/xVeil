"""Run with python3 -B tool/test_yggdrasil_stand.py."""

import contextlib
import io
import os
import subprocess
import sys
import unittest

if __package__:
    from .yggdrasil_stand import QueueDiagnostics, trace_participant
else:
    from yggdrasil_stand import QueueDiagnostics, trace_participant


def observation(via, kind=6, dst="aaaaaaaa"):
    return (f"Shell: [INFO veil::frame_metadata] via={via} dst={dst} "
            f"family=4 type={kind} frame=1234567890abcdef")


class QueueTest(unittest.TestCase):
    def test_match_once_per_destination_and_type_in_any_log_order(self):
        stats = QueueDiagnostics()
        for line in [
            observation("writer_admitted"),
            observation("tx_registry"),
            observation("writer_admitted", dst="bbbbbbbb"),
            observation("tx_registry"),
            observation("tx_registry", 7),
            observation("outbox", 7),
        ]:
            self.assertTrue(stats.consume(line))
        result = stats.summary()
        self.assertEqual(result["4/6"], {"attempts": 2, "matched": 1})
        self.assertEqual(result["4/7"], {"attempts": 1, "matched": 0})
        self.assertEqual(result["records"], 6)

    def test_sparse_cumulative_warning_and_record_limit(self):
        stats = QueueDiagnostics()
        for count in (1, 4, 2):
            self.assertTrue(stats.consume(f"LIMIT tx_queue: {count} frames dropped"))
        self.assertEqual(stats.summary()["drops_at_least"], 4)
        stats.records = stats.RECORD_LIMIT - 1
        stats.consume("Shell: [INFO veil::frame_metadata] via=tx_registry")
        self.assertTrue(stats.summary()["limit_reached"])
        self.assertEqual(stats.summary()["invalid"], 1)

    def test_truncated_fingerprint_is_invalid(self):
        stats = QueueDiagnostics()
        stats.consume(observation("tx_registry")[:-1])
        self.assertEqual(stats.invalid, 1)
        self.assertFalse(stats.attempts)

    def test_sustained_room_reserves_metadata_budget_for_sealed_sends(self):
        stats = QueueDiagnostics(sustained=True)
        stats.consume(observation("tx_registry", 7))
        self.assertEqual(stats.summary()["4/7"]["attempts"], 1)
        self.assertNotIn("4/6", stats.summary())

    def test_child_output_and_failure(self):
        output = io.StringIO()
        command = [sys.executable, "-c",
                   f"print({observation('tx_registry')!r}); print('stage'); exit(3)"]
        with contextlib.redirect_stdout(output), self.assertRaises(subprocess.CalledProcessError) as error:
            trace_participant(command, dict(os.environ, XV_SUSTAIN_CALLS="0"), "B")
        self.assertEqual(error.exception.returncode, 3)
        self.assertIn("stage", output.getvalue())
        self.assertIn("Queue B", output.getvalue())
        self.assertNotIn("aaaaaaaa", output.getvalue())
        self.assertNotIn("1234567890abcdef", output.getvalue())

    def test_missing_metadata_fails_the_diagnostic_run(self):
        with contextlib.redirect_stdout(io.StringIO()), self.assertRaises(RuntimeError):
            trace_participant([sys.executable, "-c", "pass"], os.environ.copy(), "C")


if __name__ == "__main__":
    unittest.main()
