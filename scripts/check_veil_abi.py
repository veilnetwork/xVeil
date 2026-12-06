#!/usr/bin/env python3
"""Compare a loadable Veil library with the current generated Dart/C ABI.

Run in a separate process on a host of the library's architecture. Only the
argument-free contract function is invoked; no node is started.
"""
from __future__ import annotations

from contextlib import nullcontext
import argparse
import ctypes
import hashlib
import os
from pathlib import Path
import re
import sys
import zipfile


ROOT = Path(__file__).resolve().parents[1]
VEIL = ROOT / "third_party/veil"
HEADER = VEIL / "crates/veilclient-ffi/include/veil_ffi.h"
BINDINGS = VEIL / "flutter/veil_flutter/lib/src/abi_contract.dart"


class VeilAbiFailure(ValueError):
    pass


def read_contract(header: Path = HEADER, bindings: Path = BINDINGS) -> bytes:
    try:
        raw = header.read_bytes()
        source = bindings.read_text(encoding="utf-8")
    except (OSError, UnicodeError):
        raise VeilAbiFailure("current Veil ABI metadata unavailable") from None
    hashes = re.findall(r"const\s+String\s+veilAbiContractHash\s*=\s*'([0-9a-f]{64})'\s*;", source)
    # Git's Windows checkout can convert the generated header to CRLF
    # without changing the C ABI or the generated Rust/Dart hash constants.
    # Accept only the actual bytes or their canonical LF form.
    candidates = {hashlib.sha256(raw).hexdigest(),
                  hashlib.sha256(raw.replace(b"\r\n", b"\n")).hexdigest()}
    if len(hashes) != 1 or hashes[0] not in candidates:
        raise VeilAbiFailure("Veil Dart ABI does not match the generated C header")
    return hashes[0].encode("ascii")


def verify_loaded(library, expected: bytes) -> None:
    try:
        contract = library.veil_abi_contract_hash
    except AttributeError:
        raise VeilAbiFailure("Veil library lacks the ABI contract export") from None
    contract.argtypes = []
    contract.restype = ctypes.c_char_p
    if contract() != expected:
        raise VeilAbiFailure("Veil native and Dart ABI mismatch")


def check_library(library: Path) -> None:
    expected = read_contract()
    try:
        resolved = library.resolve(strict=True)
        # Restrict dependent DLL lookup to the selected bundle and the system
        # loader's normal trusted paths. Do not alter process-wide PATH.
        directory = os.add_dll_directory(str(resolved.parent)) if os.name == "nt" else nullcontext()
        with directory:
            handle = ctypes.CDLL(str(resolved))
            verify_loaded(handle, expected)
    except OSError:
        raise VeilAbiFailure("Veil native library cannot be loaded") from None


def check_apk_marker(apk: Path, abi: str) -> None:
    """Catch stale Android binaries without executing a foreign-arch ELF.

    The generated Rust CStr survives stripping. Its presence is necessary,
    not sufficient; the on-device loader still calls and compares the
    exported function. Reject duplicate entries as an ambiguous artifact.
    """
    expected = read_contract() + b"\0"
    entry = f"lib/{abi}/libveilclient_ffi.so"
    try:
        with zipfile.ZipFile(apk) as archive:
            entries = [info for info in archive.infolist() if info.filename == entry]
            if len(entries) != 1:
                raise VeilAbiFailure("Veil APK library missing or duplicated")
            if expected not in archive.read(entries[0]):
                raise VeilAbiFailure("Veil APK library lacks the current ABI marker")
    except (OSError, zipfile.BadZipFile):
        raise VeilAbiFailure("Veil APK library cannot be read") from None


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("library", type=Path)
    args = parser.parse_args()
    try:
        check_library(args.library)
    except VeilAbiFailure as error:
        print(f"Veil ABI check failed: {error}", file=sys.stderr)
        return 1
    print("OK: loaded Veil ABI matches generated Dart/C contract")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
