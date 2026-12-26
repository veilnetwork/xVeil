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
