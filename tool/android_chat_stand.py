"""Run isolated xVeil chat with Android as a client or a Wi-Fi volunteer."""

import contextlib
import ctypes
import filecmp
import hashlib
import ipaddress
import json
import os
import re
import secrets
import select
import shutil
import subprocess
import sys
import tempfile
import urllib.parse
import zipfile
from pathlib import Path

from stand_build import guarded_build

ROOT = Path(__file__).resolve().parents[1]
HV = ROOT / "third_party/hidden-volume"
DISK = Path("/Volumes/cfb")


def output(*args):
    return subprocess.check_output(args, text=True).strip()


def archive(repo, dest, *paths):
    dest.mkdir(parents=True, exist_ok=True)
    with subprocess.Popen(
        ["git", "-C", repo, "archive", "HEAD", *paths], stdout=subprocess.PIPE
    ) as git:
        subprocess.run(["tar", "-xf", "-", "-C", dest], stdin=git.stdout, check=True)
        if git.wait():
            raise RuntimeError(f"Cannot stage {repo}")


def native(repo, crate, *flags, stand_target=None, probe_revision=None, probe_stack=None):
    if output("git", "-C", repo, "status", "--porcelain", "--untracked-files=no"):
        raise RuntimeError(f"Commit changes in {repo} before staging bindings")
    if probe_revision is not None and (
        stand_target is not None or probe_stack is None or not probe_revision
        or output("git", "-C", repo, "rev-parse", "HEAD") != probe_revision
    ):
        raise ValueError("Invalid native probe target or revision")
    command = [
        "cargo",
        "ndk",
        "--target",
        "arm64-v8a",
        "--platform",
        "24",
        "--",
        # Android packages only the shared library. Avoid constructing
        # unused static archives on the external build volume.
        "rustc",
        "--lib",
        "--crate-type=cdylib",
        "--locked",
        "-p",
        crate,
        *flags,
    ]
    if stand_target is None:
        if not DISK.is_mount() or DISK.stat().st_dev == Path("/").stat().st_dev:
            raise RuntimeError("Mount the external target volume")
        key = hashlib.sha256(os.fsencode(repo)).hexdigest()[:12]
        suffix = f"-{probe_revision}" if probe_revision else ""
        target = DISK / "target" / f"xveil-android-stand-{key}{suffix}"
        if probe_revision:
            # A cached .so can change on disk without a source or mtime change.
            # Keep each override isolated until its JNI copy has been staged.
            target.parent.mkdir(exist_ok=True)
            target = Path(probe_stack.enter_context(tempfile.TemporaryDirectory(
                dir=target.parent, prefix=target.name + "-"
            )))
        else:
            target.mkdir(parents=True, exist_ok=True)
        guarded_build(repo, target, command)
    else:
        # Only the current checkout's locked submodules, never an override.
        base = stand_target.resolve()
        if (repo not in (ROOT / "third_party/veil", HV) or
                base == ROOT or ROOT in base.parents or DISK == base or DISK in base.parents):
            raise ValueError("Use a dedicated off-tree target for the Android fixture")
        head = output("git", "-C", repo, "rev-parse", "HEAD")
        if head != output("git", "-C", ROOT, "rev-parse", "HEAD:" + str(repo.relative_to(ROOT))):
            raise RuntimeError("Android dependency differs from the checkout pin")
        target = base / f"{repo.name}-{head}"
        if target.resolve() != target:
            raise ValueError("Unexpected target redirect")
        subprocess.run(command, cwd=repo, check=True,
                       env=dict(os.environ, CARGO_TARGET_DIR=str(target)))
    profile = "release" if "--release" in flags else "debug"
    lib = (
        target / "aarch64-linux-android" / profile / f"lib{crate.replace('-', '_')}.so"
    )
    deps = lib.with_suffix(".d").read_text()
    source = repo / "crates" / crate / "src/lib.rs"
    if str(source) not in deps or source.stat().st_mtime > lib.stat().st_mtime:
        raise RuntimeError(f"Wrong native input for {crate}")
    return lib


