"""Require a published Veil tag matching the gitlink and its release checksums."""
import json
import subprocess
import sys
import time
from pathlib import Path
import tomllib

REPO = "veilnetwork/veil"
TARGETS = (
    "x86_64-unknown-linux-gnu", "aarch64-unknown-linux-gnu",
    "x86_64-unknown-linux-musl", "aarch64-unknown-linux-musl",
    "x86_64-pc-windows-msvc", "aarch64-pc-windows-msvc", "aarch64-apple-darwin",
)


def run(*args):
    return subprocess.check_output(args, timeout=60, text=True).strip()


def verify(tag, sha):
    actual = run("gh", "api", f"repos/{REPO}/commits/{tag}", "--jq", ".sha")
    if actual != sha:
        raise SystemExit(f"{tag} does not match the pinned Veil revision")
    release = json.loads(run("gh", "release", "view", tag, "-R", REPO,
                             "--json", "assets,isDraft,isPrerelease"))
    if release["isDraft"] or release["isPrerelease"]:
        raise ValueError("Waiting for stable release")
    assets = {a["name"]: a["digest"] for a in release["assets"]
              if a["state"] == "uploaded" and a["size"] > 0 and a.get("digest")}
    if len(assets) < 43:
        raise ValueError("Waiting for release assets")
    for target in TARGETS:
        name = f"sha256-{target}.txt"
        if name not in assets or name + ".sig" not in assets:
            raise ValueError(f"Missing checksums or signature for {target}")
        sums = run("gh", "release", "download", tag, "-R", REPO, "-p", name, "-O", "-")
        expected = {binary.lstrip("*"): "sha256:" + digest
                    for digest, binary in (line.split() for line in sums.splitlines())}
        ext = ".exe" if "windows" in target else ""
        for binary in ("veil-cli", "ogate", "oproxy-client", "oproxy-server"):
            if assets.get(f"{binary}-{target}{ext}") != expected[binary + ext]:
                raise SystemExit(f"Checksum mismatch for {binary} on {target}")
    if "manifest-x86_64-unknown-linux-gnu.bin" not in assets:
        raise ValueError("Missing update manifest")


if __name__ == "__main__":
    manifest = Path("third_party/veil/crates/veil-e2e/Cargo.toml")
    version = tomllib.loads(manifest.read_text())["package"]["version"]
    sha = run("git", "rev-parse", "HEAD:third_party/veil")
    deadline = time.monotonic() + (7200 if "--wait" in sys.argv else 0)
    while True:
        try:
            verify("v" + version, sha)
            print(f"Verified Veil {version} at {sha} and all 28 binary digests")
            break
        except (ValueError, KeyError, subprocess.SubprocessError) as error:
            if time.monotonic() >= deadline:
                raise
            print(f"Veil {version} pending: {error}", flush=True)
            time.sleep(60)
