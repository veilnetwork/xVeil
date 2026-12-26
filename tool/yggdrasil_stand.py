"""Run the native chat test over two or three isolated Yggdrasil nodes on Docker."""

from collections import Counter
import concurrent.futures
import contextlib
import hashlib
import ipaddress
import json
import os
from pathlib import Path
import re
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
    os.environ.pop("XV_ROOM_SOAK", None)
    if "--soak" in args:
        if not supported or os.environ.get("XV_WEBRTC_ROOM") != "1":
            raise SystemExit("--soak requires a three-profile --webrtc room")
        args.remove("--soak")
        os.environ["XV_ROOM_SOAK"] = "1"
        if "--sustain" not in args:
            args.append("--sustain")
    if "--sustain" in args:
        if not supported or ("--codecs" not in args and "XV_WEBRTC_ROOM" not in os.environ):
            raise SystemExit("--sustain requires --codecs for calls or --webrtc for video rooms")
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


class QueueDiagnostics:
    """One Veil process. Count observed handoffs, never infer delivery."""

    RECORD_LIMIT = 20_000

    def __init__(self, sustained=False):
        # The SDK caps metadata at 20,000 observations per process.
        # A sustained room alone sends up to 13,500 realtime packets
        # per participant, each observed at least twice on a healthy path.
        self.kinds = ("7",) if sustained else ("6", "7")
        self.attempts = Counter()
        self.attempt_phase = {}
        self.phase_attempts = {}
        self.admissions = Counter()
        self.source_waits = Counter()
        self.source_admissions = Counter()
        self.direct_outcomes = Counter()
        self.direct_windows = Counter()
        self.credit_fallbacks = Counter()
        self.phase = "startup"
        self.shared_room_receipts = Counter()
        self.phase_outcomes = {}
        self.phase_timeouts = {}
        self.late_admissions = 0
        self.after_one_second = 0
        self.timeout_sizes = Counter()
        self.full_by_phase = {}
        self.full_records = 0
        self.drop_reports = {}
        self.drops_floor = 0
        self.records = 0
        self.invalid = 0

    def consume(self, line):
        if "Packet room phase " in line:
            marker = re.fullmatch(
                r"(?:Shell: )?Packet room phase (full|partial|restored|idle|resumed|listener-setup|"
                r"audio-gap|after-repair|isolating|reconnecting|rejoined|leaving|draining|follow-up)", line.strip())
            if marker:
                self.phase = marker[1]
                return False
        if "WebRTC phase " in line:
            marker = re.fullmatch(
                r"(?:Shell: )?WebRTC phase (connected|isolating|reconnecting|recovered|relay|relay-gone|leaving|draining|follow-up)",
                line.strip())
            if marker:
                self.phase = marker[1]
                return False
        # _CallSignalDecision.roomReceiptShared, from the Dart event log.
        if line.rstrip().endswith("xVeil[call-ack]: decision=18"):
            self.shared_room_receipts[self.phase] += 1
            return False
        if "veil::credit_fallback" in line:
            # One result per fallback. A resumed direct submission has
            # its own direct_admission row; never count it twice there.
            match = re.search(
                r"relay=(Accepted|TimedOut|Missing|Rejected) "
                r"retry=(?:None|Some\((Accepted|TimedOut|Missing|Rejected)\))\s*$",
                line)
            if not match or (match[2] and match[1] != "Missing"):
                self.invalid += 1
            else:
                self.credit_fallbacks[(match[1], match[2])] += 1
            return True
        if "veil::direct_admission" in line:
            match = re.search(
                r"outcome=(Accepted|TimedOut|Missing|Rejected) polled=(true|false) "
                r"bytes=(\d{1,10}) budget_us=(\d{1,10}) elapsed_us=(\d{1,20})\b", line)
            if not match:
                self.invalid += 1
                return True
            outcome, polled, size, budget, elapsed = match.groups()
            stage = "polled" if polled == "true" else "before_poll"
            self.direct_outcomes[f"{outcome}_{stage}"] += 1
            # Completion in this process's log, independent of submission time.
            self.phase_outcomes.setdefault(self.phase, Counter())[outcome] += 1
            if outcome == "TimedOut":
                self.phase_timeouts.setdefault(self.phase, Counter())[size] += 1
            window = {250_000: "250ms", 1_000_000: "1s", 2_000_000: "2s"}.get(int(budget), "other")
            self.direct_windows[f"{window}_{outcome}"] += 1
            if outcome == "Accepted" and int(budget) > 250_000 and int(elapsed) > 250_000:
                self.late_admissions += 1
                if int(budget) > 1_000_000 and int(elapsed) > 1_000_000:
                    self.after_one_second += 1
            if outcome == "TimedOut" and stage == "polled":
                self.timeout_sizes[f"{window}_{size}"] += 1
            return True
        if "veil::queue_full" in line:
            # One rejected submission. The registry also contributes to
            # cumulative warnings, so never add these two counters together.
            match = re.search(
                r"veil::queue_full\] path=(single|broadcast) priority=([0-9]{1,3}) "
                r"kind=(unknown|[0-9]{1,3}/[0-9]{1,5})$", line.rstrip())
            if not match:
                self.invalid += 1
                return True
            path, priority, kind = match.groups()
            if int(priority) > 255 or (kind != "unknown" and
                                       any(int(n) > bound for n, bound in
                                           zip(kind.split("/"), (255, 65535)))):
                self.invalid += 1
                return True
            self.full_records += 1
            if self.full_records <= self.RECORD_LIMIT:
                self.full_by_phase.setdefault(self.phase, Counter())[
                    f"{path}_p{priority}_{kind}"] += 1
            return True
        if "LIMIT tx_queue:" in line:
            match = re.search(r"LIMIT tx_queue: (\d{1,20}) frames dropped", line)
            if not match:
                # Debug logs carry the same cumulative counter on every
                # drop, including those between throttled warnings.
                match = re.search(
                    r"LIMIT tx_queue: session TX channel FULL .* total_drops (\d{1,20})\)",
                    line)
            if match:
                # Cumulative high-water marks observed in this phase.
                # Throttled warnings cannot locate each individual drop.
                total = int(match[1])
                self.drop_reports[self.phase] = max(self.drop_reports.get(self.phase, 0), total)
                self.drops_floor = max(self.drops_floor, total)
            else:
                self.invalid += 1
            return True
        if "veil::frame_metadata" not in line:
            return False
        self.records += 1
        fields = dict(re.findall(r"(\w+)=(\S+)", line))
        try:
            via = fields["via"]
            key = (fields["type"], fields["dst"], fields["frame"])
            if (fields["family"] != "4" or key[0] not in self.kinds
                    or not re.fullmatch(r"[a-f0-9]{8}", key[1])
                    or not re.fullmatch(r"[a-f0-9]{16}", key[2])):
                raise ValueError()
            if via in ("tx_registry", "source_wait"):
                self.attempts[key] += 1
                self.phase_attempts.setdefault(self.phase, Counter())["4/" + key[0]] += 1
                if self.attempt_phase.setdefault(key, self.phase) != self.phase:
                    self.attempt_phase[key] = "multiple"
                if via == "source_wait":
                    self.source_waits[key] += 1
            elif via == "source_admitted":
                self.source_admissions[key] += 1
            elif via == "writer_admitted":
                self.admissions[key] += 1
        except (KeyError, ValueError):
            self.invalid += 1
        return True

    def summary(self):
        # Repeated identical submissions need distinct writer observations.
        matched = self.attempts & self.admissions
        # A writer can admit after a phase boundary. Attribute unmatched
        # attempts only if all identical submissions share a phase.
        unmatched = {}
        for key, count in (self.attempts - matched).items():
            phase = self.attempt_phase[key]
            unmatched.setdefault(phase, Counter())["4/" + key[0]] += count
        # A registry rejection and its cumulative warning can describe the
        # same drop. Sparse warnings can also miss trailing rejections.
        result = dict(drops_at_least=max(self.drops_floor, self.full_records),
                      records=self.records,
                      shared_room_receipts=dict(self.shared_room_receipts),
                      attempts_by_phase=self.phase_attempts,
                      unmatched_by_phase=unmatched,
                      cumulative_drop_reports=self.drop_reports,
                      registry_full_by_phase=self.full_by_phase,
                      source_wait_attempts=sum(self.source_waits.values()),
                      source_wait_matched=sum((self.source_waits & self.source_admissions).values()),
                      direct_outcomes=dict(self.direct_outcomes),
                      direct_windows=dict(self.direct_windows),
                      credit_fallbacks={
                          f"relay_{hop}_retry_{retry or 'none'}": count
                          for (hop, retry), count in self.credit_fallbacks.items()},
                      direct_by_phase=self.phase_outcomes,
                      top_timeout_bytes_by_phase={
                          phase: dict(counts.most_common(5))
                          for phase, counts in self.phase_timeouts.items()},
                      accepted_after_250ms=self.late_admissions,
                      accepted_after_1s=self.after_one_second,
                      top_polled_timeout_bytes=dict(self.timeout_sizes.most_common(5)),
                      invalid=self.invalid, limit_reached=max(
                          self.records, self.full_records, sum(self.direct_outcomes.values()),
                          sum(self.credit_fallbacks.values())) >= self.RECORD_LIMIT)
        for kind in self.kinds:
            result["4/" + kind] = {
                name: sum(n for key, n in counts.items() if key[0] == kind)
                for name, counts in (("attempts", self.attempts), ("matched", matched))
            }
        return result


