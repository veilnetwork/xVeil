import os
from pathlib import Path
import struct
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import builder
import linux_yggdrasil as mesh

PIN = "127.0.0.1:19001#" + "12" * 32


def elf(machine):
    return b"\x7fELF\x02\x01\x01" + bytes(9) + struct.pack("<HH", 3, machine)


class LinuxMesh(unittest.TestCase):
    def test_flutter_and_stager_agree(self):
        for release in (False, True):
            for value in ("", "auto", PIN):
                with patch.dict(os.environ, XVEIL_YGG_UPLINK=value):
                    steps = builder._linux(release)
                    flutter = next(s for s in steps if "flutter bundle" == s.title)
                    stage = next(s for s in steps if "Linux Yggdrasil worker" == s.title)
                    self.assertLess(steps.index(flutter), steps.index(stage))
                    self.assertEqual(stage.env["XVEIL_YGG_UPLINK"], value)
                    self.assertEqual(stage.argv[-1], "1" if value else "0")
                    self.assertEqual([arg for arg in flutter.argv if "XVEIL_YGG_UPLINK=" in arg],
                                     ["--dart-define=XVEIL_YGG_UPLINK=" + value] if value else [])

    def test_locked_worker_and_notice_removed_on_system_build(self):
        for arch, (target, machine) in mesh.TARGETS.items():
            with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, XVEIL_YGG_UPLINK=PIN):
                bundle = Path(tmp)
                (bundle / "xveil").write_bytes(elf(machine))
                binary = bundle / "built"
                binary.write_bytes(elf(machine))
                with patch.object(mesh, "build_locked", return_value=(binary, "license")) as build:
                    mesh.stage(bundle, arch, "release", True)
                    self.assertEqual(build.call_args.args[0], target)
                    worker = bundle / mesh.NAME
                    self.assertEqual(worker.read_bytes(), elf(machine))
                    self.assertEqual(worker.stat().st_mode & 0o777, 0o755)
                    self.assertEqual((bundle / mesh.NOTICE).read_text(), "license")
                    binary.write_bytes(elf(183 if machine == 62 else 62))
                    with self.assertRaisesRegex(ValueError, "architecture"):
                        mesh.stage(bundle, arch, "release", True)
                    binary.unlink()
                    binary.symlink_to(bundle / "xveil")
                    with self.assertRaisesRegex(ValueError, "linked"):
                        mesh.stage(bundle, arch, "release", True)
                    os.environ["XVEIL_YGG_UPLINK"] = ""
                    mesh.stage(bundle, arch, "release", False)
                    self.assertFalse(worker.exists())
                    self.assertFalse((bundle / mesh.NOTICE).exists())
