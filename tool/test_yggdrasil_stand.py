"""Run with python3 -B tool/test_yggdrasil_stand.py."""

import contextlib
import io
import os
import subprocess
import sys
import tempfile
from pathlib import Path
import unittest
from unittest.mock import patch

if __package__:
    from .yggdrasil_stand import QueueDiagnostics, sustained_calls, system_room_relay, three_participants, trace_participant, webrtc_room
else:
    from yggdrasil_stand import QueueDiagnostics, sustained_calls, system_room_relay, three_participants, trace_participant, webrtc_room


def observation(via, kind=6, dst="aaaaaaaa"):
    return (f"Shell: [INFO veil::frame_metadata] via={via} dst={dst} "
            f"family=4 type={kind} frame=1234567890abcdef")


class SustainedTest(unittest.TestCase):
    def test_regular_relay_requires_explicit_system_webrtc_room(self):
        for args in ([], ["--triangle-video"], ["--webrtc"], ["--triangle", "--webrtc"]):
            with self.assertRaisesRegex(SystemExit, "return-relay"):
                system_room_relay([*args, "--return-relay"])
        args = ["--triangle-video", "--webrtc", "--room-backlog", "--room-outage"]
        self.assertFalse(system_room_relay(args))
        trial = [*args, "--return-relay"]
        self.assertTrue(system_room_relay(trial))
        self.assertEqual(trial, args)

    @patch.dict(os.environ, {"XV_WEBRTC_ROOM": "1"})
    def test_soak_enables_long_room_only_for_explicit_native_runs(self):
        args = ["--three", "--soak", "--room-outage"]
        sustained_calls(args, True)
        self.assertEqual(args, ["--three", "--room-outage"])
        self.assertEqual(os.environ["XV_ROOM_SOAK"], "1")
        self.assertEqual(os.environ["XV_SUSTAIN_CALLS"], "1")
        sustained_calls(["--sustain"], True)
        self.assertNotIn("XV_ROOM_SOAK", os.environ)
        os.environ.pop("XV_WEBRTC_ROOM")
        with self.assertRaises(SystemExit):
            sustained_calls(["--codecs", "--soak"], True)

    @patch.dict(os.environ, {"XV_WEBRTC_ROOM": "1"})
    def test_native_room_keeps_outage_and_enables_sustained_timeout(self):
        args = ["--triangle-video", "--sustain", "--room-outage"]
        sustained_calls(args, True)
        self.assertEqual(args, ["--triangle-video", "--room-outage"])
        self.assertEqual(os.environ["XV_SUSTAIN_CALLS"], "1")

    @patch.dict(os.environ, {"XV_WEBRTC_ROOM": "1", "XV_SUSTAIN_CALLS": "1"})
    def test_inherited_flags_do_not_enable_media(self):
        args = ["--triangle-video", "--sustain"]
        webrtc_room(args, {"--triangle-video"})
        with self.assertRaises(SystemExit):
            sustained_calls(args, True)
        self.assertNotIn("XV_WEBRTC_ROOM", os.environ)
        self.assertNotIn("XV_SUSTAIN_CALLS", os.environ)

    @patch.dict(os.environ, {})
    def test_offline_posts_require_deliberate_webrtc_outage(self):
        for args in (["--webrtc"], ["--room-outage"]):
            with self.assertRaisesRegex(SystemExit, "room-backlog"):
                webrtc_room([*args, "--room-backlog"], set())
        os.environ["XV_ROOM_BACKLOG"] = "1"
        webrtc_room([], set())
        self.assertNotIn("XV_ROOM_BACKLOG", os.environ)

    @patch.dict(os.environ, {})
    def test_pause_and_repair_require_packet_fixtures(self):
        for flag, key in (("--room-idle", "XV_ROOM_IDLE"), ("--room-repair", "XV_ROOM_REPAIR")):
            for required in ({"--triangle-video"}, {"--auto", "--three"}):
                for args in ([], [*required, "--webrtc"], [*required, "--codecs"],
                             [*required, "--sustain"], [*required, "--room-outage"]):
                    with self.assertRaisesRegex(SystemExit, flag):
                        webrtc_room([*args, flag], required)
                args = [*required, flag]
                webrtc_room(args, required)
                self.assertEqual(args, list(required))
                self.assertEqual(os.environ[key], "1")
                webrtc_room([], required)
                self.assertNotIn(key, os.environ)

    @patch.dict(os.environ, {})
    def test_native_and_fixture_codecs_are_exclusive(self):
        with self.assertRaises(SystemExit):
            webrtc_room(["--three", "--auto", "--webrtc", "--codecs", "--sustain"],
                        {"--three", "--auto"})


