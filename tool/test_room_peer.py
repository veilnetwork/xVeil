"""Role 2 barrier protocol, independent of Flutter, ADB and SSH."""
import io
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import room_peer as peer


class RoomPeerTest(unittest.TestCase):
    def test_roundtrip(self):
        for stage in peer.STAGES:
            for combined, data in [(False, "hello"), (True, ["one", "", "three"])]:
                with self.subTest(stage=stage, combined=combined):
                    wire = io.BytesIO()
                    peer.send(wire, stage, data)
                    wire.seek(0)
                    self.assertEqual(peer.receive(wire, stage, combined=combined), data)

    def test_reject_stale_or_invalid_marker(self):
        for record in [None, "ab", ["other", ""], ["../ring", ""],
                       ["ring", 0], ["ring", []], ["ring", "x" * 16384]]:
            with self.subTest(record_type=type(record)), self.assertRaises(ValueError):
                peer.receive(io.BytesIO((json.dumps(record) + "\n").encode()), "ring", combined=False)
        for data in [["a", "b"], "text", ["a", "b", None]]:
            with self.assertRaises(ValueError):
                wire = io.BytesIO()
                peer.send(wire, "ring", data)
                wire.seek(0)
                peer.receive(wire, "ring", combined=True)

    @patch.object(peer.time, "sleep")
    def test_wait_for_readable_marker(self, sleep):
        child = Mock()
        child.poll.return_value = None
        path = Mock()
        path.read_text.side_effect = [FileNotFoundError(), PermissionError(), ""]
        self.assertEqual(peer.wait_marker(path, child), "")
        self.assertEqual(sleep.call_count, 2)
        path.read_text.side_effect = PermissionError()
        with self.assertRaises(PermissionError):
            peer.wait_marker(path, child)
        self.assertEqual(sleep.call_count, 22)

    def test_only_first_remote_invite_allows_cold_compilation(self):
        for marker in ("invites-2", "invites-ready", "active-2", "verified-2"):
            with self.subTest(marker=marker), patch.object(peer.time, "sleep"), \
                    patch.object(peer.time, "monotonic", side_effect=[0, 80]):
                path = Mock()
                path.name = marker
                path.read_text.side_effect = [FileNotFoundError(), "ready"]
                child = Mock()
                child.poll.return_value = None
                if marker == "invites-2":
                    self.assertEqual(peer.wait_marker(path, child), "ready")
                else:
                    with self.assertRaisesRegex(RuntimeError, marker):
                        peer.wait_marker(path, child)

    def test_remote_startup_budget_ends_after_invites(self):
        with tempfile.TemporaryDirectory() as work, \
                patch.dict(peer.os.environ, XV_ROOM_STRESS="true"), \
                patch.object(peer.subprocess, "Popen") as launch, \
                patch.object(peer.threading, "Thread"), \
                patch.object(peer.queue, "Queue") as messages:
            peer.publish(Path(work) / "invites-ready", '["a","b","c"]')
            receive = messages.return_value.get
            receive.side_effect = ["c", peer.queue.Empty()]
            with self.assertRaisesRegex(TimeoutError, "configured"):
                peer.coordinate(Path(work), "launcher", "package", "neighbour")
            self.assertEqual([call.kwargs["timeout"] for call in receive.call_args_list],
                             [125, 90])
            launch.return_value.__enter__.return_value.stdin.close.assert_called_once()

    def test_no_partial_data_on_eof(self):
        with self.assertRaises(ValueError):
            peer.receive(io.BytesIO(b'["ring", ""]'), "ring", combined=False)
        with tempfile.TemporaryDirectory() as work:
            path = Path(work) / "ring-ready"
            peer.publish(path, "done")
            self.assertEqual(list(path.parent.iterdir()), [path])
            self.assertEqual(path.read_text(), "done")


if __name__ == "__main__":
    unittest.main()
