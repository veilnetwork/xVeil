"""Run xVeil profile tests through embedded Yggdrasil-ng on macOS."""
import contextlib
import filecmp
import hashlib
import ipaddress
import json
import math
import os
from pathlib import Path
import secrets
import select
import shutil
import socket
import socketserver
import subprocess
import threading
import sys
import tempfile
import time

from stand_build import guarded_build
from yggdrasil_stand import address, codec_probe, counters, docker, sustained_calls, three_participants, webrtc_room


def build(*, test_policy=False, probe=False):
    work = Path(__file__).resolve().parent / "yggdrasil_ng"
    disk = Path("/Volumes/cfb")
    if not disk.is_mount() or disk.stat().st_dev == Path("/").stat().st_dev:
        raise RuntimeError("External Rust target volume unavailable")
    checkout = hashlib.sha256(os.fsencode(work)).hexdigest()[:16]
    target = disk / "target" / ("xveil-ng-profile-" + checkout)
    if probe:
        target = target.with_name(target.name + "-probe")
    target.mkdir(exist_ok=True)
    if test_policy:
        guarded_build(work, target, ["cargo", "test", "--locked", "-p", "xveil-yggdrasil"])
        return
    flags = ["--features", "stand-probe"] if probe else []
    guarded_build(work, target, ["cargo", "build", "--locked", *flags])
    return target / "debug" / "xveil-yggdrasil-stand"


