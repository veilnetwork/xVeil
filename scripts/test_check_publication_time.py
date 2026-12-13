import json
import os
from pathlib import Path
import re
import select
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import build_headless_cli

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
    def test_dynamic_routes_have_unique_node_pins_and_no_addresses(self):
        config = fixture()
        for i, witness in enumerate(config["witnesses"]):
            del witness["address"]
            witness["node_id"] = f"{i+10:02x}" * 32
        self.assertEqual(config, parse_publication_time(json.dumps(config)))
        for bad in ["00" * 32, "0B" * 32, "wrong", "192.0.2.1:17996"]:
            config["witnesses"][0]["node_id"] = bad
            with self.assertRaises(SystemExit):
                parse_publication_time(json.dumps(config))
        config["witnesses"][0] = fixture()["witnesses"][0]
        with self.assertRaises(SystemExit):
            parse_publication_time(json.dumps(config))

    def test_invalid_destinations_do_not_ship(self):
        for bad in ["0.0.0.0:1", "[::]:2", "[fe80::1%eth0]:3", "224.0.0.1:4",
                    "[[::1]:5", "192.0.2.1]:6", "192.0.2.2:17996",
                    "[::ffff:192.0.2.2]:17996", "[::ffff:0.0.0.0]:1"]:
            config = fixture()
            config["witnesses"][0]["address"] = bad
            with self.subTest(address=bad), self.assertRaises(SystemExit):
                parse_publication_time(json.dumps(config))


class HeadlessClockBuildTest(unittest.TestCase):
    def test_isolated_build_embeds_only_validated_pins(self):
        root = build_headless_cli.ROOT
        source = Path('lib/data/node/publication_time_config.dart')
        before = (root / source).read_bytes()
        with tempfile.TemporaryDirectory() as name:
            path = Path(name)
            # Do not require Flutter package resolution for this unit test.
            original = path / 'source'
            (original / 'bin').mkdir(parents=True)
            (original / source).parent.mkdir(parents=True)
            (original / source).write_bytes(before)
            for file in ['pubspec.yaml', 'pubspec.lock']:
                (original / file).touch()
            tool = original / '.dart_tool'
            tool.mkdir()
            (tool / 'package_graph.json').write_text('{}')
            packages = [{'name': 'xveil', 'rootUri': '../'},
                        {'name': 'veil_flutter', 'rootUri': '../third_party/veil/'}]
            (tool / 'package_config.json').write_text(json.dumps({'packages': packages}))
            work = path / 'copy'
            build_headless_cli.stage(original, work, fixture())
            self.assertEqual((original / source).read_bytes(), before)
            self.assertIn(json.dumps(fixture(), separators=(',', ':')), (work / source).read_text())
            staged = json.loads((work / '.dart_tool/package_config.json').read_text())['packages']
            self.assertEqual(staged[0]['rootUri'], '../')
            self.assertEqual(staged[1]['rootUri'], (original / 'third_party/veil').as_uri() + '/')

    def test_invalid_pins_stop_before_compiling(self):
        with patch.dict(os.environ, {'XVEIL_PUBLICATION_TIME': '{}'}), \
                patch.object(subprocess, 'run') as run:
            with self.assertRaises(SystemExit):
                build_headless_cli.build(Path('unused'))
            run.assert_not_called()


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
