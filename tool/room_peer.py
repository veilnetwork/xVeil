"""Synchronize role 2 of the Android room stand over a trusted duplex pipe.

The launcher owns host authentication, staging, and loopback forwarding.
No media, private keys or message bodies travel over this pipe.
"""
import json
import os
from pathlib import Path
import queue
import subprocess
import sys
import tempfile
import threading
import time

STAGES = ("invites", "configured", "admitted", "group", "ring", "active",
          "sent", "received", "verified", "pair", "finished")


def receive(stream, stage, *, combined):
    raw = stream.readline(16384)
    if not raw.endswith(b"\n"):
        raise ValueError(f"Missing or oversized room marker for {stage}")
    record = json.loads(raw)
    if not isinstance(record, list) or len(record) != 2:
        raise ValueError(f"Invalid record for {stage}")
    name, data = record
    if name != stage:
        raise ValueError(f"Out-of-order room marker for {stage}")
    if combined:
        if not isinstance(data, list) or len(data) != 3 or not all(isinstance(s, str) for s in data):
            raise ValueError(f"Invalid room barrier for {stage}")
    elif not isinstance(data, str):
        raise ValueError(f"Invalid room marker for {stage}")
    return data


def send(stream, stage, data):
    stream.write((json.dumps([stage, data]) + "\n").encode())
    stream.flush()


def publish(path, value):
    tmp = path.with_suffix(".partial")
    tmp.write_text(value, encoding="utf-8")
    tmp.replace(path)


def wait_marker(path, child):
    # Only the first remote invitation includes cold Flutter compilation.
    # Stay below the phone's 135 s startup barrier.
    deadline = time.monotonic() + (120 if path.name == "invites-2" else 75)
    # On Windows the final name may be visible before the publishing
    # rename has released its handle. Retry opening the same marker.
    denied = 0
    while True:
        try:
            return path.read_text(encoding="utf-8")
        except FileNotFoundError:
            pass
        except PermissionError:
            denied += 1
            if denied > 20:
                raise
        if child.poll() is not None or time.monotonic() >= deadline:
            raise RuntimeError(f"Missing room marker {path.name}")
        time.sleep(.05)


def coordinate(work, launcher, package, neighbour, *, diagnostics=None):
    # The helper's stdout is reserved for role 2, diagnostics go to stderr.
    with subprocess.Popen([launcher, package, neighbour, os.environ["XV_ROOM_STRESS"]],
                          stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=diagnostics) as child:
        messages = queue.Queue()

        def read():
            try:
                for stage in STAGES:
                    messages.put(receive(child.stdout, stage, combined=False))
            except Exception as error:
                messages.put(error)

        reader = threading.Thread(target=read, daemon=True)
        reader.start()
        try:
            for stage in STAGES:
                try:
                    data = messages.get(timeout=125 if stage == "invites" else 90)
                except queue.Empty as error:
                    raise TimeoutError(f"Remote room peer timed out at {stage}") from error
                if isinstance(data, Exception):
                    raise data
                publish(work / f"{stage}-2", data)
                barrier = json.loads(wait_marker(work / f"{stage}-ready", child))
                send(child.stdin, stage, barrier)
            if child.wait(timeout=90):
                raise RuntimeError("Remote room test failed")
        finally:
            child.stdin.close()
            if child.poll() is None:
                child.terminate()


def participant():
    # Use the explicitly selected stand volume. Never let tempfile silently
    # switch to a system drive if the selected directory is unavailable.
    base = os.environ.get("TMPDIR") or os.environ["TEMP"]
    with tempfile.TemporaryDirectory(prefix="xv-room-", dir=base) as work:
        env = dict(os.environ, XV_PHONE_ROLE="2", XV_PHONE_ROOM=work)
        flutter = "flutter.bat" if os.name == "nt" else "flutter"
        command = [flutter, "test", "--no-pub", "-r", "expanded",
                   "--dart-define=XVEIL_YGG_UPLINK=" + env["XVEIL_YGG_UPLINK"],
                   "test/android_room_native_test.dart"]
        with subprocess.Popen(command, env=env, stdin=subprocess.DEVNULL,
                              stdout=sys.stderr) as child:
            try:
                for stage in STAGES:
                    value = wait_marker(Path(work) / f"{stage}-2", child)
                    send(sys.stdout.buffer, stage, value)
                    data = receive(sys.stdin.buffer, stage, combined=True)
                    if data[2] != value:
                        raise ValueError(f"Wrong room participant at {stage}")
                    publish(Path(work) / f"{stage}-ready", json.dumps(data))
                if child.wait(timeout=75):
                    raise RuntimeError("Room test failed")
            finally:
                # A failed barrier will expire inside the Flutter test. Let
                # teardown close the native worker before removing its files.
                if child.poll() is None:
                    try:
                        child.wait(timeout=90)
                    except subprocess.TimeoutExpired:
                        child.terminate()


if __name__ == "__main__":
    participant()
