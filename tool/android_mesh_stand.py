"""Physical Android ARM64 and macOS workers via a pinned, isolated neighbour over USB and optionally Wi-Fi."""

import argparse
import concurrent.futures
import contextlib
import filecmp
import hashlib
from dataclasses import dataclass, field
import ipaddress
import json
import os
from pathlib import Path
import re
import secrets
import select
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time
import zipfile

from android_chat_stand import install_qa
from yggdrasil_ng_stand import router, receive
from yggdrasil_stand import QueueDiagnostics, codec_probe

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
import android_yggdrasil as mesh
from macos_yggdrasil import compile_worker

ABI = "arm64-v8a"


def run(*args, **kwargs):
    subprocess.run(args, check=True, **kwargs)


def output(*args):
    return subprocess.check_output(args, text=True, timeout=20).strip()


@dataclass
class WifiRoute:
    local: str
    phone: str
    observed: threading.Event = field(default_factory=threading.Event)
    usb_port: int = 0


def wifi_route(local):
    address = ipaddress.IPv4Address(local)
    if not any(address in ipaddress.ip_network(net) for net in
               ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16")):
        raise ValueError("Select the Mac's private LAN IPv4 address")
    route = output("adb", "shell", "ip", "-4", "route", "get", str(address))
    match = re.search(r"dev wlan[0-9]+ .*?src ([0-9.]+)", route)
    if not match or " via " in route:
        raise ValueError("A direct phone Wi-Fi route to the Mac is required")
    return WifiRoute(str(address), str(ipaddress.IPv4Address(match[1])))


def verified_veil_probe(probe):
    path, revision = probe
    repo = Path(path).resolve(strict=True)
    if os.environ.get("XV_ANDROID_NATIVE_ROOT"):
        raise ValueError("Veil probes require the separate external checkout target")
    if (not re.fullmatch(r"[a-f0-9]{40}", revision)
            or output("git", "-C", repo, "rev-parse", "HEAD") != revision
            or output("git", "-C", repo, "status", "--porcelain")):
        raise RuntimeError("Veil probe requires a clean checkout at the specified full revision")
    # Mac runs the xVeil checkout's Dart code. Only compare native changes
    # when both phones and hosts use the very same Flutter bindings.
    pin = output("git", "-C", ROOT, "rev-parse", "HEAD:third_party/veil")
    for path in ("flutter/veil_flutter", "flutter/veil_media"):
        if output("git", "-C", repo, "rev-parse", f"HEAD:{path}") != output(
                "git", "-C", ROOT / "third_party/veil", "rev-parse", f"{pin}:{path}"):
            raise RuntimeError(f"Different Flutter bindings in Veil probe: {path}")
    return repo


def messenger_inputs(app, fixtures, probe=None):
    from android_chat_stand import archive, native, HV
    veil = verified_veil_probe(probe) if probe else ROOT / "third_party/veil"
    target = os.environ.get("XV_ANDROID_NATIVE_ROOT")
    base = Path(target) if target else None
    if base is None:
        for repo in ((HV,) if probe else (veil, HV)):
            pin = output("git", "-C", ROOT, "rev-parse", "HEAD:" + str(repo.relative_to(ROOT)))
            if output("git", "-C", repo, "rev-parse", "HEAD") != pin:
                raise RuntimeError(f"Android dependency differs from the checkout pin: {repo}")
    archive(veil, app / "third_party/veil", "flutter/veil_flutter", "flutter/veil_media")
    archive(HV, app / "third_party/hidden-volume", "experimental/flutter_plugin/hidden_volume")
    archive(ROOT, app, "third_party/video_player_win", "pubspec.lock")
    spec = (ROOT / "pubspec.yaml").read_text().split("\nflutter:\n")[0]
    (app / "pubspec.yaml").write_text(spec + "\nflutter:\n  assets:\n    - phone.toml\n")
    shutil.copy(ROOT / "test/native/fixtures/ratchet_state_identity_0.toml", app / "phone.toml")
    shutil.copy(ROOT / "test/support/stand_services.dart", app / "lib")
    shutil.copy(ROOT / "test/support/mesh_history.dart", app / "lib")
    for fixture in ("mesh_call_media.dart", "mesh_peer_calls.dart", "mesh_room_engine.dart", "phone_room.dart"):
        shutil.copy(ROOT / "test/support" / fixture, app / "lib")
    shutil.copy(fixtures / "discovery.dart", app / "lib")
    shutil.copy(fixtures / "physical_app.dart", app / "lib")
    shutil.copy(ROOT / "tool/stand_tls.dart", app / "lib")
    receiver = (fixtures / "attachment.dart").read_text().replace("../stand_tls.dart", "stand_tls.dart")
    (app / "lib/main.dart").write_text(receiver.replace("../../test/support/", ""))
    inputs = []
    with contextlib.ExitStack() as stack:
        for plugin, lib in [
            ("veil/flutter/veil_flutter",
             native(veil, "veilclient-ffi", "--no-default-features", "--features",
                    "node-embedded", stand_target=base, probe_revision=probe[1] if probe else None,
                    probe_stack=stack)),
            ("hidden-volume/experimental/flutter_plugin/hidden_volume",
             native(HV, "hidden-volume-ffi", "--release", stand_target=base)),
        ]:
            dest = app / "third_party" / plugin / "android/src/main/jniLibs" / ABI
            dest.mkdir(parents=True, exist_ok=True)
            inputs.append(shutil.copy2(lib, dest / lib.name))
    if probe:
        verified_veil_probe(probe)
        print(f"Android Veil probe {probe[1]}", flush=True)
    return inputs


def verify_android_veil(bundle, expected):
    name = f"lib/{ABI}/libveilclient_ffi.so"
    if bundle.namelist().count(name) != 1:
        raise RuntimeError("Expected one Android Veil library")
    with bundle.open(name) as stream:
        digest = hashlib.sha256()
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    actual = digest.hexdigest()
    print(f"Android Veil SHA256 {actual}", flush=True)
    if expected is not None and actual != expected:
        raise RuntimeError("Android Veil differs from the expected SHA256")


def build(work, package, neighbour, host, wifi_target, *, discover=False, physical=False, room=False, stress=False, probe=None, codecs=None):
    app = work / "app"
    run("flutter", "create", "--no-pub", "--platforms", "android",
        "--project-name", "meshprobe", "--org", "network.veil.qa", app)
    (app / "pubspec.yaml").write_text("""name: xveil
publish_to: none
version: 0.0.1+1
environment:
  sdk: '>=3.12.0 <4.0.0'
dependencies:
  flutter:
    sdk: flutter
  meta: any
  path: any
  crypto: any
""")
    # Compile the actual Dart worker client, with only storage substituted.
    shutil.copytree(ROOT / "lib", app / "lib", dirs_exist_ok=True)
    fixtures = ROOT / "tool/mesh_android"
    main = (fixtures / "main.dart").read_text()
    (app / "lib/main.dart").write_text(main.replace("../../test/support/", ""))
    shutil.copy(ROOT / "test/support/fake_setting_storage.dart", app / "lib")
    shutil.copy(fixtures / "wifi.dart", app / "lib")
    inputs = messenger_inputs(app, fixtures, probe) if host is None else []
    module = app / "android/app"
    if room:
        ndk = Path(os.environ["ANDROID_NDK_HOME"]) / "toolchains/llvm/prebuilt/darwin-x86_64/bin"
        probe = module / "src/main/jniLibs" / ABI / "libroom_probe.so"
        probe.parent.mkdir(parents=True, exist_ok=True)
        options = ["-Wall", "-Wextra", "-Werror"]
        if codecs:
            codec_probe(["--codecs"], work)
            options.extend([ROOT / "test/native/yggdrasil_codec_probe.c",
                            "-I", codecs / "include", "-I", codecs / "include/opus",
                            codecs / "lib/libopus.a", codecs / "lib/libvpx.a", "-lm",
                            "-Wl,--no-undefined", "-Wl,--exclude-libs,ALL"])
        else:
            options.append(ROOT / "test/native/phone_room_probe.c")
            host_probe = work / "room.dylib"
            run("clang", "-dynamiclib", *options, "-o", host_probe)
            os.environ["XV_ROOM_RTP"] = str(host_probe)
        run(ndk / "aarch64-linux-android24-clang", "-fPIC", "-shared", *options, "-o", probe)
        inputs.append(probe)
    src = module / "src/main/kotlin/network/veil"
    shutil.copy(fixtures / "MainActivity.kt", src / "qa/meshprobe")
    shutil.copy(ROOT / "android/app/src/main/kotlin/network/veil/xveil/MeshWorker.kt", src)
    for name in ("DefaultNetworkObserver.kt", "DefaultNetworkState.kt"):
        shutil.copy(ROOT / "android/app/src/main/kotlin/network/veil/xveil" / name, src)
    gradle = module / "build.gradle.kts"
    # Exercise the same source-set and extraction settings as the app.
    config = (ROOT / "android/app/build.gradle.kts").read_text()
    start = config.index("    val meshDir = ")
    end = config.index("\n    }", start) + len("\n    }")
    gradle.write_text(gradle.read_text().replace(
        'applicationId = "network.veil.qa.meshprobe"', f'applicationId = "{package}"'
    ).replace("android {", """android {
    packaging.jniLibs.useLegacyPackaging = true
    packaging.jniLibs.keepDebugSymbols += "**/libxveil_yggdrasil.so"
""" + config[start:end], 1))
    os.environ["XVEIL_YGG_UPLINK"] = neighbour
    os.environ["XVEIL_ANDROID_MESH_DIR"] = str(module / "mesh")
    mesh.stage(module / "mesh", [ABI], "release")
    if inputs:
        for name in ("build.gradle.kts", "settings.gradle.kts", "gradle.properties"):
            shutil.copy(ROOT / "android" / name, app / "android")
        os.environ["VEIL_SKIP_CARGO"] = "true"
        gradle.write_text(gradle.read_text().replace(
            'compileOptions {', 'compileOptions {\n        isCoreLibraryDesugaringEnabled = true'
        ).replace(
            '    packaging.jniLibs.useLegacyPackaging = true',
            '    packaging.jniLibs.useLegacyPackaging = true\n' +
            ''.join(f'    packaging.jniLibs.keepDebugSymbols += "**/{lib.name}"\n'
                    for lib in inputs)) + """
dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
}
""")

    run("flutter", "pub", "get", "--offline", cwd=app)
    run("flutter", "build", "apk", "--debug", "--target-platform", "android-arm64",
        "--no-pub", "--dart-define=XVEIL_YGG_UPLINK=" + neighbour,
        *([f"--dart-define=PROBE_PEER=tcp://[{host}]:9000"] if host else []),
        f"--dart-define=PROBE_WIFI={wifi_target}",
        f"--dart-define=PROBE_PHYSICAL={str(physical).lower()}",
        f"--dart-define=PROBE_ROOM={str(room).lower()}",
        f"--dart-define=PROBE_ROOM_CODECS={str(bool(codecs)).lower()}",
        f"--dart-define=PROBE_STRESS={str(stress).lower()}",
        f"--dart-define=PROBE_DISCOVERY={str(discover).lower()}", cwd=app)
    apk = app / "build/app/outputs/flutter-apk/app-debug.apk"
    tools = Path(os.environ["ANDROID_HOME"]) / "build-tools/36.0.0"
    if not output(tools / "aapt", "dump", "badging", apk).startswith(f"package: name='{package}'"):
        raise RuntimeError("Unexpected package")
    run(tools / "apksigner", "verify", apk)
    mesh.verify(apk, module / "mesh", [ABI])
    with zipfile.ZipFile(apk) as bundle:
        expected = os.environ.get("XV_ANDROID_VEIL_SHA256")
        if host is None or expected is not None:
            verify_android_veil(bundle, expected)
        for lib in inputs:
            name = f"lib/{ABI}/{lib.name}"
            if bundle.namelist().count(name) != 1 or bundle.read(name) != lib.read_bytes():
                raise RuntimeError(f"Wrong native input for {name}")
    return apk


@contextlib.contextmanager
def phone(package, apk):
    install_qa(apk)
    try:
        run("adb", "shell", "am", "start", "-n", package + "/network.veil.qa.meshprobe.MainActivity")
        yield
    finally:
        run("adb", "shell", "am", "force-stop", package)
        if subprocess.run(["adb", "shell", "pidof", package]).returncode != 1:
            raise RuntimeError("Android application still running")
        run("adb", "uninstall", package)


def room_stats(lines, index=None):
    # All counters belong to one process. Do not combine cumulative warnings
    # or include identifiers, packet bodies or arbitrary log text in the report.
    queue = QueueDiagnostics()
    result = dict(slow_sends=0, turn_waits=0, max_total_ms=None,
                  max_plan_ms=None, max_turn_ms=None)
    markers = []
    for line in lines:
        if index is not None and "xVeil room queue " in line and len(markers) < 3:
            markers.append(line.split("xVeil room queue ", 1)[1].strip())
        if "LIMIT tx_queue:" in line or "veil::queue_full" in line:
            queue.consume(line)
        if "ipc.send_slow " in line:
            result["slow_sends"] += 1
            fields = (("total_ms", "max_total_ms"), ("plan_ms", "max_plan_ms"))
        elif "ipc.send_turn_wait " in line:
            result["turn_waits"] += 1
            fields = (("ms", "max_turn_ms"),)
        else:
            continue
        for field, key in fields:
            value = re.search(rf"\b{field}=(\d{{1,20}})\b", line)
            if value:
                result[key] = max(result[key] or 0, int(value[1]))
    if index is not None:
        result["complete"] = markers == [f"begin {index}", f"end {index}"]
    return dict(result, drops_at_least=queue.summary()["drops_at_least"],
                invalid_limits=queue.invalid)


def check_room_codecs(work):
    # Check the agreed mode as well as the decoded sequence checks in Dart.
    # An old receiver or a raw RTP run must not count as a codec run.
    def barrier(stage):
        return json.loads((work / f"{stage}-ready").read_text())

    if barrier("active") != ["codecs", "codecs,chat", "codecs"]:
        raise RuntimeError("Missing Opus/VP8 room negotiation")
    ticks = [int(value) for value in barrier("received")]
    reports = barrier("verified")
    if len(ticks) != 3 or len(reports) != 3 or not all(250 <= n <= 65535 for n in ticks):
        raise RuntimeError("Invalid codec room totals")
    for receiver, report in enumerate(reports):
        paths = [
            f"Opus/VP8 {sender}->{receiver} received={n + (n + 1) // 2} missing=0 audio=0 video=0"
            for sender, n in enumerate(ticks) if sender != receiver
        ]
        if report not in (" ".join(paths), " ".join(reversed(paths))):
            raise RuntimeError(f"Incomplete Opus/VP8 decoding for role {receiver}")
    print(f"Decoded six paths: Opus={2 * sum(ticks)} VP8={2 * sum((n + 1) // 2 for n in ticks)}",
          flush=True)


def check_room_queues(reports):
    for index in range(3):
        report = reports.get(index)
        if not report or not report["complete"] or report["invalid_limits"]:
            raise RuntimeError(f"Incomplete room queue diagnostics for role {index}")
        if report["drops_at_least"]:
            raise RuntimeError(f"Room TX queue rejection for role {index}")


@contextlib.contextmanager
def room_output(index, reports=None):
    # Keep the launcher's stdout exclusively for barrier records.
    read, write = os.pipe()

    def monitor():
        with os.fdopen(read, encoding="utf-8", errors="replace") as stream:
            def forward():
                for line in stream:
                    print(line, end="", flush=True)
                    yield line
            report = room_stats(forward(), index)
            if reports is not None:
                reports[index] = report
            print(f"Room queue {index} {json.dumps(report)}", flush=True)

    reader = threading.Thread(target=monitor, daemon=True)
    reader.start()
    try:
        yield write
    finally:
        os.close(write)
        reader.join(timeout=5)
        if reader.is_alive():
            print(f"Room queue {index} unavailable", flush=True)


def phone_stats(package):
    # logcat is a rolling buffer. Restrict reads to this disposable app,
    # discard unrelated lines and never print the raw Android log.
    try:
        pid = output("adb", "shell", "pidof", package)
        if not re.fullmatch(r"[1-9][0-9]*", pid):
            raise ValueError()
        lines = output("adb", "logcat", "-d", "--pid=" + pid, "-v", "raw")
        report = room_stats(lines.splitlines(), 0)
        print(f"Room queue 0 {json.dumps(report)}", flush=True)
        return report
    except (ValueError, subprocess.SubprocessError, OSError):
        print("Room queue 0 unavailable", flush=True)


def room_profiles(work, package, binary, neighbour, launcher=None, reports=None):
    def participant(index):
        with room_output(index, reports) as diagnostics:
            if index == 2 and launcher:
                from room_peer import coordinate
                return coordinate(work, launcher, package, neighbour, diagnostics=diagnostics)
            run("flutter", "test", "--no-pub", "-r", "expanded",
                "--dart-define=XVEIL_YGG_UPLINK=" + neighbour,
                "test/android_room_native_test.dart", cwd=ROOT,
                stdout=diagnostics, stderr=subprocess.STDOUT,
                env=dict(os.environ, XV_MESH_QA=package, XV_MESH_WORKER=str(binary),
                         XV_PHONE_ROOM=str(work), XV_PHONE_ROLE=str(index)))

    # Serialize compilation until the first Flutter process has loaded its
    # native assets. Each receiver needs its own native callback registry.
    with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
        first = pool.submit(participant, 1)
        if launcher:
            # Separate machines have independent Flutter build directories.
            second = pool.submit(participant, 2)
            second.result()
            first.result()
            return
        deadline = time.monotonic() + 70
        while not (work / "invites-1").exists():
            if first.done():
                first.result()
                raise RuntimeError("Caller did not publish its invitation")
            if time.monotonic() >= deadline:
                raise TimeoutError("Caller did not boot")
            time.sleep(.1)
        second = pool.submit(participant, 2)
        first.result()
        second.result()


def process_present(pid):
    return str(pid) in output("adb", "shell", "ps", "-A", "-o", "PID").split()


def transfer(conn, start, end):
    # Local connect may precede mesh TCP. Verify a bounded prefix before
    # sending bulk data, including on the replacement stream after a cut.
    for left, right in ((start, start + 24), (start + 24, end)):
        conn.sendall(bytes((i * 13 + (i >> 17)) & 255 for i in range(left, right)))
        data = bytearray()
        while len(data) < right - left:
            chunk = conn.recv(min(65536, right - left - len(data)))
            if not chunk:
                break
            data.extend(chunk)
        if data != bytes((i * 17 + 3 + (i >> 16)) & 255 for i in range(left, right)):
            raise RuntimeError(f"Wrong response at offset {left}")


def exchange(package, worker, server, host, pause, usb, wifi):
    adb = ["adb", "shell", "run-as", package]

    previous = None

    def wait(stage):
        nonlocal previous
        deadline = time.monotonic() + 45
        while time.monotonic() < deadline:
            status = subprocess.run([*adb, "cat", "files/state"], capture_output=True,
                                    timeout=5, text=True)
            if status.returncode == 0:
                row = json.loads(status.stdout)
                if row["stage"] != previous:
                    previous = row["stage"]
                    print("Phone:", previous, flush=True)
                if previous == "failed":
                    raise RuntimeError((row["at"], row["error"]))
                if previous == stage:
                    return row
            time.sleep(.2)
        raise TimeoutError(stage)

    def host_link(expected):
        if not select.select([worker.stderr], [], [], 30)[0]:
            raise TimeoutError("macOS neighbour transition")
        if worker.stderr.readline().strip() != expected:
            raise RuntimeError("Unexpected macOS neighbour transition")

    host_link(b"UPLINK 1")
    first = wait("ready")
    if not process_present(first["pid"]):
        raise RuntimeError("Missing worker before forced stop")
    run("adb", "shell", "am", "force-stop", package)
    for _ in range(50):
        if not process_present(first["pid"]):
            break
        time.sleep(.1)
    else:
        raise RuntimeError("Worker survived Android force-stop")
    run(*adb, "rm", "files/state")
    run("adb", "shell", "am", "start", "-n", package + "/network.veil.qa.meshprobe.MainActivity")
    ready = wait("ready")
    if ready["address"] == first["address"]:
        raise RuntimeError("Unexpected identity reuse across disposable profiles")
    peer = ipaddress.IPv6Address(ready["address"])
    if peer.packed[0] != 2 or peer == host or ready["dial"] != (peer < host):
        raise RuntimeError("Unexpected mesh address or dial side")
    worker.stdin.write(peer.packed + bytes(16) + bytes([2]) + (9000).to_bytes(2, "big"))
    worker.stdin.flush()
    port, = receive(worker, b"LISTEN" if peer < host else b"DIAL")
    print("Dial side:", "Android" if peer < host else "macOS", flush=True)

    def connect():
        server.settimeout(30)
        conn = (server.accept()[0] if peer < host else
                socket.create_connection(("::1", int(port)), timeout=15))
        conn.settimeout(25)
        return conn

    cut = 256 * 1024
    count = 1024 * 1024 + 17
    run(*adb, "touch", "files/go")
    with connect() as conn:
        transfer(conn, 0, cut)
        wait("partial")
        interrupted = time.monotonic()
        pause.touch()
        wait("offline")
        if wifi:
            usb.close()
            if wifi.observed.is_set():
                raise RuntimeError("Wi-Fi path active before cut")
            run(*adb, "touch", "files/switch")
            wait("bridged")
        else:
            host_link(b"UPLINK 0")
        pause.unlink()
        if not wifi:
            host_link(b"UPLINK 1")
        else:
            # Leave the old socket open until the previously reachable
            # peer is known offline by its own TCP stack.
            conn.settimeout(40)
        try:
            if conn.recv(1):
                raise RuntimeError("Retired stream still supplied data")
        except ConnectionResetError:
            pass
    if wifi and select.select([worker.stderr], [], [], 0)[0]:
        raise RuntimeError("The Mac lost its independent neighbour")
    restored = wait("restored")
    if restored["pid"] != ready["pid"] or restored["address"] != ready["address"]:
        raise RuntimeError("Worker or address changed during outage")
    if wifi and not wifi.observed.is_set():
        raise RuntimeError("Missing connection from selected phone over Wi-Fi")
    print(f"Stream retired and route restored in {time.monotonic() - interrupted:.1f}s", flush=True)
    run(*adb, "touch", "files/resume")
    with connect() as conn:
        transfer(conn, cut, count)
        wait("sent")
        run(*adb, "touch", "files/close")
        done = wait("passed")
        if (done["pid"] != ready["pid"] or process_present(ready["pid"]) or
                process_present(done["reopenedPid"])):
            raise RuntimeError("Worker shutdown not confirmed")
    print(f"Verified {count} bytes each way, cut at {cut}, resumed over "
          f"{'Wi-Fi' if wifi else 'USB'} and verified worker exit", flush=True)


def main():
    os.environ.update(TMPDIR="/private/tmp/", CARGO_PROFILE_DEV_DEBUG="0",
                      CARGO_PROFILE_DEV_INCREMENTAL="false", CARGO_PROFILE_DEV_STRIP="symbols",
                      CARGO_PROFILE_RELEASE_STRIP="symbols")
    os.environ["ANDROID_SERIAL"] = output("adb", "get-serialno")
    if output("adb", "shell", "getprop", "ro.product.cpu.abi") != ABI:
        raise RuntimeError("Select one Android ARM64 test phone")
    parser = argparse.ArgumentParser()
    parser.add_argument("--wifi", help="Mac private IPv4 address for USB to Wi-Fi handover")
    parser.add_argument("--veil-probe", nargs=2, metavar=("DIR", "REVISION"),
                        help="Build Android Veil from a clean checkout with matching Flutter bindings")
    scenario = parser.add_mutually_exclusive_group()
    scenario.add_argument("--history", dest="cloud", action="store_const", const="history",
                          help="Verify history, contact, read state, preferences and call journal across restart")
    scenario.add_argument("--devices", dest="cloud", action="store_const", const="devices",
                          help="Restart Android with device preferences and retire its delegated key")
    scenario.add_argument("--cloud-pressure", dest="cloud", action="store_const", const="pressure",
                          help="Restart offline with 256 queued fragments and retry a refused cloud pull")
    scenario.add_argument("--cloud-restart", dest="cloud", action="store_const", const="restart",
                          help="Force-stop Android with a queued cloud edit and restart offline")
    scenario.add_argument("--cloud", dest="cloud", action="store_const", const="1", help="Run linked device cloud sync")
    scenario.add_argument("--attachment", action="store_true", help="Run the Veil attachment queue")
    scenario.add_argument("--physical", action="store_true",
                          help="Toggle phone Wi-Fi off and on during a Nostr-discovered attachment (requires SIM)")
    scenario.add_argument("--discover", action="store_true", help="Negotiate the attachment path over Nostr")
    scenario.add_argument("--calls", action="store_true", help="Discover via Nostr, video over USB and reverse voice over Wi-Fi")
    scenario.add_argument("--live-call", action="store_true", help="Switch to Wi-Fi during the active video call")
    scenario.add_argument("--room", action="store_true", help="Three-way video over Wi-Fi with two Mac profiles")
    parser.add_argument("--room-chat", action="store_true", help="Post group messages during --room media")
    parser.add_argument("--room-codecs", type=Path, metavar="ARM64_PREFIX",
                        help="Encode and decode Opus/VP8 on Android and both desktop profiles")
    parser.add_argument("--room-stress", action="store_true", help="Use increasing RTP sizes with --room")
    parser.add_argument("--room-pressure", action="store_true",
                        help="Apply group video budgets and report pressure during --room-stress")
    parser.add_argument("--strict-queues", action="store_true",
                        help="Require complete room logs and no observed TX rejection on any role")
    parser.add_argument("--room-peer", type=Path, help="Local launcher for a remote second desktop role")
    args = parser.parse_args()
    os.environ.pop("XV_RTP_PROBE", None)
    os.environ.pop("XV_ROOM_RTP", None)
    if args.room_codecs:
        if not args.room or not args.room_chat or args.room_stress:
            parser.error("--room-codecs requires --room --room-chat without --room-stress")
        args.room_codecs = args.room_codecs.resolve()
        for lib in ("libopus.a", "libvpx.a"):
            if not (args.room_codecs / "lib" / lib).is_file():
                parser.error(f"Missing Android ARM64 archive {lib}")
    if args.room_peer:
        if not args.room or not args.room_peer.is_file() or not os.access(args.room_peer, os.X_OK):
            parser.error("--room-peer requires --room and an executable launcher")
        args.room_peer = args.room_peer.resolve()
    if args.strict_queues and not args.room:
        parser.error("--strict-queues requires --room")
    if args.room_chat and not args.room:
        parser.error("--room-chat requires --room")
    if args.room_pressure and not args.room_stress:
        parser.error("--room-pressure requires --room-stress")
    if args.room_stress and not args.room:
        parser.error("--room-stress requires --room")
    discover = args.discover or args.physical or args.calls or args.live_call
    messenger = args.attachment or discover or args.cloud or args.room
    if args.veil_probe:
        if not messenger:
            parser.error("--veil-probe requires a messenger scenario")
        verified_veil_probe(args.veil_probe)
    if messenger and not args.wifi:
        parser.error("Messenger test requires --wifi")
    wifi = wifi_route(args.wifi) if args.wifi else None
    package = "network.veil.qa.meshprobe" + str(secrets.randbits(64))
    binary, _ = compile_worker("arm64", "debug")
    with tempfile.TemporaryDirectory(dir="/private/tmp/") as scratch, contextlib.ExitStack() as resources:
        work = Path(scratch)
        staged = work / binary.name
        shutil.copy(binary, staged)
        if not filecmp.cmp(binary, staged, shallow=False):
            raise RuntimeError("Stand executable changed during staging")
        binary = staged
        neighbour = resources.enter_context(router(work / "pause", wifi=wifi))
        port, pin = neighbour.split(":")[1].split("#")
        if wifi:
            port = wifi.usb_port
        if args.room:
            os.environ["XV_ROOM_PRESSURE"] = str(args.room_pressure).lower()
            os.environ["XV_ROOM_CHAT"] = str(args.room_chat).lower()
            os.environ["XV_ROOM_STRESS"] = str(args.room_stress).lower()
            apk = build(work, package, f"{wifi.local}:{port}#{pin}", None, "",
                        room=True, stress=args.room_stress, probe=args.veil_probe,
                        codecs=args.room_codecs)
            with phone(package, apk):
                reports = {}
                try:
                    room_profiles(work, package, binary, neighbour, args.room_peer, reports)
                finally:
                    reports[0] = phone_stats(package)
                if args.room_codecs:
                    check_room_codecs(work)
                if args.strict_queues:
                    check_room_queues(reports)
                if not wifi.observed.is_set():
                    raise RuntimeError("Missing Wi-Fi uplink from the phone")
            return
        remote = 0 if args.physical else int(output("adb", "reverse", "tcp:0", f"tcp:{port}"))
        usb = resources.enter_context(contextlib.ExitStack())
        def remove_reverse():
            if any(row.split()[-2:] == [f"tcp:{remote}", f"tcp:{port}"]
                   for row in output("adb", "reverse", "--list").splitlines()):
                run("adb", "reverse", "--remove", f"tcp:{remote}")
        if not args.physical:
            usb.callback(remove_reverse)
        if messenger:
            address = f"{wifi.local}:{port}" if args.physical else f"127.0.0.1:{remote}"
            apk = build(work, package, f"{address}#{pin}", None, f"{wifi.local}:{port}",
                        discover=discover, physical=args.physical, probe=args.veil_probe)
            if args.physical:
                # The scenario starts on Wi-Fi. Restore it even on a Flutter crash.
                resources.callback(run, "adb", "shell", "svc", "wifi", "enable")
            if discover:
                from android_chat_stand import local_relay
                os.environ.update(XV_ANDROID_NOSTR="1", XV_ANDROID_IP=wifi.phone)
                resources.enter_context(local_relay())
            with phone(package, apk):
                run("flutter", "test", "--no-pub", "-r", "expanded",
                    "--dart-define=XVEIL_YGG_UPLINK=" + neighbour,
                    "test/android_mesh_native_test.dart", cwd=ROOT,
                    env=dict(os.environ, XV_MESH_QA=package, XV_MESH_WORKER=str(binary),
                             XV_MESH_PHYSICAL="1" if args.physical else "0",
                             XV_MESH_CLOUD=args.cloud or "0",
                             XV_MESH_CALLS="live" if args.live_call else "1" if args.calls else "0",
                             XV_MESH_DISCOVERY=wifi.local if discover else "",
                             XV_MESH_USB=str(remote), XV_MESH_PAUSE=str(work / "pause")))
                if not wifi.observed.is_set():
                    raise RuntimeError("Missing connection from selected phone over Wi-Fi")
            return
        server = resources.enter_context(socket.socket(socket.AF_INET6))
        server.bind(("::1", 0))
        server.listen()
        worker = resources.enter_context(subprocess.Popen(
            [binary, neighbour], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            stderr=subprocess.PIPE, bufsize=0))
        resources.callback(worker.stdin.close)
        worker.stdin.write(secrets.token_bytes(32) + server.getsockname()[1].to_bytes(2, "big"))
        worker.stdin.flush()
        _, address = receive(worker, b"XVEIL4")
        host = ipaddress.IPv6Address(address.decode())
        apk = build(work, package, f"127.0.0.1:{remote}#{pin}", host,
                    f"{wifi.local}:{port}" if wifi else "")
        with phone(package, apk):
            exchange(package, worker, server, host, work / "pause", usb, wifi)


if __name__ == "__main__":
    main()
