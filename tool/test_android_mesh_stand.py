"""Route checks for the optional Android Wi-Fi stand, without a phone or Docker."""

import contextlib
import io
import json
from pathlib import Path
import sys
import tempfile
import unittest
import zipfile
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import android_chat_stand as chat
import android_mesh_stand as stand
import yggdrasil_ng_stand as ng


class StreamPrefixTest(unittest.TestCase):
    def test_fragmented_reply_before_bulk_at_both_offsets(self):
        for start in (0, 256 * 1024):
            conn = Mock()
            reply = bytes((i * 17 + 3 + (i >> 16)) & 255 for i in range(start, start + 35))
            conn.recv.side_effect = [reply[:5], reply[5:24], reply[24:]]
            stand.transfer(conn, start, start + 35)
            sent = [call.args[0] for call in conn.sendall.call_args_list]
            self.assertEqual(list(map(len, sent)), [24, 11])
            self.assertEqual(b"".join(sent), bytes(
                (i * 13 + (i >> 17)) & 255 for i in range(start, start + 35)))

    def test_missing_or_old_reply_prevents_bulk(self):
        for reply in (b"", bytes((i * 17 + 3) & 255 for i in range(24))):
            conn = Mock()
            conn.recv.return_value = reply
            with self.assertRaisesRegex(RuntimeError, "offset 262144"):
                stand.transfer(conn, 256 * 1024, 1024 * 1024 + 17)
            conn.sendall.assert_called_once()
            self.assertEqual(len(conn.sendall.call_args.args[0]), 24)


