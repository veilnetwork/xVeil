from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch
import warnings
import zipfile

from aot_build import _check_desktop_veil_abi, _publish_directory
from check_veil_abi import (
    BINDINGS, HEADER, RECOVERY_EXPORTS, VeilAbiFailure, check_apk_marker,
    read_contract, verify_loaded, verify_recovery,
)


class VeilAbiTest(unittest.TestCase):
    def test_current_contract_and_stale_generated_metadata(self):
        expected = read_contract()
        self.assertEqual(len(expected), 64)
        with tempfile.TemporaryDirectory() as directory:
            wrong = Path(directory) / "bindings.dart"
            source = BINDINGS.read_text()
            wrong.write_text(source.replace(expected.decode(), "0" * 64))
            with self.assertRaises(VeilAbiFailure):
                read_contract(HEADER, wrong)

    def test_missing_duplicate_and_non_literal_metadata(self):
        with tempfile.TemporaryDirectory() as directory:
            wrong = Path(directory) / "bindings.dart"
            expected = read_contract().decode()
            declaration = f"const String veilAbiContractHash = '{expected}';"
            for text in ("", declaration + declaration,
                         declaration.replace("';", "' + '';")):
                with self.subTest(text=text):
                    wrong.write_text(text)
                    with self.assertRaises(VeilAbiFailure):
                        read_contract(HEADER, wrong)

    def test_windows_header_line_endings_do_not_change_the_native_contract(self):
        with tempfile.TemporaryDirectory() as directory:
            header = Path(directory) / "veil_ffi.h"
            header.write_bytes(HEADER.read_bytes().replace(b"\r\n", b"\n").replace(b"\n", b"\r\n"))
            self.assertEqual(read_contract(header, BINDINGS), read_contract())
            header.write_bytes(header.read_bytes() + b"\n/* substantive change */")
            with self.assertRaises(VeilAbiFailure):
                read_contract(header, BINDINGS)

    def test_native_export_must_return_the_expected_hash(self):
        expected = read_contract()
        library = Mock()
        for got in (b"0" * 64, b"", None):
            library.veil_abi_contract_hash.return_value = got
            with self.assertRaises(VeilAbiFailure):
                verify_loaded(library, expected)
        library.veil_abi_contract_hash.return_value = expected
        verify_loaded(library, expected)
        with self.assertRaises(VeilAbiFailure):
            verify_loaded(object(), expected)

    def test_recovery_exports_must_be_declared_and_available(self):
        with tempfile.TemporaryDirectory() as directory:
            header = Path(directory) / "veil_ffi.h"

            def declare(exports):
                header.write_text("".join(f"void {symbol}(void);\n" for symbol in exports))

            complete = Mock(spec=list(RECOVERY_EXPORTS))
            declare(RECOVERY_EXPORTS)
            verify_recovery(complete, header)
            for missing in RECOVERY_EXPORTS:
                with self.subTest(missing=missing):
                    partial = [name for name in RECOVERY_EXPORTS if name != missing]
                    declare(partial)
                    with header.open("a") as stream:
                        stream.write(f"// {missing}()\n/*\nvoid {missing}(void);\n*/\n")
                    with self.assertRaisesRegex(VeilAbiFailure, f"header lacks {missing}$"):
                        verify_recovery(complete, header)
                    declare(RECOVERY_EXPORTS)
                    with self.assertRaisesRegex(VeilAbiFailure, f"library lacks {missing}$"):
                        verify_recovery(Mock(spec=partial), header)

    def test_apk_marker_is_checked_in_the_selected_abi_not_any_archive_member(self):
        with tempfile.TemporaryDirectory() as directory:
            apk = Path(directory) / "fixture.apk"
            abi = "arm64-v8a"
            entry = f"lib/{abi}/libveilclient_ffi.so"
            marker = read_contract() + b"\0"
            for entries in ([], [(entry, b"stale")],
                            [(entry, marker[:-1])],
                            [(entry, b"stale"), ("unrelated", marker)],
                            [(entry, marker), (entry, b"stale")]):
                with self.subTest(entries=len(entries)), warnings.catch_warnings():
                    warnings.simplefilter("ignore", UserWarning)
                    with zipfile.ZipFile(apk, "w") as archive:
                        for name, data in entries:
                            archive.writestr(name, data)
                    with self.assertRaises(VeilAbiFailure):
                        check_apk_marker(apk, abi)
            with zipfile.ZipFile(apk, "w") as archive:
                archive.writestr(entry, b"prefix" + marker + b"suffix")
            check_apk_marker(apk, abi)

    def test_desktop_bundle_checks_exact_library_and_missing_is_failure(self):
        for target, relative in (("windows", "veilclient_ffi.dll"),
                                 ("linux", "lib/libveilclient_ffi.so")):
            with self.subTest(target=target), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                with self.assertRaises(FileNotFoundError):
                    _check_desktop_veil_abi(root, target)
                library = root / relative
                library.parent.mkdir(parents=True, exist_ok=True)
                library.touch()
                with patch("aot_build.subprocess.run") as run:
                    _check_desktop_veil_abi(root, target)
                    self.assertIn("--recovery", run.call_args.args[0])
                    self.assertEqual(run.call_args.args[0][-1], str(library.resolve()))
                    self.assertTrue(run.call_args.kwargs["check"])

    def test_failed_desktop_check_preserves_previous_artifact(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source, previous = root / "source", root / "previous"
            source.mkdir()
            previous.mkdir()
            (source / "veilclient_ffi.dll").touch()
            (previous / "preserved").write_bytes(b"previous")
            with patch("aot_build._check_desktop_veil_abi",
                       side_effect=subprocess.CalledProcessError(1, "fixture")):
                with self.assertRaises(subprocess.CalledProcessError):
                    _publish_directory(source, previous, target="windows")
            self.assertEqual((previous / "preserved").read_bytes(), b"previous")
            self.assertFalse(list(root.glob(".xveil-aot-publish-*")))

    @unittest.skipUnless(sys.platform.startswith("linux") and shutil.which("cc"),
                         "Requires a native Linux C compiler and loader")
    def test_linux_loader_rejects_real_stale_shared_library_before_export(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            bundle = root / "bundle"
            library = bundle / "lib/libveilclient_ffi.so"
            library.parent.mkdir(parents=True)
            source = root / "fixture.c"

            def compile_hash(value, exports=RECOVERY_EXPORTS):
                source.write_text(f'const char *veil_abi_contract_hash(void) {{ return "{value}"; }}\n'
                                  + '\n'.join(f'void {name}(void) {{}}' for name in exports))
                subprocess.run(["cc", "-fPIC", "-shared", str(source), "-o", str(library)],
                               check=True, capture_output=True)

            compile_hash(read_contract().decode(), exports=())
            with self.assertRaises(subprocess.CalledProcessError):
                _check_desktop_veil_abi(bundle, "linux")
            compile_hash(read_contract().decode())
            _check_desktop_veil_abi(bundle, "linux")
            previous = root / "previous"
            previous.mkdir()
            (previous / "preserved").write_bytes(b"previous")
            compile_hash("0" * 64)
            with self.assertRaises(subprocess.CalledProcessError):
                _publish_directory(bundle, previous, target="linux")
            self.assertEqual((previous / "preserved").read_bytes(), b"previous")


if __name__ == "__main__":
    unittest.main()
