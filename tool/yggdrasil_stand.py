"""Run the native chat test over two isolated Yggdrasil nodes on Docker."""

import contextlib
import ipaddress
import json
import os
import socket
import socketserver
import subprocess
import sys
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


def run():
    args = sys.argv[1:]
    volunteer = "--volunteer" in args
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

        # The host runners bind only ::1. Each end has its own stdio link
        # to docker exec. Only the two Yggdrasil interfaces connect the links.
        with socket.socket(socket.AF_INET6) as reservation:
            reservation.bind(("::1", 0))
            port = reservation.getsockname()[1]
        connected = threading.Event()
        bridge_failed = threading.Event()
        before = [counters(node) for node in (a, b)]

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
        env = dict(
            os.environ,
            TMPDIR="/private/tmp/",
            XV_YGG_A=local,
            XV_YGG_B=remote,
            XV_YGG_PORT=str(port),
            XV_YGG_BRIDGE=str(server.server_address[1]),
        )
        subprocess.run(
            [
                "flutter",
                "test",
                "--no-pub",
                *args,
                test,
            ],
            env=env,
            check=True,
        )
        for index, node in enumerate((a, b)):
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
        if not connected.is_set():
            raise RuntimeError("Test did not use the Yggdrasil bridge")


if __name__ == "__main__":
    run()
