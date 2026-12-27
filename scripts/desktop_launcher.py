"""Build the independent launcher next to a finished desktop release."""
import os
from pathlib import Path
import plistlib
import subprocess


def build(root: Path, target: str, arch: str, directory: Path, version: str):
    system = {"macos": "darwin", "linux": "linux", "windows": "windows"}[target]
    cpu = {"x64": "amd64", "arm64": "arm64"}[arch]
    version = version.split("+", 1)[0]
    flags = f"-s -w -X main.baseVersion={version}"
    output = directory / "xveil-start"
    if target == "windows":
        flags += " -H=windowsgui"
        output = output.with_suffix(".exe")
    if target == "macos":
        contents = directory.parent / "xveil-start.app" / "Contents"
        output = contents / "MacOS" / "xveil-start"
        output.parent.mkdir(parents=True, exist_ok=True)
        (contents / "Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": "network.veil.xveil.launcher",
            "CFBundlePackageType": "APPL", "CFBundleExecutable": output.name,
            "CFBundleName": "xVeil Start", "CFBundleVersion": version,
            "CFBundleShortVersionString": version, "LSUIElement": True,
        }))
    subprocess.run(["go", "build", "-trimpath", "-buildvcs=false", "-ldflags", flags,
                    "-o", str(output.resolve()), "./cmd/launcher"],
                   cwd=root / "native" / "desktop-update", check=True,
                   env=dict(os.environ, GOOS=system, GOARCH=cpu, CGO_ENABLED="0",
                            GOWORK="off", GOFLAGS="", GOTOOLCHAIN="local"))
