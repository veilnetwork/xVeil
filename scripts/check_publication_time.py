#!/usr/bin/env python3
"""Check all signed witness pairs with Veil's real verifier on Linux.

Set XVEIL_PUBLICATION_TIME to the operator configuration with explicit IP endpoints. Run with
python3 scripts/check_publication_time.py --cli /path/to/veil-cli.
The running services and their configuration are never modified.
"""

from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import re
import socket
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from builder import parse_publication_time  # noqa: E402


def probe(cli: str, config: dict, omitted: int | None) -> str:
    # Reserve a loopback port without listening. The omitted witness cannot
    # contribute, even if a different local service is already listening.
    with socket.socket() as unused, tempfile.TemporaryDirectory() as work:
        unused.bind(("127.0.0.1", 0))
        dead = f"127.0.0.1:{unused.getsockname()[1]}"
        lines = ["[publication_time]", "scope = " + json.dumps(config["scope"])]
        for index, entry in enumerate(config["witnesses"]):
            address = dead if index == omitted else entry["address"]
            lines.extend([
                "[[publication_time.witnesses]]",
                "address = " + json.dumps(address),
                "public_key = " + json.dumps(entry["public_key"]),
            ])
        path = Path(work) / "probe.toml"
        path.write_text("\n".join(lines) + "\n", encoding="utf-8")
        run = subprocess.run(
            [cli, "--config", str(path), "publication-time", "check-quorum"],
            capture_output=True, text=True, timeout=15,
        )
        if run.returncode:
            raise RuntimeError(run.stderr.strip() or f"CLI exit {run.returncode}")
        match = re.fullmatch(r"Verified UTC interval (\d+) through (\d+)", run.stdout.strip())
        if not match or int(match[1]) > int(match[2]):
            raise RuntimeError("missing verified UTC interval")
        return match[0]


def check(cli: str, config: dict) -> int:
    failures = 0
    for omitted in (None, 0, 1, 2):
        label = " ".join(str(i + 1) for i in range(3) if i != omitted)
        try:
            print(f"[{label}] {probe(cli, config, omitted)}")
        except (RuntimeError, subprocess.TimeoutExpired, OSError) as exc:
            print(f"[{label}] {exc}", file=sys.stderr)
            failures += 1
    return int(failures != 0)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", default="veil-cli")
    args = parser.parse_args()
    pins = parse_publication_time(os.environ.get("XVEIL_PUBLICATION_TIME", ""))
    if any("address" not in pin for pin in pins["witnesses"]):
        parser.error("this operator probe needs explicit endpoints, not client discovery pins")
    sys.exit(check(args.cli, pins))
