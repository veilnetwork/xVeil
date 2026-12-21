"""Run a two-node xVeil test through embedded Yggdrasil-ng on macOS."""
import filecmp
import hashlib
import ipaddress
import os
from pathlib import Path
import select
import shutil
import socket
import subprocess
import sys
import tempfile

from stand_build import guarded_build


def build():
    work = Path(__file__).resolve().parent / "yggdrasil_ng"
    disk = Path("/Volumes/cfb")
    if not disk.is_mount() or disk.stat().st_dev == Path("/").stat().st_dev:
        raise RuntimeError("External Rust target volume unavailable")
    checkout = hashlib.sha256(os.fsencode(work)).hexdigest()[:16]
    target = disk / "target" / ("xveil-ng-" + checkout)
    target.mkdir(exist_ok=True)
    guarded_build(work, target, ["cargo", "build", "--locked"])
    return target / "debug" / "xveil-yggdrasil-stand"


def main(args):
    os.environ.update(TMPDIR="/private/tmp/", CARGO_PROFILE_DEV_DEBUG="0",
                      CARGO_PROFILE_DEV_INCREMENTAL="false")
    with tempfile.TemporaryDirectory(prefix="xv-ng-", dir="/private/tmp/") as scratch:
        built = build()
        # Never execute from a shared Cargo target while a later build may
        # replace the binary on the external volume.
        binary = Path(scratch) / built.name
        shutil.copy(built, binary)
        if not filecmp.cmp(built, binary, shallow=False):
            raise RuntimeError("Stand executable changed during staging")
        run(binary, args)


def run(binary, args):
    with socket.socket(socket.AF_INET6) as reservation:
        reservation.bind(("::1", 0))
        port = str(reservation.getsockname()[1])
        bridge = subprocess.Popen([binary, port], stdin=subprocess.PIPE,
                                  stdout=subprocess.PIPE, text=True)
    try:
        if not select.select([bridge.stdout], [], [], 20)[0]:
            raise RuntimeError("No embedded mesh link")
        ready, left, right, endpoint = bridge.stdout.readline().split()
        if ready != "READY" or left == right or not all(
            ipaddress.IPv6Address(addr) in ipaddress.IPv6Network("200::/8")
            for addr in [left, right]
        ):
            raise RuntimeError("Invalid embedded nodes")
        env = dict(os.environ, XV_YGG_A=left, XV_YGG_B=right,
                   XV_YGG_BRIDGE=endpoint, XV_YGG_PORT=port)
        if not args:
            args = ["--plain-name", "personal cloud sync via Yggdrasil", "-r", "expanded"]
        subprocess.run(["flutter", "test", "--no-pub", *args,
                        "test/yggdrasil_listener_native_test.dart"], env=env, check=True)
    finally:
        try:
            output, _ = bridge.communicate(timeout=10)
        except subprocess.TimeoutExpired:
            bridge.kill()
            bridge.wait()
            raise
    if bridge.returncode:
        raise RuntimeError("Embedded bridge failed")
    label, sent, received = output.split()
    if label != "SENT" or min(int(sent), int(received)) <= 0:
        raise RuntimeError("Missing embedded mesh traffic")
    print(f"Yggdrasil-ng IPv6 bytes A/B {sent}/{received}")


if __name__ == "__main__":
    main(sys.argv[1:])
