"""Build an isolated Veil fixture and exercise xVeil across process exits."""

import contextlib
import json
import os
import select
import signal
import socket
import subprocess
import sys
import tempfile
import time
import urllib.parse
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def replace_once(path, old, new):
    text = path.read_text()
    if text.count(old) != 1:
        raise RuntimeError(f"Unexpected Veil source layout in {path.name}")
    path.write_text(text.replace(old, new))


def prepare(source, work):
    revision = subprocess.check_output(
        ["git", "rev-parse", "HEAD"], cwd=source, text=True
    ).strip()
    print("Veil fixture revision", revision, flush=True)
    with subprocess.Popen(
        ["git", "archive", revision], cwd=source, stdout=subprocess.PIPE
    ) as archive:
        subprocess.run(["tar", "-xf", "-"], cwd=work, stdin=archive.stdout, check=True)
        if archive.wait():
            raise RuntimeError("git archive failed")
    # Translate only at the socket boundary. All other destinations fail
    # closed, including addresses received from a malformed test response.
    replace_once(
        work / "crates/veil-mainline/src/client.rs",
        "        let transaction = self.fresh_transaction();",
        """        if !matches!(to.ip(), std::net::IpAddr::V4(ip)
            if ip.octets()[..3] == [192, 0, 2] || ip.octets()[..3] == [198, 51, 100]) {
            return Err(QueryError::TimedOut);
        }
        let to = SocketAddr::from(([127, 0, 0, 1], to.port()));
        let transaction = self.fresh_transaction();""",
    )
    # Never call the public resolver. Record attempts even when DNS is down.
    replace_once(
        work / "crates/veil-node-runtime/src/runtime/discovery.rs",
        "tokio::net::lookup_host(*router),",
        """async {
            let path = std::env::var("XV_DHT_DNS_LOG").unwrap();
            std::fs::write(path, b"queried").unwrap();
            let index = PUBLIC_ROUTERS.iter().position(|v| v == router).unwrap();
            let ports = std::env::var("XV_DHT_ROUTERS").unwrap();
            let port = ports.split(',').nth(index).and_then(|s| s.parse::<u16>().ok());
            Ok::<_, std::io::Error>(port.map(|p|
                std::net::SocketAddr::from(([192,0,2,index as u8 + 1],p))
            ).into_iter())
        },""",
    )
    # Map the single synthetic peer after the normal address filters and
    # route selection. Preserve the transport scheme selected by Veil.
    discovery = work / "crates/veil-node-runtime/src/runtime/discovery.rs"
    call = "match dial_and_learn(&access, &state, transport, &shutdown_tx, peer_target)"
    before, marker, after = discovery.read_text().partition('"mainline.met"')
    if not marker or before.count(call) != 1:
        raise RuntimeError("Unexpected Mainline dial path")
    mapping = """let Some((scheme, "198.18.0.1:19001")) = transport.split_once("://") else { continue; };
                    let dir = std::env::var("XV_DHT_PROFILE").unwrap();
                    let port: u16 = std::fs::read_to_string(std::path::Path::new(&dir).join("peer")).unwrap().parse().unwrap();
                    let local = format!("{scheme}://127.0.0.1:{port}");
                    """
    discovery.write_text(
        before.replace(call, mapping + call.replace("transport,", "&local,"))
        + marker
        + after
    )
    # Test refuses to start any node if the dynamic loader selects a normal library.
    with (work / "crates/veilclient-ffi/src/lib.rs").open("a") as out:
        out.write(
            '\n#[unsafe(no_mangle)]\npub extern "C" fn xv_mainline_loopback_only() -> u32 { 1 }\n'
        )


