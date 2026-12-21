"""Run a two-node xVeil test through embedded Yggdrasil-ng on macOS."""
import contextlib
import filecmp
import hashlib
import ipaddress
import json
import os
from pathlib import Path
import select
import shutil
import socket
import socketserver
import subprocess
import threading
import sys
import tempfile

from stand_build import guarded_build
from yggdrasil_stand import address, codec_probe, counters, docker


def build(*, test_policy=False):
    work = Path(__file__).resolve().parent / "yggdrasil_ng"
    disk = Path("/Volumes/cfb")
    if not disk.is_mount() or disk.stat().st_dev == Path("/").stat().st_dev:
        raise RuntimeError("External Rust target volume unavailable")
    checkout = hashlib.sha256(os.fsencode(work)).hexdigest()[:16]
    target = disk / "target" / ("xveil-ng-profile-" + checkout)
    target.mkdir(exist_ok=True)
    if test_policy:
        guarded_build(work, target, ["cargo", "test", "--locked", "-p", "xveil-yggdrasil"])
        return
    guarded_build(work, target, ["cargo", "build", "--locked"])
    return target / "debug" / "xveil-yggdrasil-stand"


def main(args):
    os.environ.update(TMPDIR="/private/tmp/", CARGO_PROFILE_DEV_DEBUG="0",
                      CARGO_PROFILE_DEV_INCREMENTAL="false")
    if args == ["--test-policy"]:
        return build(test_policy=True)
    with tempfile.TemporaryDirectory(prefix="xv-ng-", dir="/private/tmp/") as scratch:
        codec_probe(args, scratch)
        built = build()
        profiles = args == ["--profiles"]
        if profiles:
            built = built.with_name("xveil-yggdrasil")
        # Never execute from a shared Cargo target while a later build may
        # replace the binary on the external volume.
        binary = Path(scratch) / built.name
        shutil.copy(built, binary)
        if not filecmp.cmp(built, binary, shallow=False):
            raise RuntimeError("Stand executable changed during staging")
        if profiles:
            if not os.environ.get("VEIL_FFI_DYLIB") or not os.environ.get("XVEIL_HV_DYLIB"):
                raise RuntimeError("Profile stand requires VEIL_FFI_DYLIB and XVEIL_HV_DYLIB")
            env = dict(os.environ, XV_YGG_WORKER_TEST=str(binary))
            subprocess.run(["flutter", "test", "--no-pub", "-r", "expanded",
                            "test/embedded_yggdrasil_native_test.dart"], env=env, check=True)
        else:
            run(binary, args)


def receive(bridge, expected):
    if not select.select([bridge.stdout], [], [], 20)[0]:
        raise RuntimeError(f"No {expected} from embedded mesh")
    line = bridge.stdout.readline().split()
    if not line or line[0] != expected:
        raise RuntimeError(f"Expected {expected} from embedded mesh")
    return line[1:]


def forward(container, sock, target):
    return subprocess.Popen(
        ["docker", "exec", "-i", container, "socat", "STDIO", target],
        stdin=sock, stdout=sock,
    )


@contextlib.contextmanager
def system_link(bridge, container, port):
    # The first socket carries only the Yggdrasil peering protocol. Flutter
    # connections enter the Go node via separate sockets bound to ygg0.
    local = address(container)
    link_port, = receive(bridge, "LINK")
    with socket.create_connection(("::1", int(link_port))) as link:
        peer = forward(container, link, "TCP4:127.0.0.1:9001")
    try:
        remote, = receive(bridge, "READY")
        before = counters(container)

        class Handler(socketserver.BaseRequestHandler):
            def handle(self):
                with forward(container, self.request,
                             f"TCP6:[{remote}]:{port},bind=[{local}]") as conn:
                    conn.wait()

        class Server(socketserver.ThreadingTCPServer):
            address_family = socket.AF_INET6
            daemon_threads = True

        with Server(("::1", 0), Handler) as server:
            worker = threading.Thread(target=server.serve_forever)
            worker.start()
            try:
                yield local, remote, str(server.server_address[1])
            finally:
                server.shutdown()
                worker.join()
        tx, rx = [n - prev for n, prev in zip(counters(container), before)]
        if min(tx, rx) < 1024 or peer.poll() is not None:
            raise RuntimeError("Missing system Yggdrasil traffic or lost peering")
        print(f"System ygg0 TX/RX {tx}/{rx} bytes")
    finally:
        if peer.poll() is None:
            peer.terminate()
        peer.wait(timeout=5)


def run(binary, args):
    mixed = "--mixed" in args
    with contextlib.ExitStack() as stack:
        extra = []
        container = None
        if mixed:
            args.remove("--mixed")
            cfg = json.dumps({"IfName": "ygg0", "MulticastInterfaces": [],
                              "Listen": ["tcp://127.0.0.1:9001"]})
            container = docker("run", "-d", "--network", "none", "--cap-add",
                               "NET_ADMIN", "--device", "/dev/net/tun",
                               "xveil-ygg-stand:local", "sh", "-ec",
                               'echo "$1" | yggdrasil -useconf', "sh", cfg)
            stack.callback(docker, "rm", "-f", container)
            address(container)
            info = json.loads(docker("exec", container, "yggdrasilctl", "-json", "getself"))
            extra = [info["key"]]
            print("System Yggdrasil", info["build_version"], flush=True)
        with socket.socket(socket.AF_INET6) as reservation:
            reservation.bind(("::1", 0))
            port = str(reservation.getsockname()[1])
            bridge = subprocess.Popen([binary, port, *extra], stdin=subprocess.PIPE,
                                      stdout=subprocess.PIPE, text=True)
        exercise(bridge, port, container, args)


def exercise(bridge, port, container, args):
    mixed = container is not None
    try:
        route = (system_link(bridge, container, port) if mixed
                 else contextlib.nullcontext(receive(bridge, "READY")))
        with route as (left, right, endpoint):
            if left == right or not all(
                ipaddress.IPv6Address(addr) in ipaddress.IPv6Network("200::/8")
                for addr in [left, right]
            ):
                raise RuntimeError("Invalid Yggdrasil nodes")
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
    if mixed:
        label, sent = output.split()
        if label != "SENT" or int(sent) < 1024:
            raise RuntimeError("Missing embedded replies")
        return
    label, sent, received = output.split()
    if label != "SENT" or min(int(sent), int(received)) <= 0:
        raise RuntimeError("Missing embedded mesh traffic")
    print(f"Yggdrasil-ng IPv6 bytes A/B {sent}/{received}")


if __name__ == "__main__":
    main(sys.argv[1:])