def main(args):
    webrtc_room(args, {"--auto", "--three"})
    os.environ.update(TMPDIR="/private/tmp/", CARGO_PROFILE_DEV_DEBUG="0",
                      CARGO_PROFILE_DEV_INCREMENTAL="false")
    if args == ["--test-policy"]:
        return build(test_policy=True)
    with tempfile.TemporaryDirectory(prefix="xv-ng-", dir="/private/tmp/") as scratch:
        handover = "--handover" in args
        long_outage = "--long-outage" in args
        if long_outage:
            if not handover:
                raise ValueError("--long-outage requires --handover")
            args.remove("--long-outage")
        trace = handover and "--probe" in args
        if trace:
            args.remove("--probe")
            if "--bundle" in args:
                raise ValueError("Handover probes require a stand build")
        if handover:
            args.remove("--handover")
            if args != ["--auto"] and not (len(args) == 3 and args[:2] == ["--auto", "--bundle"]):
                raise ValueError("--handover requires --auto with optional --bundle PATH")
        lock = "--lock" in args
        if lock:
            args.remove("--lock")
            if args != ["--auto"] and not (len(args) == 3 and args[:2] == ["--auto", "--bundle"]):
                raise ValueError("--lock requires --auto with optional --bundle PATH")
        cold_file = "--file" in args
        if cold_file:
            args.remove("--file")
            if "--auto" not in args or {
                "--three", "--devices", "--linked", "--sustain", "--codecs"
            }.intersection(args):
                raise ValueError("--file requires two automatic contact profiles")
        sustained_calls(args, "--auto" in args and
                        not {"--devices", "--linked"}.intersection(args))
        outage = "--room-outage" in args
        if outage:
            args.remove("--room-outage")
            if "--three" not in args or ("--codecs" not in args and "XV_WEBRTC_ROOM" not in os.environ):
                raise ValueError("--room-outage requires --auto --three with --codecs or --webrtc")
        codec_probe(args, scratch)
        room = "--three" in args
        quic_pair = "--quic-pair" in args
        if quic_pair:
            args.remove("--quic-pair")
            if not room or os.environ.get("XV_WEBRTC_ROOM") != "1":
                raise ValueError("--quic-pair requires --auto --three --webrtc")
        return_relay = "--return-relay" in args
        if return_relay:
            args.remove("--return-relay")
            if not room or os.environ.get("XV_WEBRTC_ROOM") != "1":
                raise ValueError("--return-relay requires --auto --three --webrtc")
        if room:
            args.remove("--three")
        linked = "--linked" in args
        devices = linked or "--devices" in args
        if devices:
            if room or (linked and "--devices" in args):
                raise ValueError("Choose only one of --three, --devices and --linked")
            args.remove("--linked" if linked else "--devices")
        bundle = len(args) == 3 and args[:2] == ["--auto", "--bundle"]
        auto = bundle or args == ["--auto"]
        if (room or devices) and not auto:
            raise ValueError("--three, --devices and --linked require --auto with optional --bundle PATH")
        # Every automatic pair exchanges signed offers over the local relay.
        # Room and lock runs return before starting that exchange.
        if auto and not (room or lock):
            port = os.environ.get("XVEIL_NOSTR_STAND_PORT", "")
            if not (port.isascii() and port.isdecimal() and len(port) <= 5 and 1 <= int(port) <= 65535):
                raise ValueError("Start the pair with bash tool/nostr_stand.sh --ng --auto and the same options")
        restart_listener = args[:1] == ["--restart-listener"]
        restart = restart_listener or args[:1] == ["--restart-dialer"]
        probe_mode = None
        # Repeat on the ordinary binary too. STATUS requests on the probe
        # can change timing on the surviving worker.
        repeat_plain = restart and args[1:] == ["--repeat"]
        if restart and args[1:] and not repeat_plain:
            modes = {
                ("--probe", "--repeat"): "repeat",
                ("--probe", "--fixed"): "fixed",
                ("--probe", "--cached"): "cached",
                ("--probe", "--abrupt"): "abrupt",
                ("--probe", "--pending"): "pending",
                ("--probe", "--live"): "live",
                ("--probe", "--live", "--move"): "live-move",
                ("--probe", "--live", "--late"): "live-late",
                ("--probe", "--reroute"): "reroute",
                ("--probe", "--move"): "move",
                ("--probe", "--move", "--late"): "late-move",
            }
            if not restart_listener:
                modes.update({
                    ("--probe",): "maximum",
                    ("--probe", "--short"): "short",
                    ("--probe", "--cold-map"): "cold-map",
                })
            probe_mode = modes.get(tuple(args[1:]))
            if probe_mode is None:
                raise ValueError(f"Unknown probe mode for {args[0]}")
        probe = probe_mode is not None
        backoff = args == ["--retry-backoff"]
        retry = backoff or args == ["--retry-uplink"]
        profiles = auto or restart or retry or args == ["--profiles"]
        if bundle:
            app = Path(args[2]).resolve(strict=True)
            if app.name != "xveil.app":
                raise ValueError("Expected a signed xveil.app")
            subprocess.run(["codesign", "--verify", "--deep", "--strict", app], check=True)
            binary = app / "Contents/Helpers/xveil-yggdrasil"
            if binary.resolve(strict=True) != binary or not os.access(binary, os.X_OK):
                raise ValueError("Missing or redirected worker")
            subprocess.run([sys.executable, "-B", "scripts/check_macos_native_load.py", app],
                           check=True)
            libs = app / "Contents/Frameworks"
            os.environ.update(VEIL_FFI_DYLIB=str(libs / "libveilclient_ffi.dylib"),
                              XVEIL_HV_DYLIB=str(libs / "libhidden_volume_ffi.dylib"))
        else:
            built = build(probe=probe or trace)
            if profiles:
                built = built.with_name("xveil-yggdrasil")
            # Never execute from a shared Cargo target while a later build may
            # replace the binary on the external volume.
            binary = Path(scratch) / built.name
            shutil.copy(built, binary)
            if not filecmp.cmp(built, binary, shallow=False):
                raise RuntimeError("Stand executable changed during staging")
        if retry:
            retry_uplink(binary, Path(scratch) / "disconnect", backoff=backoff)
            return
        if restart:
            with router(Path(scratch) / "pause", restart=True) as (neighbour, ports):
                restart_worker(binary, neighbour, probe_mode, restart_listener,
                               repeat_plain=repeat_plain, ports=ports)
            return
        if profiles:
            if not os.environ.get("VEIL_FFI_DYLIB") or not os.environ.get("XVEIL_HV_DYLIB"):
                raise RuntimeError("Profile stand requires VEIL_FFI_DYLIB and XVEIL_HV_DYLIB")
            env = dict(os.environ, XV_YGG_WORKER_TEST=str(binary))
            # A stale room or device role must not select a different test.
            env.pop("XV_NG_ROOM", None)
            env["XV_NG_ROOM_OUTAGE"] = "1" if outage else "0"
            env["XV_NG_RETURN_RELAY"] = "1" if return_relay else "0"
            env["XV_NG_QUIC_PAIR"] = "1" if quic_pair else "0"
            env.pop("XV_NG_DEVICES", None)
            env["XV_NG_HANDOVER"] = "1" if handover else "0"
            env["XV_NG_LONG_OUTAGE"] = "1" if long_outage else "0"
            env["XV_NG_TRACE"] = "1" if trace else "0"
            env["XV_NG_FILE"] = "1" if cold_file else "0"
            if bundle:
                env["XV_YGG_BUNDLE_HOST"] = str(app / "Contents/MacOS/xveil")
            with contextlib.ExitStack() as stack:
                command = ["flutter", "test", "--no-pub", "-r", "expanded"]
                if auto:
                    pause = Path(scratch) / "disconnect"
                    env["XV_YGG_DISCONNECT"] = str(pause)
                    neighbour = stack.enter_context(router(pause, split_room=outage))
                    if outage:
                        neighbour, third_neighbour = neighbour
                    command.append("--dart-define=XVEIL_YGG_UPLINK=" + neighbour)
                    env["XV_YGG_AUTO"] = "1"
                command.append("test/embedded_yggdrasil_lock_test.dart" if lock else
                               "test/embedded_yggdrasil_native_test.dart")
                if devices:
                    env["XV_NG_DEVICES"] = "linked" if linked else "1"
                if room:
                    env["XV_NG_ROOM"] = scratch
                    third = None
                    if outage:
                        third = [arg.replace(neighbour, third_neighbour) for arg in command]
                    three_participants(command, env, scratch, third_command=third)
                else:
                    subprocess.run(command, env=env, check=True)
        else:
            run(binary, args)


