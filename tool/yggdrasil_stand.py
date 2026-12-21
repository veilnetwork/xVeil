"""Run the native chat test over two or three isolated Yggdrasil nodes on Docker."""

import concurrent.futures
import contextlib
import ipaddress
import json
import os
from pathlib import Path
import shlex
import socket
import socketserver
import subprocess
import sys
import tempfile
import threading
import time
import uuid


def docker(*args):
    return subprocess.check_output(["docker", *args], text=True, timeout=30).strip()


def address(container):
    for _ in range(50):
        interfaces = json.loads(docker("exec", container, "ip", "-j", "-6", "addr"))
        for interface in interfaces:
            if interface["ifname"] == "ygg0":
                for addr in interface["addr_info"]:
                    ip = ipaddress.IPv6Address(addr["local"])
                    if ip.packed[0] == 2:
                        return str(ip)
        time.sleep(0.1)
    raise RuntimeError("Missing Yggdrasil node address")


def counters(container):
    raw = docker(
        "exec",
        container,
        "cat",
        "/sys/class/net/ygg0/statistics/tx_bytes",
        "/sys/class/net/ygg0/statistics/rx_bytes",
    )
    return tuple(map(int, raw.split()))


def sustained_calls(args, supported):
    os.environ.pop("XV_SUSTAIN_CALLS", None)
    if "--sustain" in args:
        if not supported or "--codecs" not in args:
            raise SystemExit("--sustain requires --codecs with --call, --triangle-video or --ng --auto [--three]")
        args.remove("--sustain")
        os.environ["XV_SUSTAIN_CALLS"] = "1"


def codec_probe(args, directory):
    if "--codecs" not in args:
        return
    args.remove("--codecs")
    probe = Path(directory) / "yggdrasil_codec_probe.dylib"
    flags = subprocess.check_output(
        ["pkg-config", "--cflags", "--libs", "opus", "vpx"], text=True
    )
    subprocess.run(["clang", "-dynamiclib", "-Wall", "-Wextra", "-Werror",
                    "test/native/yggdrasil_codec_probe.c", "-o", probe,
                    *shlex.split(flags)], check=True)
    os.environ["XV_RTP_PROBE"] = str(probe)


def three_participants(command, env, directory):
    def participant(role):
        settings = dict(env, XV_YGG_ROLE=role)
        subprocess.run(command, env=settings, check=True)

    with concurrent.futures.ThreadPoolExecutor(max_workers=3) as pool:
        # Flutter assembles native assets in a shared build
        # directory. Start the next compiler only once the
        # preceding runner has loaded them and opened its node.
        jobs = []
        for role in "ABC":
            job = pool.submit(participant, role)
            jobs.append(job)
            deadline = time.monotonic() + 60
            while not (Path(directory) / f"invite-{role}").exists():
                if job.done():
                    job.result()
                    raise RuntimeError(f"No invite from runner {role}")
                if time.monotonic() > deadline:
                    raise TimeoutError(f"Runner {role} did not start")
                time.sleep(0.1)
        for job in jobs:
            job.result()