def build(work, veil, package):
    archive(
        ROOT,
        work,
        "lib",
        "android",
        "assets",
        "browser/src/web-calls.js",
        "browser/src/rtc-wire.js",
        "pubspec.yaml",
        "pubspec.lock",
        "l10n.yaml",
        "third_party/video_player_win",
        "scripts",
        ".github/workflows/release.yml",
    )
    v = work / "third_party/veil"
    h = work / "third_party/hidden-volume"
    archive(veil, v, "flutter/veil_flutter", "flutter/veil_media")
    archive(HV, h, "experimental/flutter_plugin/hidden_volume")
    for path in ["android/gradlew", "android/gradle/wrapper/gradle-wrapper.jar"]:
        shutil.copy2(ROOT / path, work / path)
    for source in ("android_chat.dart", "stand_tls.dart"):
        shutil.copyfile(ROOT / "tool" / source, work / "lib" / source)
    shutil.copyfile(
        ROOT / "test/native/fixtures/ratchet_state_identity_0.toml",
        work / "assets/phone.toml",
    )

    def change(path, old, new):
        file = work / path
        text = file.read_text()
        if text.count(old) != 1:
            raise RuntimeError(f"Unexpected {path}")
        file.write_text(text.replace(old, new))

    change("pubspec.yaml", "  assets:\n", "  assets:\n    - assets/phone.toml\n")
    change(
        "android/app/build.gradle.kts",
        'applicationId = "network.veil.xveil"',
        f'applicationId = "{package}"',
    )
    change(
        "android/app/src/main/AndroidManifest.xml",
        'android:label="xveil"',
        'android:label="xVeil P0 Stand"',
    )
    inputs = {
        v / "flutter/veil_flutter": native(
            veil,
            "veilclient-ffi",
            "--no-default-features",
            "--features",
            "node-embedded",
            *(
                ["--release", "--features", "allow-empty-seeds"]
                if os.environ.get("XV_ANDROID_RELAY_SECONDS")
                else []
            ),
        ),
        h / "experimental/flutter_plugin/hidden_volume": native(
            HV, "hidden-volume-ffi", "--release"
        ),
    }
    for plugin, lib in inputs.items():
        dest = plugin / "android/src/main/jniLibs/arm64-v8a"
        dest.mkdir(parents=True, exist_ok=True)
        shutil.copy2(lib, dest / lib.name)
    subprocess.run(
        [
            sys.executable,
            "-c",
            'import sys, xveil_native_deps as n; n.fetch_engine("android"); sys.exit(0 if n.OUTCOMES[-1].got else 1)',
        ],
        env=dict(os.environ, PYTHONPATH=str(work / "scripts")),
        cwd=work,
        check=True,
    )
    subprocess.run(["flutter", "pub", "get", "--offline"], cwd=work, check=True)
    subprocess.run(
        [
            "flutter",
            "build",
            "apk",
            "--debug",
            "--no-pub",
            "--target-platform",
            "android-arm64",
            "-t",
            "lib/android_chat.dart",
        ],
        cwd=work,
        env=dict(os.environ, VEIL_SKIP_CARGO="true"),
        check=True,
    )
    apk = work / "build/app/outputs/flutter-apk/app-debug.apk"
    aapt = Path(os.environ["ANDROID_HOME"]) / "build-tools/36.0.0/aapt"
    if not output(aapt, "dump", "badging", apk).startswith(
        f"package: name='{package}'"
    ):
        raise RuntimeError("Unexpected package ID")
    strip = next(
        Path(os.environ["ANDROID_NDK_HOME"]).glob(
            "toolchains/llvm/prebuilt/*/bin/llvm-strip"
        )
    )
    with zipfile.ZipFile(apk) as bundle:
        for lib in inputs.values():
            expected = work / lib.name
            subprocess.run([strip, "--strip-unneeded", lib, "-o", expected], check=True)
            actual = bundle.extract("lib/arm64-v8a/" + lib.name, work)
            if not filecmp.cmp(expected, actual, shallow=False):
                raise RuntimeError(f"Wrong APK binary for {lib.name}")
    return apk


@contextlib.contextmanager
def host_packages(veil):
    # Flutter also reads package_graph.json next to this override.
    config = ROOT / ".dart_tool/package_config.json"
    packages = json.loads(config.read_bytes())
    for item in packages["packages"]:
        item["rootUri"] = urllib.parse.urljoin(config.as_uri(), item["rootUri"])
        if item["name"] == "veil_flutter":
            item["rootUri"] = (veil / "flutter/veil_flutter").as_uri()
    with tempfile.NamedTemporaryFile(
        mode="w", dir=config.parent, prefix="android-stand-", suffix=".json"
    ) as handle:
        json.dump(packages, handle)
        handle.flush()
        yield handle.name


@contextlib.contextmanager
def local_relay():
    if os.environ.get("XV_ANDROID_NOSTR") != "1" or os.environ.get("XV_CELLULAR_WSS"):
        yield
        return
    image = "scsibug/nostr-rs-relay@sha256:48d54c2d2781577cf3ed2951112f0953dc2c5e7c9d2ea20c64e8c0fa37d16e4d"
    container = output(
        "docker", "run", "--platform", "linux/amd64", "--detach", "--rm",
        "--read-only", "--tmpfs", "/usr/src/app/db:rw,uid=1000,gid=1000,size=64m",
        "-p", "127.0.0.1::8080", image,
    )
    try:
        endpoint = output("docker", "port", container, "8080/tcp")
        if not endpoint.startswith("127.0.0.1:"):
            raise RuntimeError("Unexpected Nostr relay endpoint")
        os.environ["XV_ANDROID_NOSTR_PORT"] = str(int(endpoint.split(":")[1]))
        yield
    finally:
        subprocess.run(["docker", "rm", "-f", container], check=True)