def receive(bridge, expected):
    if not select.select([bridge.stdout], [], [], 20)[0]:
        raise RuntimeError(f"No {expected} from embedded mesh")
    line = bridge.stdout.readline().split()
    if not line or line[0] != expected:
        raise RuntimeError(f"Expected {expected} from embedded mesh")
    return line[1:]


def retry_uplink(binary, pause, *, backoff=False):
    """Restore the neighbour with or without a local network change."""
    refused = threading.Semaphore(0)
    pause.touch()
    with router(pause, on_refused=refused.release) as neighbour, subprocess.Popen(
        [binary, neighbour], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
        stderr=subprocess.PIPE, bufsize=0,
    ) as child, contextlib.closing(child.stdin):
        child.stdin.write(secrets.token_bytes(32) + (9000).to_bytes(2, "big"))
        receive(child, b"XVEIL4")
        # Before the sixth connection, uncapped backoff would sleep 32 s.
        for _ in range(5 if backoff else 3):
            if not refused.acquire(timeout=25 if backoff else 12):
                raise RuntimeError("Missing neighbour retry")
        if backoff:
            started = time.monotonic()
            pause.unlink()
            if (not select.select([child.stderr], [], [], 25)[0]
                    or child.stderr.readline() != b"UPLINK 1\n"):
                raise RuntimeError("Missing automatic recovery after five refusals")
            elapsed = time.monotonic() - started
            print(f"Uplink after five refusals without wake: {elapsed:.2f}s", flush=True)
            return
        # Give the failed handshake time to return to its reconnect loop.
        time.sleep(0.25)
        hint = bytes(32) + bytes([4, 0, 0])
        # A normal worker must not expose the diagnostic build's query.
        for bad in [bytes([1]) + hint[1:], hint[:-1] + bytes([1]),
                    bytes(32) + bytes([5, 0, 0]),
                    bytes(32) + bytes([7, 0, 0]),
                    ipaddress.IPv6Address("201::1").packed + bytes(16)
                    + bytes([6]) + (9000).to_bytes(2, "big")]:
            child.stdin.write(bad)
            if receive(child, b"REJECT") != [b"0"]:
                raise RuntimeError("Unexpected retry payload accepted")
        pause.unlink()
        started = time.monotonic()
        child.stdin.write(hint)
        if receive(child, b"RETRY") != [b"0"]:
            raise RuntimeError("Missing retry acknowledgement")
        if (not select.select([child.stderr], [], [], 3)[0]
                or child.stderr.readline() != b"UPLINK 1\n"):
            raise RuntimeError("Pinned neighbour still unavailable after wake")
        elapsed = time.monotonic() - started
        if elapsed >= 3:
            raise RuntimeError("Missed the network-change wake")
        print(f"Uplink after three refusals: {elapsed:.2f}s", flush=True)