def run():
    args = sys.argv[1:]
    direct = (os.environ.get("XV_NOSTR_COLD_CALL") == "1" and
              "Nostr negotiates a direct Yggdrasil session" in args)
    sustained_calls(args, direct or "--triangle-video" in args)
    scenarios = {
        "--triangle": "room",
        "--triangle-video": "room",
        "--directory": "directory",
        "--attachment": "attachment",
        "--attachment-restart": "attachment",
        "--attachment-revoke": "attachment",
    }
    selected = [flag for flag in scenarios if flag in args]
    if len(selected) > 1:
        raise SystemExit("Choose a single scenario")
    triangle = bool(selected)
    if triangle:
        args.remove(selected[0])
        args.extend(["--plain-name", "three-way Yggdrasil " + scenarios[selected[0]]])
    volunteer = "--volunteer" in args
    if volunteer and triangle:
        raise SystemExit("Choose a single scenario")
    if volunteer:
        args.remove("--volunteer")
    test = (
        "test/volunteer_relay_native_test.dart"
        if volunteer
        else "test/yggdrasil_listener_native_test.dart"
    )
    for key in ("VEIL_FFI_DYLIB", "HIDDEN_VOLUME_FFI_DYLIB"):
        if not os.environ.get(key):
            raise SystemExit(f"Set {key} before starting the stand")
    image = "xveil-ygg-stand:local"
    name = "xv-ygg-" + uuid.uuid4().hex[:12]
    with contextlib.ExitStack() as stack:
        if "--codecs" in args:
            codec_probe(args, stack.enter_context(tempfile.TemporaryDirectory(dir="/private/tmp/")))
        docker("network", "create", "--internal", name)
        stack.callback(docker, "network", "rm", name)

        def start(suffix, peers):
            container = name + suffix
            config = json.dumps(
                {
                    "IfName": "ygg0",
                    "MulticastInterfaces": [],
                    "Peers": peers,
                    "Listen": [] if peers else ["tcp://0.0.0.0:9001"],
                }
            )
            docker(
                "run",
                "-d",
                "--name",
                container,
                "--network",
                name,
                "--cap-add",
                "NET_ADMIN",
                "--device",
                "/dev/net/tun",
                image,
                "sh",
                "-ec",
                'echo "$1" | yggdrasil -useconf',
                "sh",
                config,
            )
            stack.callback(docker, "rm", "-f", container)
            return container, address(container)

        b, remote = start("-b", [])
        ip = docker(
            "inspect",
            "-f",
            "{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}",
            b,
        )
        a, local = start("-a", [f"tcp://{ip}:9001"])
        docker("exec", a, "ping", "-6", "-I", "ygg0", "-c", "5", "-W", "2", remote)
        print("Isolated Yggdrasil peers reachable via ygg0", flush=True)

        nodes = [(a, local), (b, remote)]
        if triangle:
            c, third = start("-c", [f"tcp://{ip}:9001"])
            for destination in (remote, local):
                for attempt in range(5):
                    try:
                        docker("exec", c, "ping", "-6", "-I", "ygg0", "-c", "2", "-W", "2", destination)
                        break
                    except subprocess.CalledProcessError:
                        if attempt == 4:
                            raise
                        time.sleep(0.5)
            nodes.append((c, third))
        before = [counters(node) for node, _ in nodes]
        bridge_failed = threading.Event()
        connections = []

        # Host listeners bind only ::1. Each pair gets independent stdio
        # links joined exclusively by its two Yggdrasil interfaces.
        def bridge(source, destination, port):
            a, local = source
            b, remote = destination
            connected = threading.Event()
            connections.append(connected)

            class Bridge(socketserver.BaseRequestHandler):
                def handle(self):
                    try:
                        target = socket.create_connection(("::1", port), timeout=5)
                    except ConnectionRefusedError:
                        # A retired volunteer or stopped direct recipient can
                        # still get redials. Pass the refusal back to the caller.
                        if not connected.is_set():
                            raise
                        print("Yggdrasil redial refused by stopped listener", flush=True)
                        return
                    with target:
                        target.settimeout(None)

                        def link(container, sock, *args):
                            return subprocess.Popen(
                                ["docker", "exec", "-i", container, "socat", *args],
                                stdin=sock,
                                stdout=sock,
                            )

                        with link(
                            b,
                            target,
                            f"TCP6-LISTEN:{port},bind=[{remote}],reuseaddr",
                            "STDIO",
                        ) as receiver:
                            try:
                                for _ in range(30):
                                    if docker(
                                        "exec", b, "ss", "-Hln6t", "sport", "=", str(port)
                                    ):
                                        break
                                    time.sleep(0.05)
                                else:
                                    raise RuntimeError("Yggdrasil receiver did not bind")
                                with link(
                                    a,
                                    self.request,
                                    "STDIO",
                                    f"TCP6:[{remote}]:{port},bind=[{local}]",
                                ) as sender:
                                    connected.set()
                                    try:
                                        sender.wait(timeout=180)
                                    finally:
                                        if sender.poll() is None:
                                            sender.terminate()
                            finally:
                                if receiver.poll() is None:
                                    receiver.terminate()

            class Server(socketserver.ThreadingTCPServer):
                address_family = socket.AF_INET6
                daemon_threads = True

                def handle_error(self, request, client_address):
                    bridge_failed.set()
                    super().handle_error(request, client_address)

            server = stack.enter_context(Server(("::1", 0), Bridge))
            threading.Thread(target=server.serve_forever, daemon=True).start()
            stack.callback(server.shutdown)
            return server.server_address[1]

        env = dict(os.environ, TMPDIR="/private/tmp/")
        for key in ("XV_YGG_C", "XV_YGG_TRIANGLE"):
            env.pop(key, None)
        for key, (_, addr) in zip("ABC", nodes):
            env["XV_YGG_" + key] = addr
        # Each runner listens for its predecessor. Reserve distinct host
        # ports until all bridge servers are bound.
        links = [(0, 1), (1, 2), (2, 0)] if triangle else [(0, 1)]
        with contextlib.ExitStack() as reservations:
            for src, dst in links:
                sock = reservations.enter_context(socket.socket(socket.AF_INET6))
                sock.bind(("::1", 0))
                port = sock.getsockname()[1]
                endpoint = bridge(nodes[src], nodes[dst], port)
                suffix = "_" + "ABC"[dst] if triangle else ""
                env["XV_YGG_PORT" + suffix] = str(port)
                env["XV_YGG_BRIDGE" + suffix] = str(endpoint)
        command = ["flutter", "test", "--no-pub", *args, test]
        if triangle:
            env["XV_YGG_ATTACHMENT_MODE"] = selected[0]
            env["XV_YGG_ROOM_VIDEO"] = "1" if selected[0] == "--triangle-video" else "0"
            # Native receive callbacks are indexed by sender per process.
            # Two recipients of the same sender need separate processes.
            with tempfile.TemporaryDirectory(dir="/private/tmp/") as directory:
                env["XV_YGG_TRIANGLE"] = directory
                three_participants(command, env, directory)
        else:
            subprocess.run(command, env=env, check=True)
        for index, (node, _) in enumerate(nodes):
            tx, rx = counters(node)
            tx -= before[index][0]
            rx -= before[index][1]
            print(f"ygg0 peer {index + 1} exchanged {tx} TX and {rx} RX bytes")
            if min(tx, rx) < 1024:
                raise RuntimeError(
                    "Insufficient traffic on Yggdrasil after the reachability check"
                )
        if bridge_failed.is_set():
            raise RuntimeError("Yggdrasil bridge worker failed")
        if not all(event.is_set() for event in connections):
            raise RuntimeError("Test did not use the Yggdrasil bridge")


if __name__ == "__main__":
    run()
