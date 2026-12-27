"""Local checks for the embedded worker restart stand."""

from io import BytesIO
from pathlib import Path
import socket
import sys
from types import SimpleNamespace
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import yggdrasil_ng_stand as stand


class RestartWindowTest(unittest.TestCase):
    def test_fixed_restart_checks_both_views_without_printing_ports(self):
        a = SimpleNamespace(stdin=BytesIO())
        b = SimpleNamespace(stdin=BytesIO())
        links = {"a": 261, "b": 2**40}
        with patch.object(stand, "receive", return_value=[b"match"]), \
                patch.object(stand, "print", create=True) as output:
            self.assertEqual(stand.check_slots(lambda: links, {}, "a", "b", a, b,
                                               timed_out=False), links)
        for src, dst, worker in (("a", "b", a), ("b", "a", b)):
            self.assertEqual(worker.stdin.getvalue(), links[src].to_bytes(8, "big")
                             + links[dst].to_bytes(8, "big") + bytes(16) + bytes([7, 0, 0]))
        self.assertEqual([call.args[0] for call in output.call_args_list],
                         ["restarted slots=match", "surviving slots=match"])

    def test_fixed_restart_rejects_reassignment_and_stale_paths(self):
        links = {"a": 1, "b": 2}
        worker = SimpleNamespace(stdin=BytesIO())
        with self.assertRaisesRegex(RuntimeError, "changed slots"):
            stand.check_slots(lambda: links, {"a": 2, "b": 1}, "a", "b",
                              worker, worker, timed_out=True)
        with patch.object(stand, "receive", return_value=[b"remote-mismatch"]):
            with self.assertRaisesRegex(RuntimeError, "disagrees"):
                stand.check_slots(lambda: links, links, "a", "b",
                                  worker, worker, timed_out=False)

    def test_handover_requires_nostr_before_building_workers(self):
        with patch.dict(stand.os.environ, XVEIL_NOSTR_STAND_PORT=""):
            for flag in ["--probe", "--long-outage"]:
                with self.subTest(flag=flag), self.assertRaisesRegex(ValueError, "nostr_stand.sh"):
                    stand.main(["--auto", "--handover", flag])

    def test_pair_requires_loopback_relay_before_starting_workers(self):
        for port in ("", "invalid", "0", "65536"):
            with self.subTest(port=port), patch.dict(
                stand.os.environ, XVEIL_NOSTR_STAND_PORT=port
            ), patch.object(stand, "build", side_effect=AssertionError("unexpected build")):
                with self.assertRaisesRegex(ValueError, "nostr_stand.sh"):
                    stand.main(["--auto"])

    def test_relay_preflight_allows_configured_pair_and_standalone_lock(self):
        for args, port in [(["--auto"], "12000"), (["--auto", "--lock"], "")]:
            with self.subTest(args=args), patch.dict(
                stand.os.environ, XVEIL_NOSTR_STAND_PORT=port
            ), patch.object(stand, "build", side_effect=RuntimeError("build reached")):
                with self.assertRaisesRegex(RuntimeError, "build reached"):
                    stand.main(args.copy())

    def test_long_outage_requires_handover(self):
        with self.assertRaisesRegex(ValueError, "requires --handover"):
            stand.main(["--auto", "--long-outage"])

    def test_move_waits_for_the_neighbour_to_release_the_old_link(self):
        previous = {"old": 1, "stable": 2}
        snapshots = iter([previous, {"stable": 2}])
        with patch.object(stand.time, "sleep") as sleep:
            stand.wait_for_slot(lambda: next(snapshots), "old", "stable", previous)
            sleep.assert_called_once()

    def test_move_rejects_lost_or_replaced_survivor_and_stuck_link(self):
        previous = {"old": 1, "stable": 2}
        for active in ({}, {"stable": 3}):
            with self.assertRaisesRegex(RuntimeError, "Surviving neighbour"):
                stand.wait_for_slot(lambda: active, "old", "stable", previous)
        with patch.object(stand.time, "monotonic", side_effect=[0, 3]):
            with self.assertRaisesRegex(RuntimeError, "retained"):
                stand.wait_for_slot(lambda: previous, "old", "stable", previous)

    def test_pending_requires_multiple_packets_and_a_live_old_stream(self):
        old, remote = socket.socketpair()
        with old, remote:
            for current in (0, 40, 41):
                with self.assertRaisesRegex(RuntimeError, "multi-packet"):
                    stand.require_pending_write(40, current, old)
            stand.require_pending_write(40, 42, old)
            remote.sendall(b"x")
            with self.assertRaisesRegex(RuntimeError, "before relaunch"):
                stand.require_pending_write(40, 42, old)
            self.assertEqual(old.recv(1), b"x")
            remote.shutdown(socket.SHUT_WR)
            with self.assertRaisesRegex(RuntimeError, "before relaunch"):
                stand.require_pending_write(40, 42, old)

    def test_slow_launch_is_visible_even_with_a_fast_dial(self):
        samples = [(1, 10.01)] + [(1, 2)] * 4
        stand.check_restarts(samples, include_launch=False)
        with self.assertRaisesRegex(RuntimeError, "from launch"):
            stand.check_restarts(samples, include_launch=True)
        stand.check_restarts([(1, 10)] * 5, include_launch=True)

    def test_later_success_does_not_hide_a_timeout_or_missing_restart(self):
        for include_launch in (True, False):
            with self.assertRaisesRegex(RuntimeError, "handshake"):
                stand.check_restarts([(73.19, 74)] + [(1, 2)] * 4,
                                     include_launch=include_launch)
            with self.assertRaisesRegex(RuntimeError, "Incomplete"):
                stand.check_restarts([(1, 2)] * 4, include_launch=include_launch)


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

    def test_abrupt_outage_can_lose_only_the_path_between_replies(self):
        def snapshot(path, age, **options):
            return stand.require_cached(path, age, 22, allow_absent=True, **options)

        self.assertEqual(snapshot(b"absent", b"22.15"), 22.15)
        self.assertEqual(snapshot(b"same", b"22.15"), 22.15)
        for path, age in ((b"absent", b"absent"), (b"absent", b"1.0"),
                          (b"changed", b"23"), (b"first", b"23")):
            with self.subTest(path=path, age=age), self.assertRaises(RuntimeError):
                snapshot(path, age)
        with self.assertRaises(RuntimeError):
            snapshot(b"absent", b"22.15", initial=True)
        with self.assertRaises(RuntimeError):
            stand.require_cached(b"absent", b"22.20", 22.15)

    def test_rejects_reset_or_invalid_age_even_when_coordinates_match(self):
        for age in (b"absent", b"0.15", b"23.11", b"nan", b"inf", b"?"):
            with self.subTest(age=age), self.assertRaises(RuntimeError):
                stand.require_cached(b"same", age, 23.12)


if __name__ == "__main__":
    unittest.main()
