"""Carry both native clients' volunteer links through isolated double NAT."""

import contextlib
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


def inside(node, *args):
    return docker("exec", node, *args)


def address(node, net):
    data = json.loads(docker("inspect", node))[0]
    return data["NetworkSettings"]["Networks"][net]["IPAddress"]


def packets(node, chain, table="filter"):
    rows = inside(node, "iptables", "-t", table, "-nvxL", chain).splitlines()[2:]
    return [tuple(map(int, row.split()[:2])) for row in rows]


@contextlib.contextmanager
def pipe(node, sock, *args):
    with subprocess.Popen(
        ["docker", "exec", "-i", node, "socat", *args], stdin=sock, stdout=sock
    ) as process:
        try:
            yield process
        finally:
            if process.poll() is None:
                process.terminate()


class Server(socketserver.ThreadingTCPServer):
    address_family = socket.AF_INET6
    # server_close waits for handlers before results are checked.
    daemon_threads = False


def bridge(stack, client, relay, wan, public, port, local, failed):
    # Both ends of the native FFI test bind only ::1. Docker stdio carries
    # bytes to the edges. All traffic between the edges must traverse NAT.
    class Handler(socketserver.BaseRequestHandler):
        def handle(self):
            try:
                self.transfer()
            except Exception:
                failed.set()
                raise

        def transfer(self):
            with socket.create_connection(("::1", local), timeout=5) as target:
                target.settimeout(None)
                with pipe(
                    relay,
                    target,
                    f"TCP4-LISTEN:{port},bind={wan},range={public}/32,reuseaddr",
                    "STDIO",
                ) as receiver:
                    for _ in range(50):
                        if receiver.poll() is not None:
                            raise RuntimeError("Volunteer adapter exited early")
                        if inside(relay, "ss", "-Hln4t", "sport", "=", str(port)):
                            break
                        time.sleep(0.05)
                    else:
                        raise RuntimeError("Volunteer adapter did not bind")
                    with pipe(
                        client, self.request, "STDIO", f"TCP4:{wan}:{port}"
                    ) as sender:
                        if sender.wait(timeout=150) != 0:
                            raise RuntimeError("Client adapter failed")

    server = stack.enter_context(Server(("::1", 0), Handler))
    threading.Thread(target=server.serve_forever, daemon=True).start()
    stack.callback(server.shutdown)
    return str(server.server_address[1])