def trace_participant(command, settings, role):
    stats = QueueDiagnostics(settings.get("XV_SUSTAIN_CALLS") == "1")
    settings["VEIL_DIAG_FRAME_METADATA"] = ",".join("4/" + k for k in stats.kinds)
    settings["VEIL_DIAG_DIRECT_ADMISSION"] = "1"
    settings["VEIL_DIAG_QUEUE_FULL"] = "1"
    with subprocess.Popen(command, env=settings, stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT, text=True, errors="replace") as child:
        for line in child.stdout:
            if not stats.consume(line):
                print(line, end="", flush=True)
    summary = stats.summary()
    summary["runner_exit"] = child.returncode
    print(f"Queue {role} {json.dumps(summary)}", flush=True)
    if child.returncode:
        raise subprocess.CalledProcessError(child.returncode, command)
    if (stats.invalid or summary["limit_reached"] or
            any(not summary["4/" + k]["attempts"] for k in stats.kinds)):
        raise RuntimeError(f"Incomplete frame diagnostics for {role}")
    if settings.get("XV_YGG_QUEUE_DIAGNOSTICS") == "strict" and summary["drops_at_least"]:
        raise RuntimeError(f"TX queue rejected at least {summary['drops_at_least']} "
                           f"frames for {role}")


def three_participants(command, env, directory, *, third_command=None):
    def participant(role):
        cmd = third_command if role == "C" and third_command else command
        settings = dict(env, XV_YGG_ROLE=role)
        if settings.get("XV_YGG_QUEUE_DIAGNOSTICS") in ("1", "strict"):
            return trace_participant(cmd, settings, role)
        subprocess.run(cmd, env=settings, check=True)

    with concurrent.futures.ThreadPoolExecutor(max_workers=3) as pool:
        # Flutter assembles native assets in a shared build
        # directory. Start the next compiler only once the
        # preceding runner has loaded them and opened its node.
        jobs = {}
        for role in "ABC":
            job = pool.submit(participant, role)
            jobs[role] = job
            deadline = time.monotonic() + 60
            while not (Path(directory) / f"invite-{role}").exists():
                if job.done():
                    job.result()
                    raise RuntimeError(f"No invite from runner {role}")
                if time.monotonic() > deadline:
                    raise TimeoutError(f"Runner {role} did not start")
                time.sleep(0.1)
        # A strict queue failure can coexist with a failed application test
        # on another peer. Keep each role visible without logging its command.
        failures = []
        for role, job in jobs.items():
            try:
                job.result()
            except subprocess.CalledProcessError as error:
                failures.append(f"{role}: exit {error.returncode}")
            except RuntimeError as error:
                failures.append(f"{role}: {error}")
        if failures:
            raise RuntimeError("Room failures: " + ", ".join(failures))