class CellularStandTest(unittest.TestCase):
    def test_wait_for_install_before_adb(self):
        for wait, ready, reply, send in [
            ("1", [], "install\n", False),
            ("1", [1], "", False),
            ("1", [1], "cancel\n", False),
            ("1", [1], "install\n", True),
            ("0", [], "", True),
        ]:
            with (
                self.subTest(wait=wait, ready=ready, reply=reply),
                patch.dict(chat.os.environ, XV_ANDROID_WAIT_INSTALL=wait),
                patch.object(chat.select, "select", return_value=(ready, [], [])) as poll,
                patch.object(chat.sys, "stdin") as stream,
                patch.object(chat.subprocess, "run") as run,
                patch("builtins.print"),
            ):
                stream.readline.return_value = reply
                if send:
                    chat.install_qa("test.apk")
                    run.assert_called_once_with(
                        ["adb", "install", "-R", "--no-incremental", "test.apk"], check=True
                    )
                else:
                    with self.assertRaises(SystemExit):
                        chat.install_qa("test.apk")
                    run.assert_not_called()
                self.assertEqual(poll.call_count, int(wait))

    def test_one_install_for_multiple_fresh_profiles_and_relays(self):
        package = "network.veil.xveil.qa.p012345"
        seen = []

        def attempt(work):
            self.assertTrue(work.is_dir())
            if seen:
                self.assertFalse(seen[-1][0].exists())
            seen.append((work, chat.os.environ["XV_CELLULAR_WSS"]))
            return 1 if len(seen) == 1 else 0

        with (
            tempfile.TemporaryDirectory() as root,
            patch.dict(chat.os.environ, XV_ANDROID_SESSION="1", XV_CELLULAR_WSS="wss://a.example"),
            patch.object(chat, "install_qa") as install,
            patch.object(chat, "stop_qa") as stop,
            patch.object(chat, "output", return_value="Success") as clear,
            patch.object(chat.subprocess, "run") as remove,
            patch.object(chat.select, "select", return_value=([1], [], [])),
            patch.object(chat.sys, "stdin") as stream,
            patch("builtins.print"),
        ):
            stream.readline.side_effect = ["again", "wss://b.example/", "done"]
            with self.assertRaises(SystemExit) as result:
                chat.test_session(package, "qa.apk", root, attempt, cellular=True)
            self.assertEqual(result.exception.code, 1)
            self.assertEqual([url for _, url in seen], [
                "wss://a.example", "wss://a.example", "wss://b.example"
            ])
            install.assert_called_once_with("qa.apk")
            self.assertEqual(stop.call_count, 3)
            self.assertEqual(clear.call_count, 3)
            clear.assert_called_with("adb", "shell", "pm", "clear", package)
            remove.assert_called_once_with(["adb", "uninstall", package], check=True)

    def test_no_session_cleanup_of_an_existing_or_personal_app(self):
        with patch.object(chat, "install_qa", side_effect=RuntimeError), patch.object(
            chat.subprocess, "run"
        ) as adb:
            with self.assertRaises(ValueError):
                chat.test_session("network.veil.xveil", "qa.apk", None, None, cellular=True)
            with self.assertRaises(RuntimeError):
                chat.test_session("network.veil.xveil.qa.p0123", "qa.apk", None, None, cellular=True)
            adb.assert_not_called()

    def test_session_never_reuses_a_profile_after_clear_failure(self):
        with (
            tempfile.TemporaryDirectory() as root,
            patch.dict(chat.os.environ, XV_ANDROID_SESSION="1"),
            patch.object(chat, "install_qa"),
            patch.object(chat, "stop_qa"),
            patch.object(chat, "output", return_value="Failed"),
            patch.object(chat, "next_endpoint") as again,
            patch.object(chat.subprocess, "run") as remove,
        ):
            package = "network.veil.xveil.qa.p0123"
            with self.assertRaisesRegex(RuntimeError, "Cannot clear"):
                chat.test_session(package, "qa.apk", root, lambda _: 0, cellular=True)
            again.assert_not_called()
            remove.assert_called_once_with(["adb", "uninstall", package], check=True)

    def test_requires_mobile_route_and_wifi_off(self):
        for route, wifi in [("dev wlan0", "0"), ("dev rmnet_data3", "1"), ("dev tun0", "0")]:
            with patch.object(chat, "output", side_effect=["1.1.1.1 " + route, wifi]):
                with self.assertRaises(RuntimeError):
                    chat.check_cellular()
        with patch.object(chat, "output", side_effect=["1.1.1.1 dev rmnet_data3", "0"]):
            chat.check_cellular()

    def test_explicit_relay_only(self):
        self.assertEqual(chat.cellular_endpoint("wss://relay.example/"), "wss://relay.example")
        for value in ("ws://relay.example", "wss://u:p@relay.example", "wss://relay.example/x",
                      "wss://relay.example?token", "wss://127.0.0.1", "wss://relay.example#x"):
            with self.assertRaises(ValueError):
                chat.cellular_endpoint(value)