def cellular_endpoint(value):
    if not re.fullmatch(r"wss://[a-z0-9.-]+[.][a-z]+/?", value):
        raise ValueError("Use a single wss://hostname")
    return value.rstrip("/")


def check_cellular():
    route = output("adb", "shell", "ip", "-4", "route", "get", "1.1.1.1")
    if (" dev rmnet" not in route or
            output("adb", "shell", "settings", "get", "global", "wifi_on") != "0"):
        raise RuntimeError("Expected mobile data with Wi-Fi off")


def install_qa(apk):
    # Keep the verified build in its private directory while the operator
    # unlocks the phone. The normal device-side approval still applies.
    if os.environ.get("XV_ANDROID_WAIT_INSTALL") == "1":
        print("QA APK ready. Type install within 10 minutes to send it to the phone.", flush=True)
        if not select.select([sys.stdin], [], [], 600)[0] or sys.stdin.readline().strip() != "install":
            raise SystemExit("Install cancelled before sending the APK")
    subprocess.run(["adb", "install", "-R", "--no-incremental", apk], check=True)


def fresh_identity():
    lib = ctypes.CDLL(os.environ["VEIL_FFI_DYLIB"])
    lib.veil_config_init.argtypes = [ctypes.c_uint32, ctypes.POINTER(ctypes.c_char_p)]
    lib.veil_config_init.restype = ctypes.c_void_p
    lib.veil_free_string.argtypes = [ctypes.c_void_p]
    lib.veil_free_string.restype = None
    error = ctypes.c_char_p()
    ptr = lib.veil_config_init(0, ctypes.byref(error))
    if not ptr:
        raise RuntimeError("Cannot create disposable identity")
    try:
        return ctypes.string_at(ptr)
    finally:
        lib.veil_free_string(ptr)


def next_endpoint(current):
    print("QA ready: enter again, a new wss://hostname, or done (10 min timeout)", flush=True)
    if not select.select([sys.stdin], [], [], 600)[0]:
        return None
    answer = sys.stdin.readline().strip()
    if not answer or answer == "done":
        return None
    return current if answer == "again" else cellular_endpoint(answer)


def stop_qa(package):
    subprocess.run(["adb", "shell", "am", "force-stop", package], check=True)
    if subprocess.run(["adb", "shell", "pidof", package], check=False).returncode != 1:
        raise RuntimeError(f"Cannot confirm shutdown of {package}")


def test_session(package, apk, root, attempt, *, cellular):
    # Only a fresh random QA package installed here may be cleared or removed.
    if not re.fullmatch(r"network[.]veil[.]xveil[.]qa[.]p0[0-9]+", package):
        raise ValueError("Expected disposable QA package")
    repeat = cellular and os.environ.get("XV_ANDROID_SESSION") == "1"
    failed = 0
    install_qa(apk)
    try:
        while True:
            try:
                with tempfile.TemporaryDirectory(dir=root) as work:
                    code = attempt(Path(work))
                    failed = failed or code
            finally:
                stop_qa(package)
            if not repeat:
                break
            if output("adb", "shell", "pm", "clear", package) != "Success":
                raise RuntimeError("Cannot clear disposable QA profile")
            endpoint = next_endpoint(os.environ["XV_CELLULAR_WSS"])
            if endpoint is None:
                break
            os.environ["XV_CELLULAR_WSS"] = endpoint
    finally:
        subprocess.run(["adb", "uninstall", package], check=True)
    if failed:
        raise SystemExit(failed)


