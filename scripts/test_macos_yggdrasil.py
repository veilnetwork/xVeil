"""Portable packaging checks plus an opt-in macOS sandbox launch."""
import base64
import os
from pathlib import Path
import plistlib
import socket
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import macos_yggdrasil as mesh
from strip_macos_debug_info import strip_app


PIN = "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a"
NEIGHBOUR = "127.0.0.1:19001#" + PIN


class WorkerBundleTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.app = Path(directory.name).resolve() / "Probe.app"
        self.worker = self.app / "Contents/Helpers" / mesh.NAME
        self.worker.parent.mkdir(parents=True)
        self.config = self.app.parent / "config"
        value = base64.b64encode(f"{mesh.KEY}={NEIGHBOUR}".encode()).decode()
        self.config.write_text("DART_DEFINES=" + value + "\n")

    def test_bad_neighbour(self):
        for spec in ("1.2.3.4:9000", "127.0.0.1:0#" + PIN, "host:42#" + PIN,
                     "127.0.0.1:65536#" + PIN, NEIGHBOUR + "?key=x", "0.0.0.0:42#" + PIN):
            with patch.dict(os.environ, {mesh.KEY: spec}), self.assertRaises(ValueError):
                mesh.uplink()

    @patch.dict(os.environ, {mesh.KEY: ""})
    def test_stale_config_and_helper(self):
        self.worker.write_text("old")
        with self.assertRaises(ValueError):
            mesh.stage(self.app, "debug", self.config)
        self.config.write_text("DART_DEFINES=\n")
        mesh.stage(self.app, "debug", self.config)
        self.assertFalse(self.worker.exists())

    @patch.dict(os.environ, {mesh.KEY: NEIGHBOUR})
    def test_no_external_destination(self):
        self.worker.symlink_to(self.config)
        with self.assertRaises(ValueError):
            mesh.stage(self.app, "release", self.config)
        self.assertTrue(self.config.is_file())

    @unittest.skipUnless(sys.platform == "darwin" and os.getenv("XV_YGG_SANDBOX_TEST") == "1",
                         "Requires macOS, rustup and Xcode")
    @patch.dict(os.environ, {mesh.KEY: NEIGHBOUR})
    def test_signed_sandbox(self):
        contents = self.app / "Contents"
        exe = contents / "MacOS/xveil"
        exe.parent.mkdir()
        (contents / "Info.plist").write_bytes(plistlib.dumps({
            "CFBundleExecutable": exe.name, "CFBundleIdentifier": "org.xveil.mesh-stand",
            "CFBundlePackageType": "APPL", "CFBundleVersion": "1",
        }))
        # Exercise the parent/child sandbox boundary without touching any
        # real profile. The helper should leave immediately on control EOF.
        source = self.app.parent / "probe.swift"
        source.write_text(r"""
import Foundation
let child = Process()
child.executableURL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/xveil-yggdrasil")
child.environment = [:]
child.arguments = [CommandLine.arguments[1]]
let input = Pipe(), output = Pipe()
child.standardInput = input
child.standardOutput = output
try child.run()
var key = Data((0..<32).map { _ in UInt8.random(in: 0...255) })
key.append(contentsOf: [0x23, 0x28])
input.fileHandleForWriting.write(key)
let greeting = output.fileHandleForReading.availableData
// Wait for the loopback stand to observe the outbound peering handshake.
_ = FileHandle.standardInput.availableData
input.fileHandleForWriting.closeFile()
child.waitUntilExit()
if child.terminationStatus != 0 || !greeting.starts(with: Data("XVEIL4 ".utf8)) { exit(1) }
""")
        subprocess.run(["swiftc", source, "-o", exe], check=True)
        mesh.stage(self.app, "release", self.config)
        strip_app(self.app)
        mesh.sign(self.app, "release", "-")
        subprocess.run(["codesign", "--force", "--sign", "-", "--entitlements",
                        mesh.ROOT / "macos/Runner/ReleaseNoVpn.entitlements", self.app], check=True)
        subprocess.run(["codesign", "--verify", "--deep", "--strict", self.app], check=True)
        with socket.socket() as router:
            router.bind(("127.0.0.1", 0))
            router.listen(1)
            router.settimeout(8)
            address = f"127.0.0.1:{router.getsockname()[1]}#{PIN}"
            with subprocess.Popen([exe, address], stdin=subprocess.PIPE) as parent:
                try:
                    with router.accept()[0] as link:
                        link.settimeout(5)
                        self.assertTrue(link.recv(1))
                    parent.stdin.close()
                    self.assertEqual(parent.wait(timeout=10), 0)
                finally:
                    if parent.poll() is None:
                        parent.kill()


if __name__ == "__main__":
    unittest.main()