def build(work, target):
    disk = Path("/Volumes/cfb")
    device = disk.stat().st_dev

    def check():
        if (
            not disk.is_mount()
            or device == Path("/").stat().st_dev
            or disk.stat().st_dev != device
        ):
            raise RuntimeError("External Rust target volume unavailable")
        if target.resolve().parent != disk / "target" or target.stat().st_dev != device:
            raise RuntimeError("Wrong target filesystem")

    check()
    with subprocess.Popen(
        [
            "cargo",
            "build",
            "--locked",
            "-p",
            "veilclient-ffi",
            "--no-default-features",
            "--features",
            "node-embedded",
        ],
        cwd=work,
        env=dict(os.environ, CARGO_TARGET_DIR=str(target)),
        start_new_session=True,
    ) as process:
        try:
            while process.poll() is None:
                check()
                try:
                    process.wait(timeout=0.5)
                except subprocess.TimeoutExpired:
                    continue
            if process.returncode:
                raise RuntimeError("Fixture build failed")
            check()
        except BaseException:
            if process.poll() is None:
                os.killpg(process.pid, signal.SIGKILL)
            raise
    lib = target / "debug/libveilclient_ffi.dylib"
    deps = lib.with_suffix(".d").read_text()
    for part in [
        "veil-mainline/src/client.rs",
        "veil-node-runtime/src/runtime/discovery.rs",
        "veilclient-ffi/src/lib.rs",
    ]:
        path = work / "crates" / part
        if str(path) not in deps or path.stat().st_mtime > lib.stat().st_mtime:
            raise RuntimeError("Fixture library source mismatch")
    return lib


def decode(wire):
    """Read only the small bencoded KRPC queries emitted by our client."""
    i = 0

    def read():
        nonlocal i
        tag = wire[i : i + 1]
        if tag in (b"d", b"l"):
            i += 1
            result = {} if tag == b"d" else []
            while wire[i : i + 1] != b"e":
                item = read()
                if tag == b"d":
                    result[item] = read()
                else:
                    result.append(item)
            i += 1
            return result
        if tag == b"i":
            end = wire.index(b"e", i)
            number = int(wire[i + 1 : end])
            i = end + 1
            return number
        colon = wire.index(b":", i)
        length = int(wire[i:colon])
        i = colon + 1 + length
        return wire[colon + 1 : i]

    value = read()
    if i != len(wire):
        raise ValueError("Invalid KRPC packet length")
    return value


def field(value):
    return str(len(value)).encode() + b":" + value