class QueueTest(unittest.TestCase):
    def test_only_shared_room_receipts_count_under_the_local_phase(self):
        stats = QueueDiagnostics(False)
        stats.consume("Shell: Packet room phase leaving")
        for code in (10, 14, 18, 180):
            self.assertFalse(stats.consume(f"Shell: xVeil[call-ack]: decision={code}\n"))
        stats.consume("Shell: WebRTC phase draining")
        stats.consume("Shell: xVeil[call-ack]: decision=18")
        stats.consume("Shell: xVeil[call-ack]: decision=18")
        self.assertEqual(stats.summary()["shared_room_receipts"], {"leaving": 1, "draining": 2})

    def test_credit_fallback_reports_only_the_actual_route_transition(self):
        stats = QueueDiagnostics()
        prefix = "Shell: [INFO veil::credit_fallback] "
        for outcome in ("relay=Accepted retry=None", "relay=Missing retry=None",
                        "relay=Missing retry=Some(Accepted)", "relay=Missing retry=Some(TimedOut)"):
            self.assertTrue(stats.consume(prefix + outcome + "\n"))
        result = stats.summary()
        self.assertEqual(result["credit_fallbacks"], {
            "relay_Accepted_retry_none": 1, "relay_Missing_retry_none": 1,
            "relay_Missing_retry_Accepted": 1, "relay_Missing_retry_TimedOut": 1,
        })
        self.assertEqual(result["direct_outcomes"], {})
        self.assertEqual(stats.invalid, 0)
        for bad in ("relay=Accepted retry=Some(Accepted)", "relay=Rejected retry=Some(Missing)",
                    "relay=Missing retry=Some(Unknown)", "relay=Missing retry=None extra"):
            self.assertTrue(stats.consume(prefix + bad))
        self.assertEqual(stats.invalid, 4)
        stats.credit_fallbacks[("Accepted", None)] = stats.RECORD_LIMIT
        self.assertTrue(stats.summary()["limit_reached"])

    def test_completed_admissions_follow_local_room_phases(self):
        stats = QueueDiagnostics()
        prefix = "[INFO veil::direct_admission] outcome="
        suffix = " polled=true bytes=2724 budget_us=1000000 elapsed_us=1000100"
        stats.consume(prefix + "Accepted" + suffix)
        for phase in ("connected", "isolating", "reconnecting", "relay", "leaving"):
            self.assertFalse(stats.consume(f"Shell: WebRTC phase {phase}\n"))
            stats.consume("unrelated log WebRTC phase connected")
            stats.consume(prefix + "TimedOut" + suffix)
        result = stats.summary()
        self.assertEqual(result["direct_by_phase"]["startup"], {"Accepted": 1})
        for phase in ("connected", "isolating", "reconnecting", "relay", "leaving"):
            self.assertEqual(result["direct_by_phase"][phase], {"TimedOut": 1})
            self.assertEqual(result["top_timeout_bytes_by_phase"][phase], {"2724": 1})
        self.assertEqual(result["direct_outcomes"]["TimedOut_polled"], 5)

    def test_longer_wait_counts_only_late_successes_with_extra_budget(self):
        stats = QueueDiagnostics()
        for outcome, budget, elapsed in [
            ("Accepted", 1000000, 250001), ("Accepted", 1000000, 250000),
            ("Accepted", 250000, 250001), ("TimedOut", 1000000, 1000150),
            ("Accepted", 2000000, 1000000), ("Accepted", 2000000, 1000001),
            ("TimedOut", 2000000, 2000001), ("Accepted", 1000000, 1000001),
        ]:
            stats.consume(f"[INFO veil::direct_admission] outcome={outcome} polled=true "
                          f"bytes=3650 budget_us={budget} elapsed_us={elapsed}")
        result = stats.summary()
        self.assertEqual(result["accepted_after_250ms"], 4)
        self.assertEqual(result["accepted_after_1s"], 1)
        self.assertEqual(result["direct_windows"]["2s_Accepted"], 2)
        self.assertEqual(result["direct_windows"]["2s_TimedOut"], 1)

    def test_direct_outcomes_are_separate_from_writer_observations(self):
        stats = QueueDiagnostics(sustained=True)
        prefix = "Shell: [INFO veil::direct_admission] "
        for outcome, polled, budget in [
            ("TimedOut", "false", 0), ("TimedOut", "true", 250000),
            ("Accepted", "true", 250000), ("Rejected", "false", 250000),
            ("TimedOut", "true", 3900), ("Missing", "true", 250000),
            ("TimedOut", "true", 1000000),
        ]:
            self.assertTrue(stats.consume(
                f"{prefix}outcome={outcome} polled={polled} bytes=2536 "
                f"budget_us={budget} elapsed_us=250500"))
        result = stats.summary()
        self.assertEqual(result["direct_outcomes"], {
            "TimedOut_before_poll": 1, "TimedOut_polled": 3, "Accepted_polled": 1,
            "Rejected_before_poll": 1, "Missing_polled": 1,
        })
        self.assertEqual(result["direct_windows"], {
            "250ms_Accepted": 1, "250ms_Missing": 1, "250ms_Rejected": 1,
            "250ms_TimedOut": 1, "1s_TimedOut": 1, "other_TimedOut": 2,
        })
        self.assertEqual(result["top_polled_timeout_bytes"], {
            "250ms_2536": 1, "other_2536": 1, "1s_2536": 1,
        })
        self.assertEqual(result["records"], 0)
        self.assertEqual(result["4/7"]["matched"], 0)
        stats.consume(prefix + "outcome=Accepted")
        self.assertEqual(stats.invalid, 1)
        stats.direct_outcomes["Accepted_polled"] = stats.RECORD_LIMIT
        self.assertTrue(stats.summary()["limit_reached"])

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

    def test_room_teardown_is_separate_from_post_call_traffic(self):
        for mode in ("WebRTC", "Packet room"):
            stats = QueueDiagnostics()
            for phase in ("leaving", "draining", "follow-up"):
                self.assertFalse(stats.consume(f"Shell: {mode} phase {phase}"))
                stats.consume(observation("tx_registry", 7))
            self.assertEqual(stats.summary()["attempts_by_phase"], {
                "leaving": {"4/7": 1}, "draining": {"4/7": 1}, "follow-up": {"4/7": 1}})

    def test_packet_room_attributes_only_unambiguous_attempts(self):
        stats = QueueDiagnostics()
        stats.consume("Shell: Packet room phase listener-setup")
        stats.consume(observation("tx_registry"))
        stats.consume(observation("tx_registry", 7))
        stats.consume("Packet room phase audio-gap")
        stats.consume("unrelated log Packet room phase leaving")
        stats.consume(observation("source_wait", 7))
        stats.consume(observation("tx_registry", 7, dst="bbbbbbbb"))
        stats.consume("Packet room phase after-repair")
        stats.consume(observation("writer_admitted"))
        stats.consume(observation("writer_admitted", 7))
        result = stats.summary()
        self.assertEqual(result["attempts_by_phase"], {
            "listener-setup": {"4/6": 1, "4/7": 1}, "audio-gap": {"4/7": 2}})
        self.assertEqual(result["unmatched_by_phase"], {
            "multiple": {"4/7": 1}, "audio-gap": {"4/7": 1}})
        self.assertNotIn("1234567890abcdef", str(result))
        self.assertNotIn("bbbbbbbb", str(result))

    def test_waiting_sealed_send_requires_distinct_writer_admission(self):
        stats = QueueDiagnostics(sustained=True)
        for via in ("source_wait", "writer_admitted", "source_wait"):
            stats.consume(observation(via, 7))
        self.assertEqual(stats.summary()["4/7"], {"attempts": 2, "matched": 1})
        self.assertEqual(stats.summary()["source_wait_attempts"], 2)

    def test_waiting_source_matches_only_its_own_queue_before_writer(self):
        stats = QueueDiagnostics(sustained=True)
        for line in [
            observation("source_admitted", 7),
            observation("source_wait", 7),
            observation("source_admitted", 7),
            observation("source_wait", 7, dst="bbbbbbbb"),
            observation("tx_registry", 7, dst="cccccccc"),
            observation("source_admitted", 7, dst="cccccccc"),
        ]:
            self.assertTrue(stats.consume(line))
        result = stats.summary()
        self.assertEqual(result["source_wait_attempts"], 2)
        self.assertEqual(result["source_wait_matched"], 1)
        self.assertEqual(result["4/7"], {"attempts": 3, "matched": 0})

    def test_queue_rejections_are_independent_of_cumulative_warnings(self):
        stats = QueueDiagnostics()
        event = "Shell: [INFO veil::queue_full] path=single priority=2 kind=4/7"
        self.assertTrue(stats.consume(event))
        stats.consume("LIMIT tx_queue: 4 frames dropped")
        stats.consume("Shell: WebRTC phase reconnecting")
        stats.consume(event)
        stats.consume(event)
        stats.consume("Shell: [INFO veil::queue_full] path=broadcast priority=0 kind=unknown")
        result = stats.summary()
        self.assertEqual(result["drops_at_least"], 4)
        self.assertEqual(result["registry_full_by_phase"], {
            "startup": {"single_p2_4/7": 1},
            "reconnecting": {"single_p2_4/7": 2, "broadcast_p0_unknown": 1}})
        self.assertEqual(result["invalid"], 0)
        stats.RECORD_LIMIT = 5
        stats.consume(event)
        self.assertTrue(stats.summary()["limit_reached"])

    def test_queue_rejections_fail_closed_on_invalid_categories(self):
        stats = QueueDiagnostics()
        prefix = "[INFO veil::queue_full] path=single priority=1 kind="
        for bad in ("4/65536", "256/6", "4/7 extra", "private", ""):
            self.assertTrue(stats.consume(prefix + bad))
        self.assertEqual(stats.summary()["invalid"], 5)
        self.assertEqual(stats.summary()["registry_full_by_phase"], {})

    def test_sparse_warnings_are_cumulative_not_losses_per_phase(self):
        stats = QueueDiagnostics()
        for phase, count in (("startup", 1), ("recovered", 2), ("relay", 4),
                             ("relay", 8), ("relay-gone", 16)):
            stats.consume(f"Shell: WebRTC phase {phase}")
            stats.consume(f"LIMIT tx_queue: {count} frames dropped")
        stats.consume("untrusted WebRTC phase leaving")
        stats.consume("LIMIT tx_queue: 8 frames dropped")
        result = stats.summary()
        self.assertEqual(result["drops_at_least"], 16)
        self.assertEqual(result["cumulative_drop_reports"],
                         {"startup": 1, "recovered": 2, "relay": 8, "relay-gone": 16})

    def test_debug_drops_share_the_warning_counter(self):
        stats = QueueDiagnostics()
        stats.consume("LIMIT tx_queue: 16 frames dropped")
        for count in (16, 18, 17):
            self.assertTrue(stats.consume(
                "Shell: LIMIT tx_queue: session TX channel FULL — frame dropped "
                f"(peer abcdef01, cap 4096, total_drops {count})"))
        self.assertEqual(stats.summary()["drops_at_least"], 18)
        self.assertEqual(stats.summary()["cumulative_drop_reports"], {"startup": 18})
        self.assertEqual(stats.invalid, 0)
        stats.consume("LIMIT tx_queue: session TX channel FULL — truncated")
        self.assertEqual(stats.invalid, 1)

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
        self.assertIn('"runner_exit": 3', output.getvalue())
        self.assertNotIn("aaaaaaaa", output.getvalue())
        self.assertNotIn("1234567890abcdef", output.getvalue())

    def test_room_reports_queue_and_runner_failures_together(self):
        command = [sys.executable, "-c", f"""
import os
role = os.environ["XV_YGG_ROLE"]
print({observation("tx_registry", 7)!r})
if role == "A":
    print("LIMIT tx_queue: 1 frames dropped")
if role == "C":
    raise SystemExit(3)
""", "private-command"]
        env = dict(os.environ, XV_YGG_QUEUE_DIAGNOSTICS="strict", XV_SUSTAIN_CALLS="1")
        output = io.StringIO()
        with tempfile.TemporaryDirectory() as directory, contextlib.redirect_stdout(output):
            for role in "ABC":
                (Path(directory) / f"invite-{role}").touch()
            with self.assertRaisesRegex(RuntimeError, "A: TX queue rejected.*C: exit 3") as error:
                three_participants(command, env, directory)
        self.assertNotIn("private-command", str(error.exception))
        self.assertEqual(output.getvalue().count('"runner_exit": 0'), 2)
        self.assertEqual(output.getvalue().count('"runner_exit": 3'), 1)

    def test_strict_queue_gate_rejects_either_source_after_successful_exit(self):
        def run(mode, events):
            lines = [observation("tx_registry", k) for k in (6, 7)] + events
            command = [sys.executable, "-c", f"for line in {lines!r}: print(line)"]
            settings = dict(os.environ, XV_SUSTAIN_CALLS="0", XV_YGG_QUEUE_DIAGNOSTICS=mode)
            with contextlib.redirect_stdout(io.StringIO()):
                trace_participant(command, settings, "A")

        run("strict", [])
        warning = "LIMIT tx_queue: 2 frames dropped"
        event = "Shell: [INFO veil::queue_full] path=single priority=4 kind=4/7"
        for lines, floor in (([warning], 2), ([event], 1), ([warning] + [event] * 3, 3)):
            run("1", lines)
            with self.assertRaisesRegex(RuntimeError, f"at least {floor} frames for A"):
                run("strict", lines)

    def test_missing_metadata_fails_the_diagnostic_run(self):
        with contextlib.redirect_stdout(io.StringIO()), self.assertRaises(RuntimeError):
            trace_participant([sys.executable, "-c", "pass"], os.environ.copy(), "C")


if __name__ == "__main__":
    unittest.main()
