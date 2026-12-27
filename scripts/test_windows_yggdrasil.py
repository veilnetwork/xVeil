"""Windows worker packaging. The PE parser checks synthetic headers here."""
import os
from pathlib import Path
import struct
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import builder
import windows_yggdrasil as mesh

PIN = "127.0.0.1:19001#" + "12" * 32


def pe(machine):
    return b"MZ" + bytes(58) + struct.pack("<I4sH", 64, b"PE\0\0", machine)


class WindowsMesh(unittest.TestCase):
    def test_flutter_and_stager_agree(self):
        for release in (False, True):
            for value in ("", "auto", PIN):
                with patch.dict(os.environ, XVEIL_YGG_UPLINK=value):
                    steps = builder._windows(release)
                    flutter, = (s for s in steps if s.argv[:3] == ["flutter", "build", "windows"])
                    stage, = (s for s in steps if s.title == "stage embedded Windows Yggdrasil")
                    self.assertLess(steps.index(flutter), steps.index(stage))
                    self.assertEqual(stage.env["XVEIL_YGG_UPLINK"], value)
                    self.assertEqual(stage.argv[-1], "1" if value else "0")
                    self.assertEqual([arg for arg in flutter.argv if "XVEIL_YGG_UPLINK=" in arg],
                                     ["--dart-define=XVEIL_YGG_UPLINK=" + value] if value else [])

    def test_invalid_pin(self):
        with patch.dict(os.environ, XVEIL_YGG_UPLINK="127.0.0.1:19001"):
            with self.assertRaises(ValueError):
                builder._windows(False)

    def test_stage_and_clean(self):
        for arch, machine in [("x64", 0x8664), ("arm64", 0xAA64)]:
            with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, XVEIL_YGG_UPLINK=PIN):
                root = Path(tmp)
                runner = root / "runner"
                runner.mkdir()
                (runner / "xveil.exe").write_bytes(pe(machine))
                source = root / mesh.WORKER
                source.write_bytes(pe(machine))
                with patch.object(mesh, "build_locked", return_value=(source, "MPL")) as build:
                    mesh.stage(runner, arch, "release", True)
                    self.assertEqual(build.call_args.args[0], mesh.TARGETS[arch])
                    self.assertIn("--locked", build.call_args.args[2])
                    self.assertEqual((runner / mesh.WORKER).read_bytes(), source.read_bytes())
                    self.assertEqual((runner / mesh.NOTICE).read_text(), "MPL")
                    source.write_bytes(pe(0x14C))
                    with self.assertRaises(ValueError):
                        mesh.stage(runner, arch, "release", True)
                    with self.assertRaises(ValueError):
                        mesh.stage(runner, arch, "debug", False)
                os.environ["XVEIL_YGG_UPLINK"] = ""
                mesh.stage(runner, arch, "debug", False)
                self.assertEqual(list(runner.iterdir()), [runner / "xveil.exe"])
