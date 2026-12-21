"""Physical Android ARM64 and macOS workers via a pinned, isolated USB neighbour."""

import contextlib
import ipaddress
import json
import os
from pathlib import Path
import secrets
import select
import shutil
import socket
import subprocess
import sys
import tempfile
import time

from yggdrasil_ng_stand import router, receive

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
import android_yggdrasil as mesh
from macos_yggdrasil import compile_worker

ABI = "arm64-v8a"


def run(*args, **kwargs):
    subprocess.run(args, check=True, **kwargs)


def output(*args):
    return subprocess.check_output(args, text=True, timeout=20).strip()


def build(work, package, neighbour, host):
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
    module = app / "android/app"
    src = module / "src/main/kotlin/network/veil"
    shutil.copy(fixtures / "MainActivity.kt", src / "qa/meshprobe")
    shutil.copy(ROOT / "android/app/src/main/kotlin/network/veil/xveil/MeshWorker.kt", src)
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
    run("flutter", "pub", "get", "--offline", cwd=app)
    run("flutter", "build", "apk", "--debug", "--target-platform", "android-arm64",
        "--no-pub", "--dart-define=XVEIL_YGG_UPLINK=" + neighbour,
        f"--dart-define=PROBE_PEER=tcp://[{host}]:9000", cwd=app)
    apk = app / "build/app/outputs/flutter-apk/app-debug.apk"
    tools = Path(os.environ["ANDROID_HOME"]) / "build-tools/36.0.0"
    if not output(tools / "aapt", "dump", "badging", apk).startswith(f"package: name='{package}'"):
        raise RuntimeError("Unexpected package")
    run(tools / "apksigner", "verify", apk)
    mesh.verify(apk, module / "mesh", [ABI])
    return apk


@contextlib.contextmanager
def phone(package, apk):
    run("adb", "install", "-R", "--no-incremental", apk)
    try:
        run("adb", "shell", "am", "start", "-n", package + "/network.veil.qa.meshprobe.MainActivity")
        yield
    finally:
        run("adb", "shell", "am", "force-stop", package)
        if subprocess.run(["adb", "shell", "pidof", package]).returncode != 1:
            raise RuntimeError("Android application still running")
        run("adb", "uninstall", package)


def process_present(pid):
    return str(pid) in output("adb", "shell", "ps", "-A", "-o", "PID").split()


def exchange(package, worker, server, host, pause):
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
    pause.touch()
    wait("offline")
    host_link(b"UPLINK 0")
    pause.unlink()
    host_link(b"UPLINK 1")
    if wait("restored")["pid"] != ready["pid"]:
        raise RuntimeError("Worker restarted during outage")
    peer = ipaddress.IPv6Address(ready["address"])
    if peer.packed[0] != 2 or peer == host or ready["dial"] != (peer < host):
        raise RuntimeError("Unexpected mesh address or dial side")
    worker.stdin.write(peer.packed + bytes(16) + bytes([2]) + (9000).to_bytes(2, "big"))
    worker.stdin.flush()
    port, = receive(worker, b"LISTEN" if peer < host else b"DIAL")
    run(*adb, "touch", "files/go")
    server.settimeout(30)
    with (server.accept()[0] if peer < host else
          socket.create_connection(("::1", int(port)), timeout=15)) as conn:
        conn.settimeout(25)
        count = 1024 * 1024 + 17
        conn.sendall(bytes((i * 13 + (i >> 17)) & 255 for i in range(count)))
        data = bytearray()
        while len(data) < count:
            chunk = conn.recv(65536)
            if not chunk:
                break
            data.extend(chunk)
        if data != bytes((i * 17 + 3) & 255 for i in range(count)):
            raise RuntimeError("Wrong response")
        wait("sent")
        run(*adb, "touch", "files/close")
        done = wait("passed")
        if done["pid"] != ready["pid"] or process_present(ready["pid"]):
            raise RuntimeError("Worker shutdown not confirmed")
    print(f"Verified {count} bytes each way and worker exit", flush=True)


def main():
    os.environ.update(TMPDIR="/private/tmp/", CARGO_PROFILE_DEV_DEBUG="0",
                      CARGO_PROFILE_DEV_INCREMENTAL="false", CARGO_PROFILE_DEV_STRIP="symbols",
                      CARGO_PROFILE_RELEASE_STRIP="symbols")
    if output("adb", "shell", "getprop", "ro.product.cpu.abi") != ABI:
        raise RuntimeError("Select one Android ARM64 test phone")
    package = "network.veil.qa.meshprobe" + str(secrets.randbits(64))
    binary, _ = compile_worker("arm64", "debug")
    with tempfile.TemporaryDirectory(dir="/private/tmp/") as scratch, contextlib.ExitStack() as resources:
        work = Path(scratch)
        neighbour = resources.enter_context(router(work / "pause"))
        port, pin = neighbour.split(":")[1].split("#")
        remote = int(output("adb", "reverse", "tcp:0", f"tcp:{port}"))
        resources.callback(run, "adb", "reverse", "--remove", f"tcp:{remote}")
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
        apk = build(work, package, f"127.0.0.1:{remote}#{pin}", host)
        with phone(package, apk):
            exchange(package, worker, server, host, work / "pause")


if __name__ == "__main__":
    main()