class RoomQueueTest(unittest.TestCase):
    def test_cumulative_drops_and_latency_are_per_process(self):
        stats = stand.room_stats([
            "Shell: LIMIT tx_queue: 4 frames dropped",
            "LIMIT tx_queue: 2 frames dropped",
            "LIMIT tx_queue: truncated",
            "ipc.send_slow at=1 dst=secret total_ms=1300 plan_ms=234",
            "ipc.send_slow at=2 dst=secret total_ms=900 plan_ms=900",
            "ipc.send_turn_wait at=3 ms=321",
        ])
        self.assertEqual(stats, dict(drops_at_least=4, invalid_limits=1,
                                     slow_sends=2, max_total_ms=1300, max_plan_ms=900,
                                     turn_waits=1, max_turn_ms=321))
        self.assertEqual(stand.room_stats([])["drops_at_least"], 0)
        self.assertIsNone(stand.room_stats([])["max_turn_ms"])

    def test_strict_room_requires_all_roles_and_complete_ordered_markers(self):
        def stats(i, *extra):
            return stand.room_stats([f"Shell: xVeil room queue begin {i}", *extra,
                                     f"xVeil room queue end {i}"], i)

        good = {i: stats(i) for i in range(3)}
        stand.check_room_queues(good)
        for report in (None, stand.room_stats([], 0),
                       stand.room_stats(["xVeil room queue end 0"], 0),
                       stand.room_stats(["xVeil room queue end 0", "xVeil room queue begin 0"], 0),
                       stand.room_stats(["xVeil room queue begin 2", "xVeil room queue end 2"], 0),
                       stats(0, "xVeil room queue begin 0"),
                       stats(0, "LIMIT tx_queue: truncated")):
            with self.subTest(report=report), self.assertRaisesRegex(RuntimeError, "Incomplete"):
                stand.check_room_queues({**good, 0: report})
        for i in range(3):
            for event in ("LIMIT tx_queue: 1 frames dropped",
                          "[INFO veil::queue_full] path=single priority=4 kind=4/7"):
                with self.subTest(role=i, event=event), self.assertRaisesRegex(
                        RuntimeError, f"rejection for role {i}"):
                    stand.check_room_queues({**good, i: stats(i, event)})

    def test_strict_room_includes_drops_after_final_marker(self):
        reports = {}
        with contextlib.redirect_stdout(io.StringIO()):
            with stand.room_output(1, reports) as fd:
                stand.os.write(fd, b"xVeil room queue begin 1\nxVeil room queue end 1\n"
                                   b"LIMIT tx_queue: 2 frames dropped\n")
        self.assertTrue(reports[1]["complete"])
        self.assertEqual(reports[1]["drops_at_least"], 2)

    def test_phone_log_is_pid_scoped_and_only_aggregates_are_printed(self):
        with patch.object(stand, "output", side_effect=[
            "125", "private text\nveil_session::tx_registry: LIMIT tx_queue: 8 frames dropped"
        ]) as output, contextlib.redirect_stdout(io.StringIO()) as capture:
            stand.phone_stats("test.app")
        output.assert_called_with("adb", "logcat", "-d", "--pid=125", "-v", "raw")
        self.assertNotIn("private", capture.getvalue())
        self.assertIn('"drops_at_least": 8', capture.getvalue())

    def test_invalid_pid_never_reads_an_unfiltered_log(self):
        with patch.object(stand, "output", return_value="1 2") as output, \
                contextlib.redirect_stdout(io.StringIO()) as capture:
            stand.phone_stats("test.app")
        output.assert_called_once()
        self.assertIn("unavailable", capture.getvalue())

    def test_desktop_pipe_drains_before_summary(self):
        with contextlib.redirect_stdout(io.StringIO()) as capture:
            with stand.room_output(2) as fd:
                stand.os.write(fd, b"ipc.send_turn_wait at=5 ms=220\n")
        self.assertIn("Room queue 2", capture.getvalue())
        self.assertIn('"max_turn_ms": 220', capture.getvalue())