def webrtc_room(args, required):
    os.environ.pop("XV_WEBRTC_ROOM", None)
    os.environ.pop("XV_ROOM_BACKLOG", None)
    for flag, key in (("--room-idle", "XV_ROOM_IDLE"), ("--room-repair", "XV_ROOM_REPAIR")):
        os.environ.pop(key, None)
        if flag in args:
            incompatible = {"--webrtc", "--codecs", "--room-outage", "--sustain"}
            if not required.issubset(args) or incompatible.intersection(args):
                raise SystemExit(f"{flag} requires a three-profile video room with packet fixtures")
            args.remove(flag)
            os.environ[key] = "1"
    if "--room-backlog" in args:
        if not {"--webrtc", "--room-outage"}.issubset(args):
            raise SystemExit("--room-backlog requires --webrtc --room-outage")
        args.remove("--room-backlog")
        os.environ["XV_ROOM_BACKLOG"] = "1"
    if "--webrtc" not in args:
        return
    args.remove("--webrtc")
    if not required.issubset(args) or "--codecs" in args:
        raise SystemExit("--webrtc requires a standalone three-profile video room")
    lib = Path(os.environ.get("VEIL_MEDIA_DYLIB", ""))
    if sys.platform != "darwin" or not lib.is_absolute() or not lib.is_file():
        raise SystemExit("--webrtc requires an absolute VEIL_MEDIA_DYLIB on macOS")
    data = lib.read_bytes()
    media = Path(__file__).resolve().parents[1] / "third_party/veil/flutter/veil_media"
    source = subprocess.check_output(
        [sys.executable, media / "source_provenance.py", "--source", media / "src"],
        text=True).strip()
    record = Path(str(lib) + ".provenance")
    if not record.is_file() or record.read_text().splitlines() != [
        "sha256: " + hashlib.sha256(data).hexdigest(), "media-source-sha256: " + source
    ] or not all(key in data for key in (b"XVEIL_E2E_SYNTHETIC_MEDIA", b"VEIL_MEDIA_TEST_VIDEO")):
        raise SystemExit("Rebuild VEIL_MEDIA_DYLIB from this checkout with VEIL_MEDIA_TEST_HOOKS=1")
    os.environ.pop("VEIL_MEDIA_USE_PLATFORM_ADM", None)
    os.environ.update(XV_WEBRTC_ROOM="1", XVEIL_E2E_SYNTHETIC_MEDIA="1",
                      VEIL_MEDIA_TEST_VIDEO="1")


