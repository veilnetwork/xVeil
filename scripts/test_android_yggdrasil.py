"""Android neighbour selection and exact APK contents."""
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import builder
import android_yggdrasil as mesh

PIN = "127.0.0.1:19001#" + "12" * 32


class AndroidMesh(unittest.TestCase):
    def test_build_plan(self):
        for release in (False, True):
            for pin in ("", "auto", PIN):
                with self.subTest(release=release, pin=pin), patch.dict(
                    os.environ, XVEIL_YGG_UPLINK=pin, XVEIL_ANDROID_MESH_DIR="/stale"
                ):
                    steps = builder._android(release)
                    apk, = [s for s in steps if s.argv and s.argv[:3] == ["flutter", "build", "apk"]]
                    self.assertEqual(apk.env["XVEIL_ANDROID_MESH_DIR"], "")
                    self.assertEqual([a for a in apk.argv if "YGG_UPLINK" in a],
                                     [f"--dart-define=XVEIL_YGG_UPLINK={pin}"] if pin else [])
                    if pin:
                        with patch.object(builder.subprocess, "run") as process:
                            steps[steps.index(apk) - 1].call()
                            args = process.call_args.args[0]
                            self.assertEqual(args[2], apk.env["XVEIL_ANDROID_MESH_DIR"])
                            self.assertEqual(args[3:], ["release" if release else "debug",
                                                       *builder._RELEASE_APK_ABIS])
                    with patch.object(mesh, "verify") as verify:
                        steps[-1].call()
                        self.assertEqual(verify.call_count, 3 if release else 1)
                        for call in verify.call_args_list:
                            self.assertEqual(call.args[1] is None, not pin)

    def test_missing_key(self):
        with patch.dict(os.environ, XVEIL_YGG_UPLINK="127.0.0.1:19001"):
            with self.assertRaises(ValueError):
                builder._android(False)

    def test_apk(self):
        with tempfile.TemporaryDirectory() as tmp:
            directory = Path(tmp)
            apk = directory / "test.apk"
            abi = "arm64-v8a"
            lib = f"lib/{abi}/{mesh.WORKER}"
            notice = "assets/" + mesh.NOTICE
            payload = {lib: b"binary", notice: b"license"}
            for name, data in payload.items():
                path = directory / name.replace("lib/", "jniLibs/")
                path.parent.mkdir(parents=True)
                path.write_bytes(data)

            def write(files):
                with zipfile.ZipFile(apk, "w") as archive:
                    for name, data in files.items():
                        archive.writestr(name, data)

            write(payload)
            mesh.verify(apk, directory, [abi])
            with self.assertRaises(ValueError):
                mesh.verify(apk, None, [abi])
            for invalid in ({lib: b"binary"}, {notice: b"license"},
                            {**payload, lib: b"stale"}, {**payload, notice: b"changed"},
                            {**payload, "lib/x86_64/" + mesh.WORKER: b"extra"}, {}):
                write(invalid)
                with self.assertRaises(ValueError):
                    mesh.verify(apk, directory, [abi])
            mesh.verify(apk, None, [abi])


if __name__ == "__main__":
    unittest.main()
