import json
import os
from pathlib import Path
import re
import select
import subprocess
import tempfile
import unittest

from check_publication_time import parse_publication_time, probe


def fixture():
    return {
        "scope": "7f" * 32,
        "witnesses": [
            {"address": f"192.0.2.{i}:17996", "public_key": f"{i:02x}" * 32}
            for i in [1, 2, 3]
        ],
    }


class WitnessConfigurationTest(unittest.TestCase):
    def test_invalid_destinations_do_not_ship(self):
        for bad in ["0.0.0.0:1", "[::]:2", "[fe80::1%eth0]:3", "224.0.0.1:4",
                    "[[::1]:5", "192.0.2.1]:6", "192.0.2.2:17996",
                    "[::ffff:192.0.2.2]:17996", "[::ffff:0.0.0.0]:1"]:
            config = fixture()
            config["witnesses"][0]["address"] = bad
            with self.subTest(address=bad), self.assertRaises(SystemExit):
                parse_publication_time(json.dumps(config))


CLI = os.environ.get("VEIL_LINUX_WITNESS_CLI")


@unittest.skipUnless(CLI, "requires a Linux Veil CLI and synchronized kernel clock")
class WitnessExchangeTest(unittest.TestCase):
    def test_live_pairs_and_outages(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        processes = []
        config = fixture()
        for index, entry in enumerate(config["witnesses"]):
            key = str(Path(directory.name) / f"key-{index}")
            entry["public_key"] = subprocess.check_output(
                [CLI, "publication-time", "init", "--key", key], text=True, timeout=10,
            ).strip()
            server = subprocess.Popen(
                [CLI, "publication-time", "serve", "--key", key, "--scope",
                 config["scope"], "--listen", "127.0.0.1:0"],
                stdout=subprocess.PIPE, text=True,
            )
            processes.append(server)
            self.addCleanup(self.stop, server)
            self.assertTrue(select.select([server.stdout], [], [], 10)[0])
            match = re.search(r"listening on (127\.0\.0\.1:\d+)", server.stdout.readline())
            self.assertIsNotNone(match)
            entry["address"] = match[1]

        pins = parse_publication_time(json.dumps(config))
        for excluded in [None, 0, 1, 2]:
            self.assertIn("Verified UTC interval", probe(CLI, pins, excluded))

        a, b, _ = pins["witnesses"]
        a["public_key"], b["public_key"] = b["public_key"], a["public_key"]
        with self.assertRaisesRegex(RuntimeError, "no fresh publication time quorum"):
            probe(CLI, pins, None)
        a["public_key"], b["public_key"] = b["public_key"], a["public_key"]

        self.stop(processes[0])
        self.assertIn("Verified UTC interval", probe(CLI, pins, None))
        with self.assertRaisesRegex(RuntimeError, "no fresh publication time quorum"):
            probe(CLI, pins, 1)
        self.stop(processes[1])
        with self.assertRaisesRegex(RuntimeError, "no fresh publication time quorum"):
            probe(CLI, pins, None)

    @staticmethod
    def stop(server):
        if server.poll() is None:
            server.terminate()
            try:
                server.wait(timeout=5)
            except subprocess.TimeoutExpired:
                server.kill()
                server.wait(timeout=5)
        server.stdout.close()
