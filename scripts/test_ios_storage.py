"""Run the iOS staging entry point with labelled stand-ins for Xcode and Rust."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


class StorageSlices(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.bin = self.root / "tools"
        self.hv = self.root / "third_party/hidden-volume"
        self.out = self.root / "external target"
        self.framework = (self.hv / "experimental/flutter_plugin/hidden_volume/ios"
                          / "HiddenVolumeFFI.xcframework")
        scripts = Path(__file__).resolve().parent
        (self.root / "scripts").mkdir()
        for name in ("build-mobile.sh", "veil-network.sh"):
            shutil.copyfile(scripts / name, self.root / "scripts" / name)
        self.hv.mkdir(parents=True)
        shutil.copytree(scripts / "ios-host-tools", self.root / "scripts/ios-host-tools")
        self.tool(self.bin / "xcrun", "echo 27.3")
        self.host_sdk = self.root / "Host SDK"
        self.host_sdk.mkdir()
        self.tool(self.bin / "gn", 'printf "%s\\n" "$@" > "$WITNESS"')
        self.tool(self.bin / "autoninja", 'test "$DEPOT_TOOLS" = "$ORIGINAL_TOOLS"')
        self.tool(self.root / "third_party/veil/scripts/build-mobile.sh", """
lib="$CARGO_TARGET_DIR/aarch64-apple-ios-sim/release/libveilclient_ffi.a"
mkdir -p "$(dirname "$lib")"
echo veil > "$lib"
""")
        self.tool(self.root / "third_party/veil/flutter/veil_media/ios/build_veil_media_ios.sh", """
"$DEPOT_TOOLS/gn" gen out/ios --args='target_os="ios"'
"$DEPOT_TOOLS/autoninja" -C out/ios obj/libwebrtc.a
""")
        self.tool(self.bin / "cargo", """
while [[ "$1" != --target ]]; do shift; done
lib="$CARGO_TARGET_DIR/$2/release/libhidden_volume_ffi.a"
mkdir -p "$(dirname "$lib")"
echo "$2" > "$lib"
""")
        self.tool(self.bin / "lipo", """
test "$1" = -create
test "$4" = -output
cat "$2" "$3" > "$5"
""")
        self.tool(self.bin / "xcodebuild", """
test "$1" = -create-xcframework
if [[ -n "${FAIL_PACKAGE:-}" ]]; then exit 7; fi
mkdir -p "$7"
cat "$3" "$5" > "$7/slices"
""")

    @staticmethod
    def tool(path, body):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("#!/bin/bash\nset -eu\n" + body)
        path.chmod(0o700)

    def build(self, **extra):
        env = dict(os.environ, PATH=f"{self.bin}:{os.environ['PATH']}",
                   CARGO_TARGET_DIR=str(self.out), PROFILE="release")
        env.update(DEPOT_TOOLS=str(self.bin), ORIGINAL_TOOLS=str(self.bin),
                   WITNESS=str(self.root / "gn.args"), XVEIL_WEBRTC_HOST_SDK=str(self.host_sdk))
        env.update(extra)
        return subprocess.run(["bash", "scripts/build-mobile.sh", "ios", "--sim"],
                              cwd=self.root, env=env, capture_output=True, text=True)

    def test_external_target_without_generated_swift_bindings(self):
        result = self.build()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.framework / "slices").read_text().splitlines(),
                         ["aarch64-apple-ios", "aarch64-apple-ios-sim", "x86_64-apple-ios"])
        self.assertFalse((self.hv / "target").exists())

    def test_pin_only_the_host_sdk_and_keep_target_arguments(self):
        result = self.build()
        self.assertEqual((self.root / "gn.args").read_text().splitlines(),
                         ["gen", "out/ios", f'--args=target_os="ios" mac_sdk_path="{self.host_sdk.resolve()}"'])
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_failed_packaging_preserves_last_good_framework(self):
        self.framework.mkdir(parents=True)
        previous = self.framework / "slices"
        previous.write_text("previous")
        self.assertEqual(self.build(FAIL_PACKAGE="1").returncode, 7)
        self.assertEqual(previous.read_text(), "previous")


class SimulatorConfiguration(unittest.TestCase):
    ios = Path(__file__).resolve().parents[1] / "ios"

    def test_flutter_simulator_arch_matches_packet_tunnel(self):
        for profile in ("Debug", "Release"):
            config = (self.ios / "Flutter" / f"{profile}.xcconfig").read_text()
            generated = config.index('#include "Generated.xcconfig"')
            self.assertIn("ARCHS[sdk=iphonesimulator*] = arm64", config[generated:])
            self.assertNotIn("ARCHS[sdk=iphoneos", config)

    @unittest.skipUnless(shutil.which("ruby"), "Ruby required for CocoaPods hook")
    def test_sdk_27_floor_for_inherited_and_explicit_pods(self):
        project = (self.ios / "Runner.xcodeproj/project.pbxproj").read_text()
        for sdk in ("iphoneos", "iphonesimulator"):
            key = f'"IPHONEOS_DEPLOYMENT_TARGET[sdk={sdk}27.*]" = 15.0;'
            self.assertEqual(project.count(key), project.count("IPHONEOS_DEPLOYMENT_TARGET = 13.0;"))
        hook = (self.ios / "Podfile").read_text()
        hook = hook[hook.index("post_install do"):]
        fixture = """
require 'ostruct'
def flutter_additional_ios_build_settings(target)
end
def post_install
  configs = [nil, '12.0', '13.0', '16.0'].map do |value|
    OpenStruct.new(build_settings: value ? {'IPHONEOS_DEPLOYMENT_TARGET'=>value} : {})
  end
  target = OpenStruct.new(build_configurations: configs)
  yield OpenStruct.new(pods_project: OpenStruct.new(targets:[target]))
  configs.each_with_index do |config, index|
    settings = config.build_settings
    abort unless settings['IPHONEOS_DEPLOYMENT_TARGET'] == [nil, '12.0', '13.0', '16.0'][index]
    %w[iphoneos iphonesimulator].each do |sdk|
      abort unless settings["IPHONEOS_DEPLOYMENT_TARGET[sdk=#{sdk}27.*]"] == (index < 3 ? '15.0' : nil)
    end
  end
end
"""
        subprocess.run(["ruby"], input=fixture + hook, text=True, check=True)