def exercise(work, lib, profile):
    cfg = ROOT / ".dart_tool/package_config.json"
    packages = json.loads(cfg.read_bytes())
    for item in packages["packages"]:
        item["rootUri"] = urllib.parse.urljoin(cfg.as_uri(), item["rootUri"])
        if item["name"] == "veil_flutter":
            item["rootUri"] = (work / "flutter/veil_flutter").as_uri()

    dns = profile / "dns"
    announced = profile / "announced"
    env = dict(
        os.environ,
        TMPDIR="/private/tmp/",
        VEIL_FFI_DYLIB=str(lib),
        XV_DHT_PROFILE=str(profile),
        XV_DHT_DNS_LOG=str(dns),
    )
    with contextlib.ExitStack() as stack:
        handle = stack.enter_context(
            tempfile.NamedTemporaryFile(
                mode="w", dir=cfg.parent, prefix="mainline-", suffix=".json"
            )
        )
        json.dump(packages, handle)
        handle.flush()
        testing = handle.name

        def bind():
            sock = stack.enter_context(socket.socket(socket.AF_INET, socket.SOCK_DGRAM))
            sock.bind(("127.0.0.1", 0))
            return sock

        contact = bind()
        port = contact.getsockname()[1]
        env["XV_DHT_CONTACT"] = str(port)
        routers = [bind() for _ in range(4)]
        node_id = b"C" * 20
        referral = node_id + socket.inet_aton("198.51.100.2") + port.to_bytes(2, "big")
        seen_targets = set()
        for phase in ("cold", "outage", "restart"):
            env["XV_DHT_PHASE"] = phase
            dropped = 0
            env["XV_DHT_ROUTERS"] = ",".join(str(s.getsockname()[1]) for s in routers)
            queried = set()
            outstanding = {}
            accepted = set()
            deadline = time.monotonic() + 180
            with subprocess.Popen(
                [
                    "flutter",
                    "test",
                    "--no-pub",
                    f"--packages={testing}",
                    "-r",
                    "expanded",
                    "test/mainline_udp_restart_test.dart",
                ],
                cwd=ROOT,
                env=env,
                start_new_session=True,
            ) as child:
                try:
                    while child.poll() is None:
                        if time.monotonic() > deadline:
                            raise TimeoutError(phase)
                        for sock in select.select([contact, *routers], [], [], 0.1)[0]:
                            packet, sender = sock.recvfrom(2048)
                            msg = decode(packet)
                            args = msg[b"a"]
                            target = args[b"info_hash"]
                            key = (sender, target)
                            if sock in routers and msg[b"q"] == b"get_peers":
                                queried.add(sock)
                                response = b"2:id" + field(
                                    bytes([routers.index(sock) + 1]) * 20
                                )
                                response += b"5:nodes" + field(referral)
                            elif sock == contact and msg[b"q"] == b"get_peers":
                                if phase == "outage":
                                    dropped += 1
                                    continue
                                token = os.urandom(12)
                                outstanding[key] = token
                                response = (
                                    b"2:id" + field(node_id) + b"5:token" + field(token)
                                )
                                response += (
                                    b"6:valuesl"
                                    + field(
                                        socket.inet_aton("198.18.0.1")
                                        + (19001).to_bytes(2, "big")
                                    )
                                    + b"e"
                                )
                            elif (
                                sock == contact
                                and msg[b"q"] == b"announce_peer"
                                and args[b"token"] == outstanding.pop(key)
                                and args[b"port"] == 19000
                                and args[b"implied_port"] == 0
                            ):
                                response = b"2:id" + field(node_id)
                                accepted.add(target)
                            else:
                                raise RuntimeError("Unexpected query or stale token")
                            sock.sendto(
                                b"d1:rd"
                                + response
                                + b"e1:t"
                                + field(msg[b"t"])
                                + b"1:y1:re",
                                sender,
                            )
                            if accepted and len(queried) == len(routers):
                                announced.touch()
                    if child.returncode:
                        raise RuntimeError(f"Flutter failed in {phase}")
                finally:
                    if child.poll() is None:
                        os.killpg(child.pid, signal.SIGKILL)
            if phase == "outage":
                if not dropped or not dns.exists() or accepted or announced.exists():
                    raise RuntimeError(
                        "The offline phase did not exercise UDP loss and failed DNS"
                    )
                dns.unlink()
                print(
                    f"outage: dropped={dropped}, DNS unavailable, queue persisted",
                    flush=True,
                )
                continue
            if not accepted or not announced.exists() or bool(routers) != dns.exists():
                raise RuntimeError(
                    f"Missing publication or wrong DNS behavior in {phase}"
                )
            if phase == "restart" and not seen_targets.intersection(accepted):
                raise RuntimeError("No matching rendezvous after restart")
            seen_targets.update(accepted)
            print(
                f"{phase}: routers={len(queried)}, DNS={dns.exists()}, announcements={len(accepted)}",
                flush=True,
            )
            announced.unlink()
            if routers:
                dns.unlink()
                for sock in routers:
                    sock.close()
                routers.clear()


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("Usage: python3 tool/mainline_udp_stand.py /path/to/veil")
    os.environ["TMPDIR"] = "/private/tmp/"
    disk = Path("/Volumes/cfb")
    if not disk.is_mount() or disk.stat().st_dev == Path("/").stat().st_dev:
        sys.exit("Mount the external target volume first")
    if not os.environ.get("HIDDEN_VOLUME_FFI_DYLIB") or os.getenv(
        "XVEIL_HV_DYLIB"
    ) != os.getenv("HIDDEN_VOLUME_FFI_DYLIB"):
        sys.exit("Select the same verified storage library for both variables")
    with tempfile.TemporaryDirectory(dir="/private/tmp") as tmp:
        source = Path(tmp) / "veil"
        source.mkdir()
        prepare(Path(sys.argv[1]), source)
        with tempfile.TemporaryDirectory(
            dir=disk / "target", prefix="xv-dht-"
        ) as target:
            library = build(source, Path(target))
            exercise(source, library, Path(tmp))