def run():
    if len(sys.argv) < 3:
        raise SystemExit(
            "Usage: android_chat_stand.py MAC_LAN_IP|wss://hostname VEIL_DIR [flutter test flags]"
        )
    os.chdir(ROOT)
    os.environ.update(
        TMPDIR="/private/tmp/",
        CARGO_PROFILE_DEV_DEBUG="0",
        CARGO_PROFILE_DEV_INCREMENTAL="false",
    )
    os.environ["ANDROID_SERIAL"] = output("adb", "get-serialno")
    cellular = sys.argv[1].startswith("wss://")
    os.environ.pop("XV_CELLULAR_WSS", None)
    if cellular:
        endpoint = cellular_endpoint(sys.argv[1])
        if any(os.environ.get(key) for key in
               ("XV_ANDROID_RENEW", "XV_ANDROID_RELAY_SECONDS", "XV_ANDROID_HANDOVER")):
            raise ValueError("Cellular mode supports Nostr chat only")
        os.environ.update(XV_CELLULAR_WSS=endpoint, XV_ANDROID_NOSTR="1")
        host = ipaddress.IPv4Address("127.0.0.1")
        check_cellular()
    else:
        host = ipaddress.IPv4Address(sys.argv[1])
        if not any(
            host in ipaddress.ip_network(n)
            for n in ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16")
        ):
            raise SystemExit("Pass the Mac private LAN address")
        route = output("adb", "shell", "ip", "-4", "route", "get", str(host))
        if "dev wlan" not in route or " via " in route:
            raise SystemExit("Connect Android and the Mac to the same Wi-Fi LAN")
    duration = os.environ.get("XV_ANDROID_RELAY_SECONDS")
    nostr = os.environ.get("XV_ANDROID_NOSTR") == "1"
    if os.environ.get("XV_ANDROID_RELAY_BACKGROUND") == "1" and not duration:
        raise SystemExit("Set XV_ANDROID_RELAY_SECONDS for the background relay test")
    if (os.environ.get("XV_ANDROID_RELAY_FREEZE") == "1"
            and os.environ.get("XV_ANDROID_RELAY_BACKGROUND") != "1"):
        raise SystemExit("Set XV_ANDROID_RELAY_BACKGROUND=1 for the freeze test")
    if os.environ.get("XV_ANDROID_RELAY_DOZE") == "1":
        if (os.environ.get("XV_ANDROID_RELAY_BACKGROUND") != "1"
                or os.environ.get("XV_ANDROID_RELAY_FREEZE") == "1"):
            raise SystemExit("Use background mode without freeze for Doze")
        for key, value in [("force", "false"), ("deep", "ACTIVE"), ("charging", "true")]:
            if output("adb", "shell", "cmd", "deviceidle", "get", key) != value:
                raise SystemExit("Requires a powered, active Android test device")
    if os.environ.get("XV_ANDROID_RELAY_REUSE") == "1" and (
        not duration or os.environ.get("XV_ANDROID_RELAY_BACKGROUND") == "1"
    ):
        raise SystemExit("Set XV_ANDROID_RELAY_SECONDS without background for reuse")
    if duration and (nostr or not 30 <= int(duration) <= 480):
        raise SystemExit("Use 30..480 relay seconds without Nostr")
    handover = os.environ.get("XV_ANDROID_HANDOVER") == "1"
    if handover and (nostr or duration):
        raise SystemExit("Handover requires the Android sender without Nostr")
    if not cellular and (nostr or duration or handover):
        phone = ipaddress.IPv4Address(route.split(" src ", 1)[1].split()[0])
        if duration and not any(
            phone in ipaddress.ip_network(net)
            for net in ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16")
        ):
            raise SystemExit("Use a private Android Wi-Fi address")
        os.environ["XV_ANDROID_IP"] = str(phone)
    for key in ["HIDDEN_VOLUME_FFI_DYLIB", "VEIL_FFI_DYLIB"]:
        if not Path(os.environ[key]).is_file():
            raise SystemExit(f"Set {key}")
    veil = Path(sys.argv[2]).resolve()
    subprocess.run(
        [sys.executable, ROOT / "scripts/check_veil_abi.py", "--veil-dir", veil,
         "--recovery", os.environ["VEIL_FFI_DYLIB"]],
        check=True,
    )
    package = "network.veil.xveil.qa.p0" + str(secrets.randbits(64))
    with tempfile.TemporaryDirectory(dir="/private/tmp/", prefix="xvp0-") as tmp:
        apk = build(Path(tmp), veil, package)

        def attempt(work):
            if cellular:
                check_cellular()
                mac = work / "mac.toml"
                mac.write_bytes(fresh_identity())
                os.environ["XV_CELLULAR_IDENTITY"] = str(mac)
                subprocess.run(["adb", "shell", "run-as", package, "mkdir", "-p", "files"], check=True)
                subprocess.run(["adb", "shell", "-T", "run-as", package, "tee", "files/identity"],
                               input=fresh_identity(), stdout=subprocess.DEVNULL, check=True)
            with host_packages(veil) as selected, local_relay():
                test = subprocess.run(
                    [
                        "flutter",
                        "test",
                        "--no-pub",
                        f"--packages={selected}",
                        *sys.argv[3:],
                        "test/android_volunteer_native_test.dart",
                    ],
                    env=dict(os.environ, XV_ANDROID_QA=package, XV_MAC_LAN=str(host)),
                    check=False,
                )
            if test.returncode:
                return test.returncode
            if cellular:
                check_cellular()
            result = output("adb", "shell", "run-as", package, "cat", "files/result")
            if json.loads(result).get("phase") != "passed":
                raise RuntimeError("Android did not complete the exchange")
            return 0

        test_session(package, apk, Path(tmp), attempt, cellular=cellular)


if __name__ == "__main__":
    run()
