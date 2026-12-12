"""Build the daemon with the same validated public time pins as the GUI."""

from __future__ import annotations

import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from urllib.parse import urljoin

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from builder import parse_publication_time  # noqa: E402


def stage(root: Path, work: Path, pins: dict) -> None:
    # dart build cli does not forward VM -D values to the AOT compiler.
    # Generate the constant in an isolated copy. Never edit the checkout
    # or accept a runtime override of the witness trust roots.
    for folder in ('bin', 'lib'):
        shutil.copytree(root / folder, work / folder)
    for name in ('pubspec.yaml', 'pubspec.lock'):
        shutil.copyfile(root / name, work / name)
    tool = work / '.dart_tool'
    tool.mkdir()
    original = root / '.dart_tool'
    shutil.copyfile(original / 'package_graph.json', tool / 'package_graph.json')
    packages = json.loads((original / 'package_config.json').read_text())
    for package in packages['packages']:
        if package['name'] == 'xveil':
            package['rootUri'] = '../'
        else:
            package['rootUri'] = urljoin(
                (original / 'package_config.json').as_uri(), package['rootUri'])
    (tool / 'package_config.json').write_text(json.dumps(packages))
    source = work / 'lib/data/node/publication_time_config.dart'
    value = json.dumps(pins, separators=(',', ':'))
    # Only literal IP endpoints and hexadecimal strings pass validation.
    if "'" in value:
        raise ValueError('invalid publication time literal')
    source.write_text(f"const configuredPublicationTime = r'{value}';\n")


def build(output: Path) -> None:
    raw = os.environ.get('XVEIL_PUBLICATION_TIME', '').strip()
    command = ['dart', 'build', 'cli', '--target=bin/xveil.dart', f'--output={output.resolve()}']
    if not raw:
        subprocess.run(command, cwd=ROOT, check=True)
        return
    pins = parse_publication_time(raw)
    with tempfile.TemporaryDirectory(prefix='xveil-cli-') as name:
        work = Path(name)
        stage(ROOT, work, pins)
        subprocess.run(command, cwd=work, check=True)
        executable = output / 'bundle/bin' / ('xveil.exe' if os.name == 'nt' else 'xveil')
        if json.dumps(pins, separators=(',', ':')).encode() not in executable.read_bytes():
            raise RuntimeError('compiled daemon is missing the configured publication time pins')


if __name__ == '__main__':
    build(Path(sys.argv[1]))