def require_cached(path, age, minimum_age, *, initial=False, allow_absent=False):
    """Check the last known coordinates and the survivor's session clock."""
    allowed = (b"first",) if initial else ((b"same", b"absent") if allow_absent else (b"same",))
    if path not in allowed or age == b"absent":
        raise RuntimeError("Missing cached route or previous mesh session")
    try:
        current = float(age)
    except ValueError as error:
        raise RuntimeError("Invalid mesh session age") from error
    if not math.isfinite(current) or current < minimum_age:
        raise RuntimeError("Previous mesh session did not survive the outage")
    return current


def require_pending_write(previous, current, stream):
    # A keepalive alone, or a connection retired before relaunch, would
    # exercise a different recovery path.
    if current - previous < 2:
        raise RuntimeError("No outstanding multi-packet transfer")
    if select.select([stream], [], [], 0)[0]:
        raise RuntimeError("Old stream readable or closed before relaunch")


def check_restarts(samples, *, include_launch):
    """Report the full series before failing on any slow recovery."""
    if len(samples) != 5:
        raise RuntimeError("Incomplete restart series")
    slow = sum(seconds > 10 for seconds, _ in samples)
    longest = max(total for _, total in samples)
    print(f"Restarts {len(samples)}, over 10s: {slow}, "
          f"max dial {max(t for t, _ in samples):.2f}s, "
          f"max from launch {longest:.2f}s", flush=True)
    if slow:
        raise RuntimeError("Restart exceeded the handshake window")
    if include_launch and longest > 10:
        raise RuntimeError("Recovery exceeded ten seconds from launch")


def wait_for_slot(ports, departed, survivor, previous):
    # Killing the worker does not synchronously close the Docker forwarding
    # process. A leaf joining too early can leave the old slot available.
    deadline = time.monotonic() + 3
    while True:
        active = ports()
        if active.get(survivor) != previous[survivor]:
            raise RuntimeError("Surviving neighbour link changed")
        if departed not in active:
            return
        if time.monotonic() >= deadline:
            raise RuntimeError("Routing neighbour retained the departed worker")
        time.sleep(.05)


def check_slots(ports, previous, addr, other, child, stable, *, timed_out):
    current = ports()
    if set(current) != {addr, other} or current[addr] == current[other]:
        raise RuntimeError("Expected two isolated neighbour links")
    if previous and current != previous:
        raise RuntimeError("Routing neighbour changed slots during fixed restart")
    for role, worker, src, dst in (("restarted", child, addr, other),
                                   ("surviving", stable, other, addr)):
        worker.stdin.write(current[src].to_bytes(8, "big") + current[dst].to_bytes(8, "big")
                           + bytes(16) + bytes([7, 0, 0]))
        state, = receive(worker, b"SLOTS")
        if state not in (b"match", b"absent", b"local-mismatch", b"remote-mismatch"):
            raise RuntimeError("Invalid slot comparison")
        print(f"{role} slots={state.decode()}", flush=True)
        if not timed_out and state != b"match":
            raise RuntimeError("Worker route disagrees with isolated neighbour")
    return current