def run():
    args = sys.argv[1:]
    case = "single volunteer carries pending chat"
    partition = "--partition" in args
    if partition:
        args.remove("--partition")
        case = "two isolated volunteers merge"
    for key in ("VEIL_FFI_DYLIB", "HIDDEN_VOLUME_FFI_DYLIB"):
        if not os.environ.get(key):
            raise SystemExit(f"Set {key} before starting the stand")
    name = "xv-nat-" + uuid.uuid4().hex[:10]
    with contextlib.ExitStack() as stack:

        def network(suffix, *args):
            net = name + suffix
            docker("network", "create", "--internal", *args, net)
            stack.callback(docker, "network", "rm", net)
            return net

        def start(suffix, net, uplink=None):
            node = name + suffix
            opts = ["--sysctl", "net.ipv4.ip_forward=1"] if uplink else []
            docker(
                "run",
                "-d",
                "--network",
                net,
                "--name",
                node,
                "--cap-add",
                "NET_ADMIN",
                *opts,
                "xveil-nat-stand:local",
            )
            stack.callback(docker, "rm", "-f", node)
            if uplink:
                docker("network", "connect", uplink, node)
            return node

        transit = network("-transit", "--subnet", "100.100.96.0/24")
        outside = network("-outside")
        carrier = start("-carrier", transit, outside)
        relay = start("-relay", outside)
        wan = address(relay, outside)
        public = address(carrier, outside)
        gateway = address(carrier, transit)
        inside(carrier, "iptables", "-P", "FORWARD", "DROP")

        def translate(node, source, translated):
            post = ["iptables", "-t", "nat", "-A", "POSTROUTING"]
            inside(
                node,
                *post,
                "-s",
                source,
                "-d",
                wan,
                "-j",
                "SNAT",
                "--to-source",
                translated,
            )

        inside(relay, "ip", "route", "add", "100.100.96.0/24", "via", public)
        clients = []
        for label in ("a", "b"):
            lan = network("-lan-" + label)
            edge = start("-home-" + label, lan, transit)
            client = start("-client-" + label, lan)
            clients.append(client)
            shared = address(edge, transit)
            inside(client, "ip", "route", "add", wan, "via", address(edge, lan))
            inside(edge, "ip", "route", "add", wan, "via", gateway)
            translate(edge, address(client, lan), shared)
            translate(carrier, shared, public)

            # Four counters per subscriber. Only the return path of an
            # established TCP connection is admitted from the relay side.
            def rule(*args):
                inside(carrier, "iptables", "-A", "FORWARD", *args)

            rule("-s", shared, "-d", wan, "-p", "udp", "-j", "DROP")
            inbound = [
                "-s",
                wan,
                "-d",
                shared,
                "-p",
                "tcp",
                "-m",
                "conntrack",
                "--ctstate",
            ]
            rule(*inbound, "NEW", "-j", "DROP")
            rule("-s", shared, "-d", wan, "-p", "tcp", "-j", "ACCEPT")
            rule(*inbound, "ESTABLISHED", "-j", "ACCEPT")
            inside(
                client,
                "sh",
                "-ec",
                'echo probe | socat -u STDIO "UDP4:$1:6881"',
                "sh",
                wan,
            )
            inside(
                relay,
                "sh",
                "-ec",
                'if socat -u /dev/null "TCP4:$1:9200,connect-timeout=1" 2>/dev/null; then exit 1; fi',
                "sh",
                shared,
            )
        before = packets(carrier, "FORWARD")
        if len(before) != 8 or any(before[i][0] == 0 for i in (0, 1, 4, 5)):
            raise RuntimeError(f"UDP or unsolicited TCP did not hit DROP: {before}")
        print(
            f"Both subscribers reached UDP and inbound TCP DROP rules: {before}",
            flush=True,
        )

        with socket.socket(socket.AF_INET6) as reservation:
            reservation.bind(("::1", 0))
            local = reservation.getsockname()[1]
        failed = threading.Event()
        with contextlib.ExitStack() as adapters:
            ports = [
                bridge(adapters, c, relay, wan, public, 9300 + i, local, failed)
                for i, c in enumerate(clients)
            ]
            env = dict(
                os.environ,
                TMPDIR="/private/tmp/",
                XV_NAT_A=ports[0],
                XV_NAT_B=ports[1],
                XV_NAT_RELAY_PORT=str(local),
            )
            subprocess.run(
                [
                    "flutter",
                    "test",
                    "--no-pub",
                    *args,
                    "--plain-name",
                    case,
                    "test/volunteer_relay_native_test.dart",
                ],
                env=env,
                check=True,
            )
        after = packets(carrier, "FORWARD")
        if failed.is_set() or any(
            after[i][1] - before[i][1] < 1024 for i in (2, 3, 6, 7)
        ):
            raise RuntimeError(
                f"Missing bidirectional traffic through double NAT: {after}"
            )
        # POSTROUTING counts the first packet of each translated flow.
        flows = packets(carrier, "POSTROUTING", "nat")[-2:]
        minimum = 2 if partition else 1
        if len(flows) != 2 or flows[0][0] < minimum or flows[1][0] < 1:
            raise RuntimeError(f"Missing carrier NAT mappings: {flows}")
        print(f"Translated flows per subscriber: {flows[0][0]}, {flows[1][0]}")
        print(f"Two subscribers via {public}, packet/byte counts: {after}")


if __name__ == "__main__":
    run()
