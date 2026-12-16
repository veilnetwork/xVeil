"""Package the assets verified by the service worker builder for static hosting."""
import hashlib
import json
from pathlib import Path
import re
from zipfile import ZipFile, ZIP_DEFLATED, ZipInfo

root = Path(__file__).resolve().parents[1] / "build" / "web"
worker = (root / "sw.js").read_bytes()
files = json.loads(re.search(rb"^const files = (.+);$", worker, re.M)[1])
expected = re.search(rb"const version = prefix \+ '([a-f0-9]{64})';", worker)[1]
actual = hashlib.sha256()
archive = root.parent / "xveil-web-preview.zip"
tmp = archive.with_suffix(".tmp")
try:
    with ZipFile(tmp, "w") as out:
        for name in [*files, "sw.js"]:
            path = (root / name).resolve()
            if root not in path.parents or path.relative_to(root).as_posix() != name:
                raise ValueError("Invalid asset path")
            data = path.read_bytes()
            if name != "sw.js":
                actual.update(name.encode())
                actual.update(data)
            if str(Path.home()).encode() in data or b"/private/tmp/" in data:
                raise ValueError("Local path in " + name)
            entry = ZipInfo(name)
            entry.external_attr = 0o100644 << 16
            out.writestr(entry, data, compress_type=ZIP_DEFLATED)
    if actual.hexdigest().encode() != expected:
        raise ValueError("Web assets changed after cache generation")
    tmp.replace(archive)
finally:
    tmp.unlink(missing_ok=True)
print(hashlib.sha256(archive.read_bytes()).hexdigest(), archive.name)