def system_room_relay(args):
    if "--return-relay" not in args:
        return False
    if not {"--triangle-video", "--webrtc"}.issubset(args):
        raise SystemExit("--return-relay requires --triangle-video --webrtc")
    args.remove("--return-relay")
    return True


def run():
    args = sys.argv[1:]
    return_relay = system_room_relay(args)
    webrtc_room(args, {"--triangle-video"})
    direct = (os.environ.get("XV_NOSTR_COLD_CALL") == "1" and
              "Nostr negotiates a direct Yggdrasil session" in args)
    outage = "--room-outage" in args
    if outage:
        args.remove("--room-outage")
        if "--triangle-video" not in args or ("--codecs" not in args and "XV_WEBRTC_ROOM" not in os.environ):
            raise SystemExit("--room-outage requires --triangle-video with --codecs or --webrtc")
    sustained_calls(args, direct or "--triangle-video" in args)
    scenarios = {
        "--triangle": "room",
        "--triangle-video": "room",
        "--directory": "directory",
        "--attachment": "attachment",
        "--attachment-restart": "attachment",
        "--attachment-revoke": "attachment",
        "--attachment-legacy-restart": "attachment",
        "--attachment-legacy-revoke": "attachment",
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
        # Sustained Flutter tests have a six-minute deadline. A three-minute
        # bridge lifetime would cut every link during the last media window.
        bridge_timeout = 360 if os.environ.get("XV_SUSTAIN_CALLS") == "1" else 180
        if os.environ.get("XV_ROOM_SOAK") == "1":
            bridge_timeout = 40 * 60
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
                                        sender.wait(timeout=bridge_timeout)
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
            env["XV_YGG_RETURN_RELAY"] = "1" if return_relay else "0"
            env["XV_YGG_ROOM_OUTAGE"] = "1" if outage else "0"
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
