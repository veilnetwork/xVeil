"""Verify an incoming connection from a physical Android Wi-Fi peer to a Mac relay."""

import ipaddress
import os
import re
import socket
import socketserver
import subprocess
import sys
import threading
import time


def run():
    host = ipaddress.IPv4Address(sys.argv[1])
    if not any(
        host in ipaddress.ip_network(net)
        for net in ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16")
    ):
        raise SystemExit("Pass the Mac's private LAN IPv4 address")
    device = subprocess.check_output(["adb", "get-serialno"], text=True).strip()
    adb = ["adb", "-s", device, "shell", "-T"]
    route = subprocess.check_output(
        [*adb, "ip", "-4", "route", "get", str(host)], text=True
    )
    match = re.search(r"dev wlan\d+ .*?src ([0-9.]+)", route)
    if not match or " via " in route:
        raise SystemExit("Android needs a direct Wi-Fi route to the Mac")
    peer = ipaddress.IPv4Address(match[1])
    with socket.socket() as reservation:
        reservation.bind((str(host), 0))
        port = reservation.getsockname()[1]
    observed = threading.Event()

    class Android(socketserver.BaseRequestHandler):
        def handle(self):
            with subprocess.Popen(
                [
                    *adb,
                    "nc",
                    "-4",
                    "-w",
                    "5",
                    "-W",
                    "45",
                    "-q",
                    "1",
                    str(host),
                    str(port),
                ],
                stdin=self.request,
                stdout=self.request,
            ) as process:
                try:
                    for _ in range(50):
                        if process.poll() is not None:
                            break
                        rows = subprocess.run(
                            [
                                "lsof",
                                "-nP",
                                "-a",
                                f"-iTCP:{port}",
                                "-sTCP:ESTABLISHED",
                                "-Fn",
                            ],
                            check=False,
                            text=True,
                            stdout=subprocess.PIPE,
                            timeout=3,
                        )
                        if any(
                            row.startswith(f"n{host}:{port}->{peer}:")
                            for row in rows.stdout.splitlines()
                        ):
                            observed.set()
                            break
                        time.sleep(0.1)
                    process.wait(timeout=100)
                finally:
                    if process.poll() is None:
                        process.terminate()

    class Bridge(socketserver.ThreadingTCPServer):
        address_family = socket.AF_INET6

    with Bridge(("::1", 0), Android) as bridge:
        threading.Thread(target=bridge.serve_forever, daemon=True).start()
        try:
            env = dict(
                os.environ,
                TMPDIR="/private/tmp/",
                XV_ANDROID_LAN=str(host),
                XV_ANDROID_PORT=str(port),
                XV_ANDROID_BRIDGE=str(bridge.server_address[1]),
            )
            subprocess.run(
                [
                    "flutter",
                    "test",
                    "--no-pub",
                    *sys.argv[2:],
                    "--plain-name",
                    "single volunteer carries pending chat",
                    "test/volunteer_relay_native_test.dart",
                ],
                env=env,
                check=True,
            )
        finally:
            bridge.shutdown()
    if not observed.is_set():
        raise RuntimeError(
            "No established TCP connection from the Android Wi-Fi address"
        )
    print("Confirmed incoming Android Wi-Fi connection to the volunteer listener")


if __name__ == "__main__":
    run()