def restart_worker(binary, neighbour, probe_mode, restart_listener, *, ports, repeat_plain=False):
    """Restart one worker while preserving the other worker and its adapter."""
    pending_write = probe_mode == "pending"
    cached = probe_mode == "cached"
    abrupt = probe_mode == "abrupt"
    track_session = cached or abrupt
    live_move = probe_mode == "live-move"
    live_late = probe_mode == "live-late"
    live = live_move or live_late or probe_mode == "live"
    cold_map = probe_mode == "cold-map"
    fixed = probe_mode == "fixed"
    late = probe_mode == "late-move"
    move = live_move or late or probe_mode == "move"
    reroute = move or probe_mode == "reroute"

    def expected_depth(index):
        return 2 if not move and index == 1 else 1

    maximum = live or probe_mode == "maximum"
    with contextlib.ExitStack() as stack:
        server = stack.enter_context(socket.socket(socket.AF_INET6))
        server.bind(("::1", 0))
        server.listen()
        service = server.getsockname()[1].to_bytes(2, "big")

        def start(seed):
            child = stack.enter_context(subprocess.Popen(
                [binary, neighbour], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                stderr=subprocess.PIPE, bufsize=0))
            stack.callback(child.stdin.close)
            child.stdin.write(seed + service)
            _, addr = receive(child, b"XVEIL4")
            if (not select.select([child.stderr], [], [], 20)[0]
                    or child.stderr.readline() != b"UPLINK 1\n"):
                raise RuntimeError("Worker did not join the isolated neighbour")
            return ipaddress.IPv6Address(addr.decode()), child, seed

        def attach(child, remote, expected):
            command = 6 if cold_map and expected == b"DIAL" else 2
            child.stdin.write(remote.packed + bytes(16) + bytes([command]) + (9000).to_bytes(2, "big"))
            port, = receive(child, expected)
            return int(port)

        last_age = 0.0

        def status(*, timed_out=False):
            nonlocal last_age, previous_ports
            if probe_mode is None:
                return
            dialer, listener = (stable, child) if restart_listener else (child, stable)
            for role, worker in (("dial", dialer), ("listen", listener)):
                worker.stdin.write(bytes(32) + bytes([5, 0, 0]))
                path, age, tx, rx, sent, accepted, targets, depth = receive(worker, b"STATUS")
                print(f"{role} path={path.decode()} depth={int(depth)} session_s={age.decode()} "
                      f"lookup_targets={int(targets)} "
                      f"tx={int(tx)} rx={int(rx)} submitted={int(sent)} accepted={int(accepted)}",
                      flush=True)

                if timed_out:
                    continue
                if track_session and worker is stable:
                    last_age = require_cached(path, age, last_age, initial=iteration == 0)
                if live_late and worker is stable and path != (b"same" if iteration else b"first"):
                    raise RuntimeError("Surviving peer did not retain the same route")
                if reroute and (worker is stable or move) and int(depth) != expected_depth(iteration):
                    raise RuntimeError("Peer path does not match the selected tree")
                if (late or live_move) and iteration and worker is stable and path != b"changed":
                    raise RuntimeError("Surviving peer did not learn the new route")

            if fixed:
                previous_ports = check_slots(ports, previous_ports, addr, other, child,
                                             stable, timed_out=timed_out)

        if reroute or live_late or track_session or fixed:
            # Keep the neighbour as root in move mode. The extra leaf
            # takes the departed worker's slot without changing tree depth.
            # In reroute mode the extra leaf becomes the new root.
            from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
            pin = bytes.fromhex(neighbour.split("#")[1])

            def fresh_seed(smaller):
                for _ in range(4096):
                    candidate = secrets.token_bytes(32)
                    public = Ed25519PrivateKey.from_private_bytes(candidate).public_key()
                    if (public.public_bytes_raw() < pin) == smaller:
                        return candidate
                raise RuntimeError("Could not provision isolated routing topology")

            seeds = [fresh_seed(False), fresh_seed(False)]
            if reroute:
                extra = fresh_seed(not move)
        else:
            seeds = [secrets.token_bytes(32) for _ in range(2)]
        # Select the actual dial side, without changing production address ordering.
        dial, listen = sorted((start(key) for key in seeds),
                              key=lambda row: row[0])
        restarting, surviving = (listen, dial) if restart_listener else (dial, listen)
        addr, child, seed = restarting
        other, stable, _ = surviving
        maximum_hello = 24 + 64 * 1024
        if restart_listener:
            # Reuse the same loopback dial port, mesh address and authorization.
            port = attach(stable, addr, b"DIAL")
        elif not maximum:
            attach(stable, addr, b"LISTEN")
        old = None
        # Exercise the same surviving peer beyond the first minute.
        repeat = repeat_plain or probe_mode in ("repeat", "fixed") or track_session or pending_write
        restarts = 5 if repeat else 2
        samples = []
        previous_ports = {}
        for iteration in range(restarts + 1):
            if restart_listener:
                attach(child, other, b"LISTEN")
            else:
                port = attach(child, other, b"DIAL")
            if restart_listener and old is not None:
                # The local application can still be connected to the dial
                # adapter after its remote service and worker have vanished.
                # A probe on that stream must not reach the new service.
                retired = time.monotonic()
                if not pending_write:
                    old.sendall(b"expired")
                ready = select.select([server, old], [], [], 10)[0]
                if server in ready:
                    raise RuntimeError("Unexpected service connection before fresh dial")
                if old not in ready:
                    status(timed_out=True)
                    raise RuntimeError("Stale dial stream still open after ten seconds")
                if old.recv(1):
                    raise RuntimeError("Unexpected reply on stale dial stream")
                old.close()
                old = None
                print(f"Previous dial stream retired in {time.monotonic() - retired:.2f}s", flush=True)
            if maximum and not restart_listener and iteration == 0:
                # The remote worker has no listener yet. Require the local
                # adapter to retire a full cancelled hello before enabling it.
                with socket.create_connection(("::1", port), timeout=3) as expired:
                    expired.sendall(b"expired".ljust(maximum_hello, b"\0"))
                    expired.shutdown(socket.SHUT_WR)
                    if expired.recv(1):
                        raise RuntimeError("Unexpected reply to expired hello")
                print("Cancelled maximum hello released before listen", flush=True)
                attach(stable, addr, b"LISTEN")
            # The live move must send its first hello without a warm-up
            # handshake. The plain live test still exercises idle cancellation.
            if probe_mode == "live" and not restart_listener and iteration == 1:
                # A completed TCP handshake without any application bytes
                # must neither retire the old bridge nor open another one.
                with socket.create_connection(("::1", port), timeout=10) as idle:
                    if (not select.select([stable.stderr], [], [], 10)[0]
                            or stable.stderr.readline() != b"REPLACEMENT IDLE\n"):
                        raise RuntimeError("Idle replacement handshake not observed")
                    if select.select([server, old, idle], [], [], .25)[0]:
                        raise RuntimeError("Idle replacement disturbed the previous service")
                    idle.shutdown(socket.SHUT_WR)
                    if idle.recv(1):
                        raise RuntimeError("Unexpected data on empty replacement")
                    print("Idle replacement cancelled without service change", flush=True)
            # Match Veil's 10 s handshake window. A late connection must
            # never deliver bytes belonging to an expired local caller.
            started = time.monotonic()
            for attempt in range(1, 10):
                token = bytes([iteration, attempt]) + b"hello"
                if maximum:
                    # Exercise EOF at the largest Veil header + handshake body.
                    token = token.ljust(maximum_hello, b"\0")
                with socket.create_connection(("::1", port), timeout=10) as client:
                    client.sendall(token)
                    if not select.select([server], [], [], 10)[0]:
                        status(timed_out=True)
                        if cold_map:
                            raise RuntimeError("Cold IPv6 mapping exceeded the first handshake window")
                        if reroute:
                            raise RuntimeError("Rerouted dial exceeded the first handshake window")
                        if live and iteration:
                            raise RuntimeError("Live restart exceeded the first handshake window")
                        print(f"Dial {iteration + 1} attempt {attempt} timed out", flush=True)
                        continue
                    if old is not None:
                        if not select.select([old], [], [], 0)[0] or old.recv(1):
                            raise RuntimeError("Previous service connection still active")
                        old.close()
                        old = None
                        print("Previous service stream retired", flush=True)
                    with server.accept()[0] as incoming:
                        incoming.settimeout(10)
                        if incoming.recv(len(token), socket.MSG_WAITALL) != token:
                            raise RuntimeError("Missing or stale client data")
                        reply = bytes([iteration, attempt]) + b"world"
                        incoming.sendall(reply)
                        if client.recv(len(reply), socket.MSG_WAITALL) != reply:
                            raise RuntimeError("Unexpected listener reply")
                        finished = time.monotonic()
                        elapsed = finished - started
                        if move:
                            current = ports()
                            if addr not in current or other not in current:
                                raise RuntimeError("Missing neighbour link after exchange")
                            if previous_ports.get(addr) == current[addr]:
                                raise RuntimeError("Routing neighbour reused the worker slot")
                            previous_ports = current
                        if repeat and iteration:
                            samples.append((elapsed, finished - launched))
                        status()
                        print(f"Dial {iteration + 1} round trip: {elapsed:.2f}s", flush=True)
                        if (live_move or live_late or track_session) and iteration:
                            print(f"From worker launch: {finished - launched:.2f}s", flush=True)
                            if finished - launched > 10:
                                raise RuntimeError("Recovery exceeded ten seconds from launch")
                        if reroute and elapsed > 10:
                            raise RuntimeError("Rerouted round trip exceeded ten seconds")
                        if iteration == restarts:
                            if repeat:
                                check_restarts(samples, include_launch=(
                                    repeat_plain or pending_write or fixed))
                            return
                        if cached:
                            # Close the application first. Keepalive probes to
                            # a dead worker can invalidate the saved path.
                            leaving, survivor = ((incoming, client) if restart_listener
                                                 else (client, incoming))
                            leaving.shutdown(socket.SHUT_WR)
                            if survivor.recv(1):
                                raise RuntimeError("Unexpected data while closing the old stream")
                        child.kill()
                        child.wait(timeout=5)
                        if live or pending_write:
                            # Keep the surviving application socket across the crash.
                            survivor = client if restart_listener else incoming
                            old = stack.enter_context(survivor.dup())
                            break
                        # Simulate the surviving host detecting keepalive failure.
                        if not cached:
                            time.sleep(15)
                        break
            else:
                raise RuntimeError("Mesh did not recover within nine attempts")
            if reroute:
                if move:
                    wait_for_slot(ports, addr, other, previous_ports)
                if iteration == 0:
                    _, leaf, _ = start(extra)
                elif move:
                    # Keep the first slot occupied until the returning peer
                    # has joined. Freeing two slots together lets the root
                    # assign the same path again, even after a clean restart.
                    start(fresh_seed(False))
                else:
                    leaf.stdin.close()
                    leaf.wait(timeout=5)
            # Cached mode closes the old stream before the outage, so
            # it did not spend the first 15 s waiting for keepalive failure.
            # Do not wait for a route before the first connection attempt.
            if pending_write:
                # The worker is dead, but its TCP peer can still have an
                # established connection when the application writes again.
                resume_at = time.monotonic() + 22
                stable.stdin.write(bytes(32) + bytes([5, 0, 0]))
                before = int(receive(stable, b"STATUS")[4])
                old.sendall(b"expired" * 2048)
                time.sleep(1)
                stable.stdin.write(bytes(32) + bytes([5, 0, 0]))
                after = int(receive(stable, b"STATUS")[4])
                time.sleep(max(0, resume_at - time.monotonic()))
                require_pending_write(before, after, old)
                print(f"Submitted {after - before} packets during outage", flush=True)
            elif live_late or track_session:
                time.sleep(55 if live_late else (7 if abrupt else 22))
                stable.stdin.write(bytes(32) + bytes([5, 0, 0]))
                path, age, *_ = receive(stable, b"STATUS")
                print(f"Before restart path={path.decode()} session_s={age.decode()}", flush=True)
                # Route expiry and session expiry are independent. Compare
                # restored coordinates to the last known path after the dial.
                if track_session:
                    # STATUS rounds the continuous session clock to 10 ms.
                    last_age = require_cached(path, age, last_age + 22 - .01, allow_absent=abrupt)
                elif path not in (b"same", b"absent") or age == b"absent" or not float(age) >= 55:
                    raise RuntimeError("Missing old session or unexpected route before restart")
            else:
                time.sleep(40 if late else (1 if live else 7))
            launched = time.monotonic()
            restored, child, _ = start(seed)
            if move and iteration == 1:
                leaf.stdin.close()
                leaf.wait(timeout=5)
            if restored != addr or stable.poll() is not None:
                raise RuntimeError("Worker identity or stable process changed")
            if live_late or track_session:
                stable.stdin.write(bytes(32) + bytes([5, 0, 0]))
                path, age, *_ = receive(stable, b"STATUS")
                print(f"Before attach path={path.decode()} session_s={age.decode()}", flush=True)
                if track_session:
                    last_age = require_cached(path, age, last_age, allow_absent=abrupt)
                elif path not in (b"same", b"absent"):
                    raise RuntimeError("Unexpected route before attaching the new adapter")
            if reroute and not (late or live_move):
                # The replacement has no TCP adapter yet. Require the
                # surviving peer to learn the new tree depth before any dial.
                began = time.monotonic()
                changed = False
                previous = None
                while time.monotonic() - began < 9:
                    stable.stdin.write(bytes(32) + bytes([5, 0, 0]))
                    path, *_, depth = receive(stable, b"STATUS")
                    if previous != (path, depth):
                        print(f"Passive path={path.decode()} depth={int(depth)} "
                              f"at {time.monotonic() - began:.2f}s", flush=True)
                        previous = (path, depth)
                    changed |= path == b"changed"
                    if changed and int(depth) == expected_depth(iteration + 1):
                        print(f"Passive reroute in {time.monotonic() - began:.2f}s", flush=True)
                        break
                    time.sleep(.25)
                else:
                    raise RuntimeError("Surviving peer path did not change before dial")