class WifiStandTest(unittest.TestCase):
    def test_codec_room_requires_all_six_decoded_paths(self):
        with tempfile.TemporaryDirectory() as work, contextlib.redirect_stdout(io.StringIO()):
            root = Path(work)
            def write(stage, values):
                (root / f"{stage}-ready").write_text(json.dumps(values))

            modes = ["codecs", "codecs,chat", "codecs"]
            write("active", modes)
            write("received", ["250", "251", "252"])
            reports = [
                " ".join(f"Opus/VP8 {src}->{dst} received={count} missing=0 audio=0 video=0"
                         for src, count in reversed(list(enumerate([375, 377, 378]))) if src != dst)
                for dst in range(3)
            ]
            write("verified", reports)
            stand.check_room_codecs(root)
            write("active", ["", "chat", ""])
            with self.assertRaises(RuntimeError):
                stand.check_room_codecs(root)
            write("active", modes)
            for bad in (reports[:2], [reports[1], *reports[1:]],
                        [reports[0].replace("missing=0", "missing=1"), *reports[1:]],
                        [reports[0].replace("377", "376"), *reports[1:]]):
                write("verified", bad)
                with self.assertRaises(RuntimeError):
                    stand.check_room_codecs(root)

    def test_room_options_require_their_workload(self):
        for args, message in (
            (["--room-codecs", "."], "--room-codecs requires"),
            (["--room", "--room-codecs", ".", "--room-chat", "--room-stress"], "--room-codecs requires"),
            (["--room", "--room-codecs", ".", "--room-chat"], "Missing Android ARM64 archive"),
            (["--strict-queues", "--attachment"], "--strict-queues requires --room"),
            (["--room-chat", "--attachment"], "--room-chat requires --room"),
            (["--room", "--room-pressure"], "--room-pressure requires --room-stress"),
            (["--attachment", "--room-stress", "--room-pressure"], "--room-stress requires --room"),
        ):
            with (self.subTest(args=args), patch.dict(stand.os.environ),
                  patch.object(stand, "output", side_effect=["device", stand.ABI]),
                  patch.object(sys, "argv", ["stand", *args]),
                  contextlib.redirect_stderr(io.StringIO()) as errors,
                  self.assertRaises(SystemExit)):
                stand.main()
            self.assertIn(message, errors.getvalue())

    def test_attachment_build_rejects_wrong_checkout_and_target(self):
        # The host TMPDIR may be under DISK, which this test must exclude.
        with tempfile.TemporaryDirectory(dir="/private/tmp" if sys.platform == "darwin" else None) as work, patch.object(
            chat.subprocess, "run"
        ) as build, patch.object(chat, "output", return_value="") as git:
            base = Path(work).resolve()
            for repo, target in (
                (base / "other", base),
                (chat.HV, chat.ROOT / "target"),
                (chat.HV, chat.DISK / "target"),
            ):
                with self.assertRaises(ValueError):
                    chat.native(repo, "hidden-volume-ffi", stand_target=target)
            git.side_effect = ["", "different", "pinned"]
            with self.assertRaisesRegex(RuntimeError, "checkout pin"):
                chat.native(chat.HV, "hidden-volume-ffi", stand_target=base)
            git.side_effect = ["", "pinned", "pinned"]
            (base / "hidden-volume-pinned").symlink_to(chat.ROOT)
            with self.assertRaisesRegex(ValueError, "redirect"):
                chat.native(chat.HV, "hidden-volume-ffi", stand_target=base)
            build.assert_not_called()

    def test_external_volume_requires_both_checkout_pins(self):
        for replies in (["pin", "other"], ["pin", "pin", "pin", "other"]):
            with patch.dict(stand.os.environ, {"XV_ANDROID_NATIVE_ROOT": ""}), patch.object(
                stand, "output", side_effect=replies
            ), patch.object(chat, "archive") as archive:
                with self.assertRaisesRegex(RuntimeError, "checkout pin"):
                    stand.messenger_inputs(Path("app"), Path("fixtures"))
                archive.assert_not_called()

    def test_android_veil_digest_checks_packaged_library(self):
        digest = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        with zipfile.ZipFile(io.BytesIO(), "w") as apk, contextlib.redirect_stdout(io.StringIO()) as log:
            apk.writestr("lib/other/libveilclient_ffi.so", b"abc")
            with self.assertRaisesRegex(RuntimeError, "Expected one"):
                stand.verify_android_veil(apk, digest)
            apk.writestr(f"lib/{stand.ABI}/libveilclient_ffi.so", b"abc")
            stand.verify_android_veil(apk, None)
            self.assertIn(digest, log.getvalue())
            stand.verify_android_veil(apk, digest)
            for wrong in ("", "f" * 64, digest[:8]):
                with self.assertRaisesRegex(RuntimeError, "expected SHA256"):
                    stand.verify_android_veil(apk, wrong)

    def test_probe_builds_in_fresh_targets_and_cleans_up_on_failure(self):
        revision = "a" * 40
        targets = []

        def build(repo, target, command):
            self.assertEqual(list(target.iterdir()), [])
            targets.append(target)
            if len(targets) == 2:
                raise RuntimeError("build failed")
            lib = target / "aarch64-linux-android/debug/libveilclient_ffi.so"
            lib.parent.mkdir(parents=True)
            source = repo / "crates/veilclient-ffi/src/lib.rs"
            source.parent.mkdir(parents=True)
            source.touch()
            lib.touch()
            lib.with_suffix(".d").write_text(str(source))

        with tempfile.TemporaryDirectory() as work, patch.object(chat, "DISK") as disk, \
                patch.object(chat, "guarded_build", build), \
                patch.object(chat, "output", side_effect=["", revision] * 2):
            disk.__truediv__.return_value = Path(work) / "target"
            with contextlib.ExitStack() as stack:
                lib = chat.native(Path(work), "veilclient-ffi", probe_revision=revision,
                                  probe_stack=stack)
                self.assertTrue(lib.exists())
            self.assertFalse(targets[0].exists())
            with self.assertRaisesRegex(RuntimeError, "build failed"), contextlib.ExitStack() as stack:
                chat.native(Path(work), "veilclient-ffi", probe_revision=revision,
                            probe_stack=stack)
            self.assertNotEqual(*targets)
            self.assertFalse(targets[1].exists())

    def test_probe_requires_exact_clean_commit_and_identical_flutter_trees(self):
        revision = "a" * 40
        with tempfile.TemporaryDirectory() as work, patch.dict(
            stand.os.environ, {"XV_ANDROID_NATIVE_ROOT": ""}
        ), patch.object(stand, "output") as git:
            with self.assertRaisesRegex(RuntimeError, "full revision"):
                stand.verified_veil_probe((work, revision[:8]))
            git.assert_not_called()
            for replies in (["wrong"], [revision, "dirty"]):
                git.side_effect = replies
                with self.assertRaisesRegex(RuntimeError, "clean checkout"):
                    stand.verified_veil_probe((work, revision))
            for trees in (["different", "expected"], ["ok", "ok", "bad", "expected"]):
                git.side_effect = [revision, "", "pin", *trees]
                with self.assertRaisesRegex(RuntimeError, "Flutter bindings"):
                    stand.verified_veil_probe((work, revision))
            git.side_effect = [revision, "", "pin", "a", "a", "b", "b"]
            self.assertEqual(stand.verified_veil_probe((work, revision)), Path(work).resolve())

    def test_probe_cannot_reuse_an_internal_target_or_change_hidden_volume(self):
        revision = "b" * 40
        with tempfile.TemporaryDirectory() as work, patch.dict(
            stand.os.environ, {"XV_ANDROID_NATIVE_ROOT": work}
        ):
            with self.assertRaisesRegex(ValueError, "external checkout"):
                stand.verified_veil_probe((work, revision))
        with patch.dict(stand.os.environ, {"XV_ANDROID_NATIVE_ROOT": ""}), patch.object(
            stand, "verified_veil_probe", return_value=Path("other")
        ), patch.object(stand, "output", side_effect=["pin", "other"]), patch.object(
            chat, "archive"
        ) as archive:
            with self.assertRaisesRegex(RuntimeError, "checkout pin"):
                stand.messenger_inputs(Path("app"), Path("fixtures"), ("other", revision))
            archive.assert_not_called()

    def test_physical_handover_uses_no_reverse_and_restores_wifi_on_failure(self):
        wifi = stand.WifiRoute("192.168.1.10", "192.168.1.20", usb_port=15001)
        neighbour = "127.0.0.1:15002#" + "b" * 64
        calls = []

        def run(*args, **kwargs):
            calls.append(args)
            if args[:2] == ("flutter", "test"):
                self.assertEqual(kwargs["env"]["XV_MESH_PHYSICAL"], "1")
                self.assertEqual(kwargs["env"]["XV_MESH_USB"], "0")
                raise RuntimeError("test failed during handover")

        with (
            patch.dict(stand.os.environ),
            patch.object(sys, "argv", ["stand", "--physical", "--wifi", wifi.local]),
            patch.object(stand, "output", side_effect=["test-phone", stand.ABI]) as outputs,
            patch.object(stand, "wifi_route", return_value=wifi),
            patch.object(stand, "compile_worker", return_value=(Path(__file__), None)),
            patch.object(stand, "router", return_value=contextlib.nullcontext(neighbour)),
            patch.object(chat, "local_relay", return_value=contextlib.nullcontext()),
            patch.object(stand, "phone", return_value=contextlib.nullcontext()),
            patch.object(stand, "build") as build,
            patch.object(stand, "run", side_effect=run),
        ):
            with self.assertRaisesRegex(RuntimeError, "during handover"):
                stand.main()
            self.assertEqual(outputs.call_count, 2)
            self.assertEqual(build.call_args.args[2], f"{wifi.local}:15001#" + "b" * 64)
            self.assertTrue(build.call_args.kwargs["physical"])
            self.assertTrue(build.call_args.kwargs["discover"])
            self.assertEqual(len(calls), 2)
            self.assertEqual(calls[-1], ("adb", "shell", "svc", "wifi", "enable"))

    def test_only_direct_wifi(self):
        with patch.object(stand, "output") as output:
            for local in ("0.0.0.0", "127.0.0.1", "224.0.0.1", "203.0.113.1", "::1"):
                with self.assertRaises(ValueError):
                    stand.wifi_route(local)
            output.assert_not_called()
            local = "192.168.1.10"
            for route in ("via 192.168.1.1 dev wlan0", "dev rmnet0", "dev tun0"):
                output.return_value = f"{local} {route} src 192.168.1.20"
                with self.assertRaises(ValueError):
                    stand.wifi_route(local)
            output.return_value = f"{local} dev wlan0 table 1031 src 192.168.1.20 uid 2000"
            wifi = stand.wifi_route(local)
            self.assertEqual((wifi.local, wifi.phone), (local, "192.168.1.20"))

    def test_only_selected_phone_and_separate_host_path(self):
        # Capture the server policies without binding a LAN interface.
        servers = []

        class FakeServer(contextlib.AbstractContextManager):
            def __init__(self, address, handler):
                self.server_address = (address[0], address[1] or 15000 + len(servers))
                servers.append(self)

            def serve_forever(self):
                pass

            def shutdown(self):
                pass

            def __exit__(self, *exc):
                self.closed = True

        wifi = stand.WifiRoute("192.168.1.10", "192.168.1.20")
        with tempfile.TemporaryDirectory() as work, patch.object(
            ng.socketserver, "ThreadingTCPServer", FakeServer
        ), patch.object(ng, "docker", side_effect=["router", '{"key":"pin"}', ""]) as docker:
            pause = Path(work) / "pause"
            with ng.router(pause, wifi=wifi) as neighbour:
                usb, lan, mac = servers
                self.assertEqual(usb.server_address, ("127.0.0.1", wifi.usb_port))
                self.assertEqual(lan.server_address, (wifi.local, wifi.usb_port))
                self.assertTrue(mac.stable)
                self.assertFalse(usb.stable)
                self.assertNotEqual(mac.server_address, usb.server_address)
                self.assertEqual(neighbour, f"127.0.0.1:{mac.server_address[1]}#pin")
                self.assertFalse(lan.verify_request(None, ("192.168.1.30", 1234)))
                pause.touch()
                self.assertFalse(lan.verify_request(None, (wifi.phone, 1234)))
                self.assertFalse(wifi.observed.is_set())
                pause.unlink()
                self.assertTrue(lan.verify_request(None, (wifi.phone, 1234)))
                self.assertTrue(wifi.observed.is_set())
            docker.assert_called_with("rm", "-f", "router")
            self.assertTrue(all(server.closed for server in servers))


if __name__ == "__main__":
    unittest.main()
