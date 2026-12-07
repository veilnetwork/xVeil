"""Offline checks of publication flags and RC provenance. No GitHub request."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch
import sys

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))
import builder
from xveil_build_support import Abort

MOCK_GH = r'''#!/usr/bin/env python3
import json, os, pathlib, sys
path = pathlib.Path(os.environ["MOCK_STATE"])
state = json.loads(path.read_text())
args = sys.argv[1:]
def save():
    path.write_text(json.dumps(state))
def value(flag):
    return args[args.index(flag)+1]
if args[0] == "api":
    if not state.get("tag"):
        print(json.dumps({"status": state.get("api_error", "404"), "message": "Not Found"}))
        sys.exit(1)
    if "--jq" in args:
        print(state["tag"])
    else:
        print(json.dumps({"object": {"sha": state["tag"], "type": "commit"}}))
elif args[:2] == ["release", "view"]:
    if "record" not in state:
        sys.exit(1)
    record = state["record"]
    fields = value("--json").split(",")
    if "--jq" in args:
        result = record[value("--jq").strip(".")]
        print(json.dumps(result))
    else:
        print(json.dumps({key: record[key] for key in fields}))
elif args[:2] == ["release", "create"]:
    assert "--draft" in args
    rc = "--prerelease" in args
    assert ("--latest=false" in args) == rc
    assert ("--verify-tag" in args) != rc
    state["record"] = dict(isDraft=True, isPrerelease=rc,
                           targetCommitish=value("--target") if rc else "main", assets=[])
    save()
elif args[:2] == ["release", "upload"]:
    asset = pathlib.Path(args[3])
    state["record"]["assets"].append(dict(name=asset.name, size=asset.stat().st_size))
    save()
elif args[:2] == ["release", "edit"]:
    record = state["record"]
    assert record["isPrerelease"] == ("--prerelease" in args)
    assert record["isPrerelease"] == ("--latest=false" in args)
    assert "--draft=false" in args
    record["isDraft"] = False
    if record["isPrerelease"]:
        state["tag"] = record["targetCommitish"]
    save()
else:
    raise AssertionError(args)
'''


class ReleaseCandidateTest(unittest.TestCase):
    sha = "a" * 40

    def test_version_marker(self):
        with patch.dict(os.environ, {"XVEIL_RC_ID": ""}):
            stable = builder._pubspec_version()
        with patch.dict(os.environ, {"XVEIL_RC_ID": "123"}):
            self.assertEqual(builder._pubspec_version(),
                             stable + (".rc.123" if "+" in stable else "+rc.123"))
        with patch.dict(os.environ, {"XVEIL_RC_ID": "invalid"}):
            with self.assertRaises(Abort):
                builder._pubspec_version()

    def run_publication(self, tag, source=None, state=None):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            gh = root / "gh"
            gh.write_text(MOCK_GH)
            gh.chmod(0o700)
            statefile = root / "state.json"
            statefile.write_text(json.dumps(state or {}))
            notes = root / "notes"
            notes.write_text("manual test")
            artifacts = root / "artifacts"
            artifacts.mkdir()
            (artifacts / "fixture.zip").write_bytes(b"fixture")
            cmd = ["bash", str(ROOT / "scripts/publish-release.sh"), tag,
                   "example/example", str(notes), str(artifacts)]
            if source is not None:
                cmd.append(source)
            result = subprocess.run(cmd, env={**os.environ,
                "PATH": str(root) + os.pathsep + os.environ["PATH"],
                "MOCK_STATE": str(statefile)}, capture_output=True, text=True,
                timeout=20)
            return result, json.loads(statefile.read_text())

    def test_candidate_and_retry(self):
        result, state = self.run_publication("v0.13.131-rc.123", self.sha)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(state["tag"], self.sha)
        self.assertTrue(state["record"]["isPrerelease"])
        self.assertFalse(state["record"]["isDraft"])
        result, retried = self.run_publication("v0.13.131-rc.123", self.sha, state)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(state, retried)

    def test_stable_unchanged(self):
        result, state = self.run_publication("v0.13.131")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(state["record"]["isPrerelease"])
        self.assertFalse(state["record"]["isDraft"])

    def test_reject_different_tag_source_before_creation(self):
        result, state = self.run_publication("v0.13.131-rc.123", self.sha, {"tag": "b"*40})
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("record", state)

    def test_reject_api_failure_before_creation(self):
        result, state = self.run_publication("v0.13.131-rc.123", self.sha, {"api_error": "403"})
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("record", state)

    def test_reject_mixed_modes(self):
        for tag, sha in [("v0.13.131", self.sha), ("v0.13.131-rc.123", None)]:
            result, state = self.run_publication(tag, sha)
            self.assertNotEqual(result.returncode, 0)
            self.assertNotIn("record", state)


if __name__ == "__main__":
    unittest.main()