def forward(container, sock, target):
    return subprocess.Popen(
        ["docker", "exec", "-i", container, "socat", "STDIO", target],
        stdin=sock, stdout=sock,
    )


@contextlib.contextmanager
def router(pause, *, wifi=None, on_refused=None, split_room=False, restart=False):
    # No host routes or Docker-published ports. The optional second socket
    # accepts just the selected test phone on the Mac's private LAN interface.
    cfg = json.dumps({"IfName": "none", "MulticastInterfaces": [],
                      "Listen": ["tcp://127.0.0.1:9001"]})
    container = docker("run", "-d", "--network", "none", "xveil-ygg-stand:local",
                       "sh", "-ec", 'echo "$1" | yggdrasil -useconf', "sh", cfg)
    try:
        for _ in range(50):
            try:
                info = docker("exec", container, "yggdrasilctl", "-json", "getself")
                pin = json.loads(info)["key"]
                break
            except subprocess.CalledProcessError:
                time.sleep(.2)
        else:
            raise RuntimeError("Yggdrasil routing neighbour did not start")

        # Break established TCP links and reject retries without changing
        # the routing node's identity, port or the workers' configuration.
        links = set()
        lock = threading.Lock()

        class Handler(socketserver.BaseRequestHandler):
            def handle(self):
                if not self.server.stable:
                    with lock:
                        if pause.exists():
                            if on_refused is not None:
                                on_refused()
                            return
                        links.add(self.request)
                try:
                    with forward(container, self.request, "TCP4:127.0.0.1:9001") as peer:
                        peer.wait()
                finally:
                    with lock:
                        links.discard(self.request)

        class Router(socketserver.ThreadingTCPServer):
            stable = False

            def service_actions(self):
                if pause.exists():
                    with lock:
                        for link in links:
                            with contextlib.suppress(OSError):
                                link.shutdown(socket.SHUT_RDWR)

        with contextlib.ExitStack() as listeners:
            def serve(address, cls=Router):
                server = listeners.enter_context(cls(address, Handler))
                server.daemon_threads = True
                thread = threading.Thread(target=server.serve_forever)
                thread.start()
                listeners.callback(thread.join)
                listeners.callback(server.shutdown)
                return server.server_address[1]

            port = serve(("127.0.0.1", 0))
            if restart:
                def ports():
                    raw = docker("exec", container, "yggdrasilctl", "-json", "getpeers")
                    return {ipaddress.IPv6Address(peer["address"]): peer["port"]
                            for peer in json.loads(raw)["peers"] or [] if peer["up"]}

                yield f"127.0.0.1:{port}#{pin}", ports
                return
            if wifi:
                wifi.usb_port = port

                class PhoneOnly(Router):
                    def verify_request(self, request, client_address):
                        if client_address[0] != wifi.phone or pause.exists():
                            return False
                        wifi.observed.set()
                        return True

                serve((wifi.local, port), PhoneOnly)
            if wifi or split_room:
                # The same neighbour exposes a second loopback socket for
                # participants whose uplink survives the simulated outage.
                class Stable(Router):
                    stable = True

                stable = serve(("127.0.0.1", 0), Stable)
                if split_room:
                    yield f"127.0.0.1:{stable}#{pin}", f"127.0.0.1:{port}#{pin}"
                    return
                port = stable
            yield f"127.0.0.1:{port}#{pin}"
    finally:
        docker("rm", "-f", container)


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
