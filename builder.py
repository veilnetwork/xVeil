#!/usr/bin/env python3
"""Build xVeil for a target, native libraries included.

    ./builder.py [target] [--debug|--release] [--dry-run]

`target` defaults to this machine's own system and may be android, linux,
windows, macos or ios. Release unless you say `--debug`. Runs on Windows,
Linux and macOS.

Run `prepare.py` first on a machine that has not built this before.

Where a shell script already exists it is called rather than reimplemented:
those carry deployment targets, staging paths, entitlements and signing
workarounds that were expensive to learn. Windows has no such scripts, so its
commands are spelled out here, mirroring BUILDING.md.
"""

from __future__ import annotations

import ipaddress
import json
import os
import platform
import re
import shutil
import subprocess
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "scripts"))

from xveil_build_support import (  # noqa: E402
    ROOT,
    Step,
    guard,
    have,
    host,
    main,
    newer_source,
    resolve,
    sh,
    verify_media_engine,
)

VEIL = os.path.join("third_party", "veil")
HV = os.path.join("third_party", "hidden-volume")


def seed_feature(release: bool) -> str:
    """The veil cargo feature naming this build's network.

    One rule, four build paths: `scripts/veil-network.sh` is the shell half and
    `lib/data/node/network_flavor.dart` the Dart half, and all of them read the
    same environment variable. A debug build without a seed feature is not
    neutral — veil hands `debug_assertions` the production list — so every path
    states its posture rather than leaving it to a default.
    """
    network = os.environ.get("XVEIL_NETWORK") or ("prod" if release else "testnet")
    try:
        return {"prod": "production-seeds", "testnet": "testnet-seeds"}[network]
    except KeyError:
        raise SystemExit(f"unknown XVEIL_NETWORK={network} (want prod|testnet)")


def _apple_signing_available() -> bool:
    """Whether a normal signed Apple build can even be attempted.

    A provisioning profile is what the restricted VPN entitlement needs, and
    without an Apple account none can be minted — so the plain
    `flutter build macos` fails at signing after compiling everything. Better
    to notice here and take the ad-hoc path than to spend the compile first.
    """
    profiles = os.path.expanduser("~/Library/MobileDevice/Provisioning Profiles")
    return os.path.isdir(profiles) and bool(os.listdir(profiles))


def _whisper_script(target: str) -> str | None:
    name = {
        "android": "build_veil_whisper_android.sh",
        "linux": "build_veil_whisper_linux.sh",
        "macos": "build_veil_whisper_macos.sh",
        "windows": "build_veil_whisper_windows.sh",
    }.get(target)
    if not name:
        return None
    path = os.path.join(ROOT, "native", "whisper", name)
    return path if os.path.isfile(path) else None


def _copy(source: str, destination_dir: str) -> None:
    os.makedirs(os.path.join(ROOT, destination_dir), exist_ok=True)
    shutil.copy2(os.path.join(ROOT, source), os.path.join(ROOT, destination_dir))
    print(f"    staged {os.path.basename(source)} -> {destination_dir}")


def _path_remap_env(*, msvc: bool = False) -> dict[str, str]:
    """Keep the builder's absolute paths out of the shipped binaries.

    rustc bakes the source path of every panic site into the library — for
    dependencies that is `$HOME/.cargo/registry/...`, so a release APK carried
    the builder's account name 186 times. Nothing reads those strings at
    runtime; they exist for backtraces, and a remapped prefix serves that
    purpose just as well while making the build reproducible across machines.

    `CARGO_BUILD_RUSTFLAGS` rather than `RUSTFLAGS` so an operator who sets
    RUSTFLAGS for their own reasons still wins. The .so is produced by each
    plugin's gradle cargo-ndk task during `flutter build`, several processes
    below this one, which is why this is an environment variable and not a
    command-line flag.
    """
    home = os.path.expanduser("~")
    # Longest prefix first: cargo lives under home, and rustc applies the
    # mappings in order.
    remaps = [
        f"--remap-path-prefix={os.path.join(home, '.cargo')}=/cargo",
        f"--remap-path-prefix={ROOT}=/xveil",
        f"--remap-path-prefix={home}=/build",
    ]
    existing = os.environ.get("CARGO_BUILD_RUSTFLAGS", "").strip()
    # `--remap-path-prefix` is a rustc flag and stops there. Crates that
    # compile C through cc-rs (aws-lc-sys is the big one) embed their own
    # __FILE__ strings, so the C and C++ compilers need the equivalent or the
    # account name simply moves from the Rust frames to the C ones.
    # clang-cl ignores the GNU-driver spelling, while ring's ARM64 assembly
    # calls GNU-driver clang directly and cannot accept /clang: options.
    # Both drivers accept these explicit frontend maps.
    # Forward slashes also survive cc-rs's shell-style flag parsing on Windows.
    prefix = home.replace("\\", "/") if msvc else home
    maps = (["-Xclang", f"-fmacro-prefix-map={prefix}=/build",
             "-Xclang", f"-fdebug-prefix-map={prefix}=/build"] if msvc else
            [f"-ffile-prefix-map={prefix}=/build"])
    cmap = " ".join('"' + flag + '"' if any(char.isspace() for char in flag)
                    else flag for flag in maps)
    env = {"CARGO_BUILD_RUSTFLAGS": " ".join(filter(None, [existing, *remaps]))}
    for var in ("CFLAGS", "CXXFLAGS"):
        env[var] = " ".join(filter(None, [os.environ.get(var, "").strip(), cmap]))
    if msvc:
        # The workspace's generic CC/CXX defaults select GNU-driver clang.
        # Use the same target-scoped MSVC driver as the SDK release workflow,
        # leaving cross-platform builds (e.g. Android on Windows) unchanged.
        for arch in ("x86_64", "aarch64"):
            for var in ("CC", "CXX"):
                env[f"{var}_{arch}_pc_windows_msvc"] = "clang-cl"
    return env


def _build_env(*, msvc: bool = False, **extra: str) -> dict[str, str]:
    """The path remap, plus whatever else this particular step needs.

    Every step that compiles anything gets the remap; the platform variables
    ride along rather than replacing it. This exists because they were spelled
    separately: the linux and windows flutter steps carried
    `env=_engine_policy_env(release)` and therefore carried no remap, and
    nothing about `env=` at a call site says which of the two was meant.
    """
    return {**_path_remap_env(msvc=msvc), **extra}


def _diagnostic_log_define() -> list[str]:
    """Keep the diagnostic log in a RELEASE build, when asked.

    `devLog` is dead-code-eliminated by `dart.vm.product`, which is what makes
    a distribution build carry none of the node ids, message ids and byte
    counts its lines are full of. That is the right default and it is also why
    nobody can send us a log: the person hitting the crash is running the build
    that cannot write one.

    So this is the same artifact — release AOT, production network, same code
    paths and the same timing — with the trace put back and written to a file
    beside the binary. A true `--debug` build would answer a different
    question: it is JIT, it is slower, and a race that only happens at release
    speed may simply not happen in it.

    Passed through from the environment rather than always on, and applied
    beside [_debug_hook_define] at every call site — the comment there records
    what happens when six lines like these are copied per platform instead.
    """
    if os.environ.get("XVEIL_RELEASE_LOG", "").lower() not in ("1", "true", "yes"):
        return []
    return ["--dart-define=XVEIL_RELEASE_LOG=true"]


def _diagnostic_report_define(release: bool) -> list[str]:
    """A privacy-filtered in-memory report, independent of raw developer logs."""
    if os.environ.get("XVEIL_DIAGNOSTICS", "").lower() not in ("1", "true", "yes"):
        return []
    if not release:
        raise SystemExit("XVEIL_DIAGNOSTICS requires a release AOT build")
    for unsafe in ("XVEIL_RELEASE_LOG", "XVEIL_DEBUG_HOOK", "VEIL_MEDIA_TEST_HOOKS"):
        if os.environ.get(unsafe, "").lower() in ("1", "true", "yes"):
            raise SystemExit(f"XVEIL_DIAGNOSTICS cannot be combined with {unsafe}")
    return ["--dart-define=XVEIL_DIAGNOSTICS=true"]


def _debug_hook_define() -> list[str]:
    """The stand hook, passed through from the environment. Empty unless asked.

    The hook is COMPILE-time: soak_hook.dart reads a `bool.fromEnvironment`, so
    a build made without the define has no hook and no way to gain one. What
    that looks like from outside is a node that never bootstrapped — no port
    answers, no runtime key is written — which is where the search then goes.

    A function rather than the same six lines per platform, because those six
    lines were copied and the copy was missed three times over: Android came up
    mute until 948adbb, Linux until the comment in `_linux` was written, and
    macOS was mute for every build on a machine with an Apple account the whole
    time — the SIGNED branch never had it, while the comments in the other two
    asserted that macOS already did. Passed through rather than always on: a
    debug build is still an ordinary build unless someone asks for a stand.
    """
    if os.environ.get("XVEIL_DEBUG_HOOK", "").lower() not in ("1", "true", "yes"):
        return []
    defines = ["--dart-define=XVEIL_DEBUG_HOOK=true"]
    # The port is a COMPILE-TIME define (int.fromEnvironment), so a stand that
    # needs two instances on ONE machine cannot separate them at launch — both
    # bind the platform default and the second one silently loses. Passing it
    # through here is what makes a second desktop build addressable at all.
    port = os.environ.get("XVEIL_DEBUG_HOOK_PORT", "").strip()
    if port:
        if not port.isdigit():
            raise SystemExit(f"XVEIL_DEBUG_HOOK_PORT must be a number, got {port!r}")
        defines.append(f"--dart-define=XVEIL_DEBUG_HOOK_PORT={port}")
    return defines


def _network_define() -> list[str]:
    """Carry `XVEIL_NETWORK` into the BUILD, for the platforms with no environment.

    The Dart half reads the variable from the process environment, which a
    phone does not have — so `XVEIL_NETWORK=prod builder.py android --debug`
    used to compile the native half for production while the Dart half kept
    the debug default and loaded the testnet assets and PSK. Two halves of one
    choice, disagreeing, which `network_flavor.dart` exists to prevent.

    Emitted only when the variable is set, so an ordinary build is unchanged.
    """
    network = os.environ.get("XVEIL_NETWORK", "").strip()
    if not network:
        return []
    # Validated here rather than at the far end: a typo must fail the build,
    # not quietly pick a network. `seed_feature` owns the same table.
    if network not in ("prod", "testnet"):
        raise SystemExit(f"unknown XVEIL_NETWORK={network} (want prod|testnet)")
    return [f"--dart-define=XVEIL_NETWORK={network}"]


def _publication_time_define() -> list[str]:
    """Pass the deployment's public witness pins to Dart on each platform."""
    raw = os.environ.get("XVEIL_PUBLICATION_TIME", "").strip()
    if not raw:
        return []
    config = parse_publication_time(raw)
    return ["--dart-define=XVEIL_PUBLICATION_TIME=" + json.dumps(config, separators=(",", ":"))]


def parse_publication_time(raw: str) -> dict:
    """Validate the same pins for build plans and live checks."""
    hex32 = re.compile(r"[0-9a-fA-F]{64}").fullmatch
    try:
        config = json.loads(raw)
        if set(config) != {"scope", "witnesses"} or not hex32(config["scope"]):
            raise ValueError
        witnesses = config["witnesses"]
        if not isinstance(witnesses, list) or len(witnesses) != 3:
            raise ValueError
        keys = set()
        addresses = set()
        route = "node_id" if "node_id" in witnesses[0] else "address"
        for witness in witnesses:
            if set(witness) != {route, "public_key"}:
                raise ValueError
            key = witness["public_key"].lower()
            if not hex32(key) or key == "0" * 64:
                raise ValueError
            if route == "node_id":
                node = witness["node_id"].lower()
                if not hex32(node) or node == "0" * 64:
                    raise ValueError
                keys.add(key)
                addresses.add(node)
                continue
            endpoint = re.fullmatch(r"(\[[^\]]+\]|[^:]+):([0-9]{1,5})", witness["address"])
            if endpoint is None:
                raise ValueError
            host, port = endpoint.groups()
            address = ipaddress.ip_address(host[1:-1] if host.startswith("[") else host)
            # Match IPv4 endpoints even if a second pin uses an IPv6 alias.
            canonical = getattr(address, "ipv4_mapped", None) or address
            if "%" in host or canonical.is_unspecified or canonical.is_multicast:
                raise ValueError
            if (address.version == 6) != host.startswith("[") or not 1 <= int(port) <= 65535:
                raise ValueError
            keys.add(key)
            addresses.add((canonical, int(port)))
        if len(keys) != 3 or len(addresses) != 3:
            raise ValueError
    except (AttributeError, KeyError, TypeError, ValueError):
        raise SystemExit(
            "XVEIL_PUBLICATION_TIME requires a 32-byte hex scope and three "
            "distinct public keys and either node IDs or literal IP:port witness endpoints"
        ) from None
    return config


def _pubspec_version() -> str:
    """The version the error report will name.

    Read here rather than passed by hand: a report saying "dev" cannot be tied
    to anything a tester actually has, and a literal in the source goes stale
    the first time someone forgets to bump it.
    """
    from xveil_build_support import Abort

    with open(os.path.join(ROOT, "pubspec.yaml"), encoding="utf-8") as handle:
        for line in handle:
            if not line.startswith("version:"):
                continue
            # `version: "1.2.3+4"  # bump` is valid YAML, and taking the rest
            # of the line verbatim produced a string nothing can compare. What
            # lands in --dart-define decides whether the app can name itself
            # at all: an unparseable version reports as "dev".
            value = line.split(":", 1)[1].split("#", 1)[0].strip()
            value = value.strip("\"'")
            if not re.fullmatch(r"\d+\.\d+\.\d+(\+[0-9A-Za-z.-]+)?", value):
                raise Abort(f"pubspec.yaml version is not a version: {value!r}")
            rc = os.environ.get("XVEIL_RC_ID", "")
            if rc:
                if not re.fullmatch(r"[0-9]+", rc):
                    raise Abort("invalid XVEIL_RC_ID (expected run ID)")
                # Build metadata keeps the native OS version and stable
                # update ordering unchanged, but identifies the tested build.
                value += (".rc." if "+" in value else "+rc.") + rc
            return value

    raise Abort("cannot read 'version:' from pubspec.yaml")


def _native_version_defines() -> list[str]:
    """Name the checked-out native revisions actually used by this build."""
    if os.environ.get("XVEIL_AOT_WORKSPACE_CHILD") == "1":
        from pathlib import Path
        from aot_build import child_marker

        versions = child_marker(Path(ROOT))["native_versions"]
        return [f"--dart-define={name}={versions[name]}" for name in (
            "XVEIL_VEIL_VERSION", "XVEIL_HV_VERSION")]
    result = []
    for name, directory in (
        ("XVEIL_VEIL_VERSION", VEIL),
        ("XVEIL_HV_VERSION", HV),
    ):
        try:
            value = subprocess.check_output(
                ["git", "-C", os.path.join(ROOT, directory),
                 "describe", "--tags", "--always", "--dirty"],
                text=True, stderr=subprocess.DEVNULL,
            ).strip()
        except (OSError, subprocess.CalledProcessError):
            value = "?"
        result.append(f"--dart-define={name}={value}")
    return result


def _check_android_signing() -> None:
    """Refuse to call a debug-signed APK a release.

    Gradle now refuses this itself (audit X-13): a release build without
    android/key.properties fails outright unless -PxveilAllowDebugSigning=true
    was passed on purpose. This check stays as the backstop for exactly that
    case — the escape hatch can be left behind in android/gradle.properties,
    and then gradle is doing what it was told while the result is still not
    distributable.

    Without android/key.properties gradle used to fall back to the debug key.
    It did warn, but a warning in the middle of a two-minute build is not one
    anyone reads — this is checked at the END, where it cannot scroll past.

    Two consequences, both permanent: an update can never be shipped over it
    (Android treats a different signing key as a different app, so testers
    would have to uninstall and lose their identity and history), and anyone
    can build an APK that installs over yours.
    """
    if os.path.isfile(os.path.join(ROOT, "android", "key.properties")):
        print("    signed with the key from android/key.properties")
        return
    raise RuntimeError(
        "DEBUG-SIGNED — do not hand this out.\n"
        "    android/key.properties is missing, so gradle used the debug key.\n"
        "    Create the keystore once and keep it safe; it is the app's\n"
        "    identity for as long as the app exists:\n"
        "      keytool -genkey -v -keystore ~/xveil-release.jks \\\n"
        "        -keyalg RSA -keysize 4096 -validity 10000 -alias xveil\n"
        "    then write android/key.properties with storeFile, storePassword,\n"
        "    keyPassword and keyAlias. Both files are gitignored."
    )


# libveil_media.so is NOT built by any gradle task: it is a prebuilt staged
# into android/app/src/main/jniLibs/<abi>/ by veil_media/android/
# build_veil_media_so.sh, which needs a from-source WebRTC checkout on an
# x86_64 Linux host. That script builds arm64 ONLY, so arm64-v8a is the one ABI
# whose APK can carry the media engine at all.
# Every ABI the release APK ships. It was arm64 alone for a long time, and the
# reason was real: nothing else could carry the media engine. See
# `_RELEASE_APK_ABIS`.
_MEDIA_ABIS = ("arm64-v8a", "armeabi-v7a", "x86_64")
_MEDIA_SO = "libveil_media.so"
_MEDIA_STAGE_DIR = os.path.join("android", "app", "src", "main", "jniLibs")
_MEDIA_BUILD_SCRIPT = os.path.join(
    VEIL, "flutter", "veil_media", "android", "build_veil_media_so.sh"
)
# Listed because their absence is exactly as silent and exactly as fatal: no
# network, no store. Only ONE of the two is produced by a gradle cargo-ndk task
# (see _ANDROID_NATIVE).
_REQUIRED_EVERY_ABI = ("libveilclient_ffi.so", "libhidden_volume_ffi.so")

# The Rust trees each native library is built from. Used to ask the only
# question that matters about a built artifact: is it older than the code it
# claims to be?
_HV_SOURCES = [
    os.path.join(ROOT, HV, "crates"),
    os.path.join(ROOT, HV, "Cargo.toml"),
    os.path.join(ROOT, HV, "Cargo.lock"),
]
_VEIL_SOURCES = [
    os.path.join(ROOT, VEIL, "crates"),
    os.path.join(ROOT, VEIL, "veilclient"),
    os.path.join(ROOT, VEIL, "veilcore"),
    os.path.join(ROOT, VEIL, "Cargo.toml"),
    os.path.join(ROOT, VEIL, "Cargo.lock"),
]

# (library, staging dir, its sources, what rebuilds it).
#
# The two plugins are NOT symmetric and the asymmetry is the whole defect.
# veil_flutter's gradle module runs cargo-ndk on every `flutter build apk`;
# hidden_volume's module has no cargo step at all and simply bundles whatever
# already sits in its gitignored jniLibs/. So for one of them "gradle ran"
# means "the library is current" and for the other it means nothing.
_ANDROID_NATIVE = (
    (
        "libhidden_volume_ffi.so",
        os.path.join(
            HV, "experimental", "flutter_plugin", "hidden_volume",
            "android", "src", "main", "jniLibs",
        ),
        _HV_SOURCES,
        "scripts/build-mobile.sh android   (needs bash + cargo-ndk + ANDROID_NDK_HOME)",
    ),
    (
        "libveilclient_ffi.so",
        os.path.join(VEIL, "flutter", "veil_flutter", "android", "src", "main", "jniLibs"),
        _VEIL_SOURCES,
        "flutter build apk   (its gradle module runs cargo-ndk; unset VEIL_SKIP_CARGO)",
    ),
)


def _check_android_native_fresh() -> None:
    """Refuse to package a native library older than the code it stands for.

    Existence was already checked; that is not the same question. A .so from
    2026-08-02 exists just as convincingly as one built a minute ago, and the
    APK that shipped it was honestly green — the storage format had moved
    underneath it and the runtime checksum guard refused to open the container,
    which a device shows as onboarding simply failing.

    Run AFTER the flutter build: gradle produces veil_flutter's .so during it,
    and hidden_volume's is produced by the step at the top of this plan or by
    nothing at all.
    """
    problems: list[str] = []
    for soname, stage_dir, sources, cure in _ANDROID_NATIVE:
        stage = os.path.join(ROOT, stage_dir)
        staged = []
        if os.path.isdir(stage):
            for abi in sorted(os.listdir(stage)):
                path = os.path.join(stage, abi, soname)
                if os.path.isfile(path):
                    staged.append((abi, path))
        if not staged:
            problems.append(f"{soname}: nothing staged under {stage_dir}\n      fix: {cure}")
            continue
        # Only the ABIs this build actually PACKAGES. The release APK is
        # arm64-only (`_RELEASE_APK_ABIS`), and gradle rebuilds only that
        # slice, so an armeabi-v7a left over from before the ABI list narrowed
        # is permanently older than the tree and would fail this check for
        # ever. A gate that blocks correct builds is a gate somebody switches
        # off, and then it protects nothing — so it asks about what ships, and
        # names the leftovers separately instead of failing on them.
        shipped = [(abi, path) for abi, path in staged if abi in _RELEASE_APK_ABIS]
        leftover = [abi for abi, _ in staged if abi not in _RELEASE_APK_ABIS]
        if not shipped:
            problems.append(
                f"{soname}: nothing staged for {', '.join(_RELEASE_APK_ABIS)}"
                f"\n      fix: {cure}"
            )
            continue
        stale = []
        for abi, path in shipped:
            newer = newer_source(path, sources)
            if newer:
                stale.append(f"{abi} is older than {os.path.relpath(newer, ROOT)}")
        if stale:
            problems.append(
                f"{soname}: " + "; ".join(stale) + f"\n      fix: {cure}"
            )
        else:
            print(
                f"    {soname}: {len(shipped)} shipped ABI(s), each newer than "
                "its Rust source"
                + (
                    f" (not packaged, not checked: {', '.join(sorted(leftover))})"
                    if leftover
                    else ""
                )
            )
    if problems:
        raise RuntimeError(
            "NATIVE LIBRARIES ARE STALE — this APK would ship code that was not\n"
            "    built from this tree.\n    "
            + "\n    ".join(problems)
        )


def _check_linux_native_fresh(release: bool) -> None:
    """The same question for the Linux bundle.

    veil_flutter's linux CMakeLists copies both .so straight out of each
    submodule's target/<profile>/ and only checks that they EXIST, so a bundle
    built without running build-native.sh first carries whatever was there.
    """
    profile = "release" if release else "debug"
    problems: list[str] = []
    for soname, submodule, sources in (
        ("libhidden_volume_ffi.so", HV, _HV_SOURCES),
        ("libveilclient_ffi.so", VEIL, _VEIL_SOURCES),
    ):
        path = os.path.join(ROOT, submodule, "target", profile, soname)
        if not os.path.isfile(path):
            problems.append(f"{soname}: not built at {os.path.relpath(path, ROOT)}")
            continue
        newer = newer_source(path, sources)
        if newer:
            problems.append(
                f"{soname}: older than {os.path.relpath(newer, ROOT)}"
            )
        else:
            print(f"    {soname}: newer than its Rust source")
    if problems:
        raise RuntimeError(
            "NATIVE LIBRARIES ARE STALE — the bundle copies these straight out\n"
            "    of each submodule's target/, so it would ship code that was not\n"
            "    compiled from this tree.\n    "
            + "\n    ".join(problems)
            + "\n    fix: scripts/build-native.sh"
            + (" --release" if release else "")
        )
# All three, since 2026-08-28. It was arm64-v8a alone, deliberately, and the
# reason was not caution: armeabi-v7a and x86_64 built fine and were published
# through v0.9.1, but neither could carry the media engine, so voice messages,
# video notes, calls and speech-to-text were dead in them. An APK that looks
# like the app and quietly cannot do half of it is worse than no APK.
#
# What changed is that the two missing halves were built, not waived:
#   * libveil_media.so — the WebRTC SDK slices for both ABIs are published now
#     (they were blocked by a link script that named aarch64 by hand and by a
#     CI step that deleted the runner's NDK), and the engine job builds all
#     three;
#   * libveil_whisper.so — build_veil_whisper_android.sh takes ANDROID_ABI and
#     whisper.cpp builds for both. armeabi-v7a was the doubtful one and it
#     compiled; each library was checked by its ELF e_machine, not by the
#     directory it sits in.
# libveil_translate.so is not in the APK on any ABI, so it is not a gap here.
#
# The guard that keeps this honest is `_verify_release_apks`: it opens each APK
# and requires the media engine in every ABI it ships, so widening this tuple
# without the libraries fails the build instead of shipping a hollow one.
_RELEASE_APK_ABIS = ("arm64-v8a", "armeabi-v7a", "x86_64")


def _staged_media_so(abi: str) -> str:
    return os.path.join(ROOT, _MEDIA_STAGE_DIR, abi, _MEDIA_SO)


def _check_media_provenance(binary: str, *, provenance: str | None = None) -> None:
    """Use the same source and byte checks as CI, including packaged copies."""
    verify_media_engine(binary, source_root=ROOT, provenance=provenance)


def _check_staged_media_provenance(platform: str) -> None:
    paths = ([_staged_media_so(abi) for abi in _MEDIA_ABIS] if platform == 'android'
             else [os.path.join(ROOT, _LINUX_ENGINE_STAGE if platform == 'linux' else _WINDOWS_ENGINE_STAGE)])
    for path in paths:
        _check_media_provenance(path)


def _check_media_staged() -> None:
    """Refuse to start an Android build without its mandatory startup engine.

    The prebuilt is gitignored, so a FRESH CLONE has nothing here and nothing
    downstream notices: gradle packages whatever ABI directories exist. Android
    camera/renderer class initialization now loads it while MainActivity starts,
    so a missing engine can terminate even a debug app before its first screen.

    Checked before the build rather than only after it because the build costs
    minutes and this costs a stat call.
    """
    missing = [abi for abi in _MEDIA_ABIS if not os.path.isfile(_staged_media_so(abi))]
    if not missing:
        for abi in _MEDIA_ABIS:
            print(f"    {abi}/{_MEDIA_SO} staged")
        return
    where = ", ".join(f"{_MEDIA_STAGE_DIR}/{abi}/{_MEDIA_SO}" for abi in missing)
    raise RuntimeError(
        f"MISSING {_MEDIA_SO} for {', '.join(missing)} — this build would ship\n"
        "    an ABI without call media, which is the failure this check exists\n"
        "    for: the APK can install but terminate before its first screen.\n"
        f"    Expected at {where}\n"
        "    It is gitignored, so a fresh clone never has it. Voice messages,\n"
        "    video notes, in-chat video, calls and speech-to-text all load it;\n"
        "    without it each one throws 'library libveil_media.so not found'.\n"
        "    Restore the verified engine from the pinned release, or\n"
        "    rebuild it on an x86_64 Linux host with a WebRTC checkout:\n"
        f"      WEBRTC_BUILD=~/webrtc-android {_MEDIA_BUILD_SCRIPT}"
    )


def _symbol_check_argv(path: str) -> list[str]:
    """How to invoke the symbol check, resolved the way every other step is.

    Not a bare "bash". On Windows that is C:\\Windows\\System32\\bash.exe — the
    WSL launcher — which with no distro installed prints "Windows Subsystem for
    Linux has no installed distributions" and exits 1.

    Exit 1 is the code the caller reads as "the engine is missing symbols". So
    the unresolved spelling does not merely skip the check on Windows: it fails
    an Android release there, accusing a perfectly good engine, in a message
    that would name symbols nobody ever looked at. resolve() finds the bash
    that Git for Windows ships, which is the one meant here.
    """
    argv = sh("scripts/check-media-symbols.sh", path)
    return [resolve(argv[0]), *argv[1:]]


def _media_symbols_verdict(path: str, *, label: str) -> list[str]:
    """Run the symbol check over one engine and turn its answer into problems.

    Three answers, deliberately not two — scripts/check-media-symbols.sh
    separates "symbols are missing" (1) from "I could not read this file" (2),
    and so does this. A host whose nm cannot open an aarch64 ELF has told us
    nothing about the engine, and reporting that as a clean bill of health is
    how a check earns being switched off. It prints NOT CHECKED instead, in the
    spelling used for every other unasked question in this build.

    The script reads ELF, Mach-O and Mach-O static archives, which is why the
    same function serves the .so out of an APK and the .a staged for iOS.
    """
    import subprocess

    script = os.path.join(ROOT, "scripts", "check-media-symbols.sh")
    if not os.path.isfile(script) or not have("bash"):
        print(f"    {label}: symbols NOT CHECKED — needs bash and {script}")
        return []

    done = subprocess.run(
        _symbol_check_argv(path), capture_output=True, text=True, cwd=ROOT
    )
    said = (done.stdout + done.stderr).strip().replace("\n", "\n      ")
    if done.returncode == 0:
        print(f"    {label}: exports everything Dart looks up")
        return []
    if done.returncode == 2:
        print(f"    {label}: symbols NOT CHECKED — {said}")
        return []
    return [f"{label} is stale or incomplete\n      {said}"]


def _media_symbols_problem(*, bundle_path: str, abi: str) -> list[str]:
    """Ask whether the engine INSIDE the APK exports what Dart looks up.

    Reads the copy that will be installed, not the one in the source tree:
    those differ exactly when it matters, because gradle packages whatever sits
    in jniLibs/ and that directory is gitignored.
    """
    import shutil
    import tempfile
    import zipfile

    with tempfile.TemporaryDirectory() as tmp:
        extracted = os.path.join(tmp, _MEDIA_SO)
        with zipfile.ZipFile(bundle_path) as bundle:
            with bundle.open(f"lib/{abi}/{_MEDIA_SO}") as src:
                with open(extracted, "wb") as dst:
                    shutil.copyfileobj(src, dst)
        problems = []
        try:
            _check_media_provenance(
                extracted, provenance=_staged_media_so(abi) + '.provenance')
        except RuntimeError as error:
            problems.append(f'{abi}: {error}')
        return problems + _media_symbols_verdict(extracted, label=f"{abi}: {_MEDIA_SO}")


def _android_native_dependency_problems(*, bundle_path: str, abi: str) -> list[str]:
    """Every non-system loader dependency must be packaged for the same ABI."""
    import zipfile
    from xveil_elf import needed_libraries

    system = {
        "libc.so", "libm.so", "libdl.so", "liblog.so", "libandroid.so",
        "libz.so", "libEGL.so", "libGLESv1_CM.so", "libGLESv2.so",
        "libGLESv3.so", "libOpenSLES.so", "libjnigraphics.so", "libvulkan.so",
        "libaaudio.so", "libmediandk.so", "libnativewindow.so", "libstdc++.so",
    }
    problems = []
    with zipfile.ZipFile(bundle_path) as bundle:
        libs = {entry.rsplit("/", 1)[-1]: entry for entry in bundle.namelist()
                if entry.startswith(f"lib/{abi}/") and entry.endswith(".so")}
        for name, entry in sorted(libs.items()):
            try:
                needed = needed_libraries(bundle.read(entry))
            except ValueError as error:
                problems.append(f"{abi}: cannot read {name}'s loader dependencies: {error}")
                continue
            for dependency in needed:
                if dependency not in system and dependency not in libs:
                    problems.append(f"{abi}: {name} needs missing {dependency}")
    return problems


def _android_network_asset_problems(*, bundle_path: str, network: str) -> list[str]:
    """Compare selected deployment inputs with the APK, without printing them.

    A cached Flutter asset target can omit a newly staged ignored PSK or retain
    an earlier deployment's bytes. Successful native builds cannot detect it.
    An intentionally absent asset is supported, but must also be absent in the
    artifact; never inherit network material from a previous package.
    """
    import zipfile

    if network not in ("prod", "testnet"):
        raise ValueError("unknown Android deployment network")
    problems: list[str] = []
    with zipfile.ZipFile(bundle_path) as bundle:
        names = set(bundle.namelist())
        for filename in ("seeds.json", "obfs4_psk.b64"):
            relative = f"assets/{network}/{filename}"
            source = os.path.join(ROOT, "assets", network, filename)
            entry = "assets/flutter_assets/" + relative
            configured = os.path.isfile(source)
            present = entry in names
            if not configured:
                if present:
                    problems.append(f"unconfigured network asset remains in APK: {relative}")
                continue
            if not present:
                problems.append(f"configured network asset missing from APK: {relative}")
                continue
            with open(source, "rb") as handle:
                expected = handle.read()
            if bundle.read(entry) != expected:
                problems.append(f"network asset differs from configured input: {relative}")
    return problems


def _check_android_native_libs() -> None:
    """Verify the ARTIFACT, not the exit status.

    The build being green says gradle ran, not that what it produced can do
    its job — the APK that shipped as v0.9.1 was honestly green and could not
    load its media engine. So open each APK and read what is actually in it.
    """
    import zipfile
    from pathlib import Path
    from check_veil_abi import check_apk_marker, VeilAbiFailure

    apk_dir = os.path.join(ROOT, "build", "app", "outputs", "flutter-apk")
    problems: list[str] = []
    # A leftover from a build before the ABI list changed: left in place it is
    # uploaded beside the good ones and installed by whoever reads the filename
    # as a choice. Asked ONCE about the directory — it used to be asked inside
    # the per-ABI loop, where "not the one I am looking at" meant every OTHER
    # shipped APK, so widening the list made all three accuse each other.
    expected = {f"app-{abi}-release.apk" for abi in _RELEASE_APK_ABIS}
    stray = sorted(
        entry
        for entry in os.listdir(apk_dir)
        if entry.endswith("-release.apk") and entry not in expected
    )
    if stray:
        problems.append(
            "these are not published and must not be handed out "
            f"(not an ABI this build ships): {', '.join(stray)}"
        )

    for abi in _RELEASE_APK_ABIS:
        apk = os.path.join(apk_dir, f"app-{abi}-release.apk")
        if not os.path.isfile(apk):
            problems.append(f"{abi}: no APK at {apk}")
            continue
        network = os.environ.get("XVEIL_NETWORK", "").strip() or "prod"
        problems.extend(
            f"{abi}: {problem}"
            for problem in _android_network_asset_problems(
                bundle_path=apk, network=network
            )
        )
        with zipfile.ZipFile(apk) as bundle:
            names = {
                entry.rsplit("/", 1)[-1]
                for entry in bundle.namelist()
                if entry.startswith(f"lib/{abi}/")
            }
        required = list(_REQUIRED_EVERY_ABI)
        if abi in _MEDIA_ABIS:
            required.append(_MEDIA_SO)
        missing = [so for so in required if so not in names]
        if missing:
            problems.append(f"{abi}: missing {', '.join(missing)}")
        else:
            print(f"    {abi}: {len(names)} native libs, all required ones present")
            try:
                check_apk_marker(Path(apk), abi)
            except VeilAbiFailure as error:
                problems.append(f"{abi}: {error}")
            problems.extend(_android_native_dependency_problems(bundle_path=apk, abi=abi))
            if abi in _MEDIA_ABIS:
                # Present is not the same as current. The media engine is a
                # prebuilt nobody in an APK build rebuilds, so the stale one
                # travels: it is in the APK, the app starts, and the first call
                # into a symbol added since it was built dies at dlsym. That is
                # not hypothetical on either count — the Linux copy in this tree
                # was twelve commits behind (78 exported against 87 looked up),
                # and a stale libhidden_volume_ffi.so shipped in every APK for
                # three days while every gate was green.
                #
                # It survived because hidden_volume's bindings carry a checksum
                # per method and refuse to open the container. The media engine
                # has no such guard: it is plain dlsym, so the only place this
                # can be caught is here, in the artifact.
                problems.extend(_media_symbols_problem(bundle_path=apk, abi=abi))

    if problems:
        raise RuntimeError(
            "APK CONTENTS ARE WRONG — do not publish these.\n    "
            + "\n    ".join(problems)
        )


def _android(release: bool) -> list[Step]:
    # NOT optional, and the previous comment here ("gradle builds the .so
    # anyway") was false: gradle builds ONE of the two. This step is the only
    # thing in an APK build that produces libhidden_volume_ffi.so, so a failure
    # that is shrugged off leaves the previous one in place — which is exactly
    # what shipped for three days. A host without bash cannot run it at all;
    # there the freshness gate after the build is what refuses the leftovers.
    # Android's camera/renderer load this before Dart starts, even in debug.
    # No later native build creates it, so refuse before spending time on Rust
    # and wrapper compilation. Desktop's optional-engine policy is different.
    steps = [
        Step("call media staged", call=_check_media_staged),
        *([Step("current call media provenance", call=lambda: _check_staged_media_provenance('android'))]
          if release else []),
        Step(
            "native libraries (hidden_volume has no gradle cargo step)",
            argv=sh("scripts/build-mobile.sh", "android") if have("bash") else [],
            skip_if=(
                "" if have("bash") else "needs bash — the freshness gate below decides"
            ),
            # THIS is the step libhidden_volume_ffi.so comes out of, and it was
            # the one step in an APK build without the remap. The flutter step
            # below has carried it since the 186-hit APK, which made the
            # environment look handled — but gradle never builds this library
            # (see the comment above), so nothing the flutter step exports can
            # reach it. A release APK built here still named its owner 49 times,
            # one $HOME/.cargo/registry path per panic site in tokio, uniffi,
            # argon2 and the rest.
            env=_path_remap_env(),
        )
    ]
    whisper = _whisper_script("android")
    # ONE STEP PER ABI. The wrapper is a native library like any other, and an
    # APK that ships an ABI without it installs, runs, and fails only when
    # somebody dictates a message — which is the failure the ABI list was
    # narrowed to avoid in the first place. The script picks the clang triple,
    # the whisper.cpp build directory and the jniLibs destination from
    # ANDROID_ABI together, so they cannot be chosen apart.
    for abi in _RELEASE_APK_ABIS:
        steps.append(
            Step(
                f"whisper wrapper (transcription, {abi})",
                argv=["bash", whisper] if whisper and have("bash") else [],
                optional=True,
                skip_if=(
                    ""
                    if whisper and have("bash")
                    else "no build script for this host"
                ),
                # Same reason: it compiles C++ here rather than under gradle.
                env={**_path_remap_env(), "ANDROID_ABI": abi},
            )
        )
    import android_yggdrasil as mesh
    from pathlib import Path
    import tempfile

    neighbour = mesh.uplink()
    mesh_args = [f"--dart-define=XVEIL_YGG_UPLINK={neighbour}"] if neighbour else []
    apk_env = {**_path_remap_env(), "XVEIL_ANDROID_MESH_DIR": ""}
    staging = None

    def stage_mesh():
        nonlocal staging
        staging = tempfile.TemporaryDirectory(prefix="xveil-apk-mesh-")
        directory = Path(staging.name) / "bundle"
        subprocess.run(
            [sys.executable, str(Path(ROOT) / "scripts/android_yggdrasil.py"),
             str(directory), "release" if release else "debug", *_RELEASE_APK_ABIS],
            cwd=ROOT, check=True, env={**os.environ, **_path_remap_env()},
        )
        apk_env["XVEIL_ANDROID_MESH_DIR"] = str(directory)

    def verify_mesh():
        folder = Path(ROOT) / "build/app/outputs/flutter-apk"
        directory = Path(staging.name) / "bundle" if neighbour else None
        try:
            if release:
                for abi in _RELEASE_APK_ABIS:
                    mesh.verify(folder / f"app-{abi}-release.apk", directory, [abi])
            else:
                mesh.verify(folder / "app-debug.apk", directory, _RELEASE_APK_ABIS)
        finally:
            if staging is not None:
                staging.cleanup()

    if neighbour:
        steps.append(Step("embedded Yggdrasil for Android", call=stage_mesh))
    if release:
        # Done here rather than in a shell script so a Windows host can also
        # produce release APKs — and so the signing check cannot drift from
        # the build it guards. scripts/build-android-release.sh calls this.
        steps.append(
            Step(
                "release APKs (arm64-v8a, armeabi-v7a, x86_64)",
                argv=[
                    "flutter", "build", "apk", "--release", "--split-per-abi",
                    # One APK per ABI — see _RELEASE_APK_ABIS. Split rather
                    # than one fat build so each file keeps the name people
                    # already have links to, and so a phone downloads its own
                    # architecture instead of three.
                    "--target-platform", "android-arm64,android-arm,android-x64",
                    f"--dart-define=XVEIL_VERSION={_pubspec_version()}",
                    *_native_version_defines(),
                    *_network_define(),
                    *mesh_args,
                    *_publication_time_define(),
                    # Both emit nothing unless the environment asks, and this
                    # was the one release path that could not be asked — Linux,
                    # macOS and iOS pass them on release and debug alike.
                    #
                    # Android is the platform where it matters most: a phone
                    # already carrying an identity is signed with the RELEASE
                    # key, so a debug APK cannot be installed over it — the
                    # only way to a diagnosable build there, short of deleting
                    # somebody's container, is a release build that was asked
                    # for the trace and the hook.
                    *_debug_hook_define(),
                    *_diagnostic_log_define(),
                    *_diagnostic_report_define(release),
                ],
                env=apk_env,
            )
        )
        steps.append(
            Step("native libraries are current", call=_check_android_native_fresh)
        )
        steps.append(
            Step("native libraries in the APKs", call=_check_android_native_libs)
        )
        steps.append(Step("signing check", call=_check_android_signing))
    else:
        steps.append(
            Step(
                "debug APK",
                argv=[
                    "flutter", "build", "apk", "--debug",
                    f"--dart-define=XVEIL_VERSION={_pubspec_version()}",
                    *_native_version_defines(),
                    *_network_define(),
                    *mesh_args,
                    *_publication_time_define(),
                    # See _debug_hook_define: without this an APK comes up mute
                    # and /health answering nothing looks exactly like a node
                    # that failed to bootstrap, which is where the search goes.
                    *_debug_hook_define(),
                    *_diagnostic_log_define(),
                    *_diagnostic_report_define(release),
                ],
                env=apk_env,
            )
        )
        # A debug APK goes on a phone too, and a stale storage library fails
        # there the same way. The check costs a walk of two source trees.
        steps.append(
            Step("native libraries are current", call=_check_android_native_fresh)
        )
    steps.append(Step("verify Android mesh packaging", call=verify_mesh))
    return steps


def _engine_policy_env(release: bool) -> dict[str, str]:
    """Tell the veil_media plugin CMake whether a missing engine is fatal.

    The plugin used to answer that itself, with a FATAL_ERROR, for everyone —
    so a clean clone could not START a linux or windows build. It now decides
    from VEIL_MEDIA_REQUIRE_ENGINE, defaulting to permissive off a CI runner
    (see veil_media/cmake/veil_media_engine_policy.cmake), and this is where a
    release says which build it is.

    An environment variable and not a -D because `flutter build linux` drives
    cmake itself and forwards no cmake arguments; the environment is the only
    channel that reaches it.

    Only set for a release. A debug build that says nothing gets the permissive
    path — which is the whole point, and the same answer the plugin would reach
    on its own.
    """
    return {"VEIL_MEDIA_REQUIRE_ENGINE": "1"} if release else {}


_LINUX_ENGINE_SO = "libveil_media.so"


def _flutter_host_arch() -> str:
    """The directory `flutter build` writes into, by host architecture.

    Flutter names it after the machine it built on — `x64` or `arm64` — and
    refuses to cross-build between them, so the host's own architecture is the
    answer rather than a guess. True of linux and windows alike: the windows
    path spelled `x64` outright, which was correct only because nothing had
    ever built it anywhere else.
    """
    machine = platform.machine().lower()
    if machine in ("aarch64", "arm64"):
        return "arm64"
    return "x64"


def _check_linux_engine(bundle: str) -> None:
    """Refuse a linux bundle with no call media, the way windows already does.

    Linux had no such check: the plugin's FATAL_ERROR was the only thing
    standing between a clean clone and a bundle with no engine, and that gate
    is now conditional. release.yml greps the bundle for the same file after
    this runs — two artifact checks, because an artifact check is the only kind
    a forgotten flag cannot satisfy.
    """
    found = os.path.join(ROOT, bundle, 'lib', _LINUX_ENGINE_SO)
    if os.path.isfile(found):
        _check_media_provenance(
            found, provenance=os.path.join(ROOT, _LINUX_ENGINE_STAGE) + '.provenance')
        print(f"    {os.path.relpath(found, ROOT)}")
        return
    raise RuntimeError(
        f"MISSING {_LINUX_ENGINE_SO} — this bundle has no call media.\n"
        f"    Expected it bundled from {_LINUX_ENGINE_STAGE}\n"
        "    It is gitignored, so a fresh clone never has it. Voice messages,\n"
        "    video notes, in-chat video, calls and speech-to-text all load it.\n"
        "    Build it on an x86_64 Linux host with a from-source WebRTC:\n"
        "      veil_media/linux/build_veil_media_so_linux.sh\n"
        "    or download the artifact the webrtc-linux workflow produces."
    )


_LINUX_ENGINE_STAGE = os.path.join(
    VEIL, "flutter", "veil_media", "linux", _LINUX_ENGINE_SO
)


def _linux(release: bool) -> list[Step]:
    import macos_yggdrasil
    neighbour = macos_yggdrasil.uplink()
    arch = _flutter_host_arch()
    profile = "release" if release else "debug"
    steps = [
        *([Step("current call media provenance", call=lambda: _check_staged_media_provenance('linux'))]
          if release else []),
        Step(
            "native libraries",
            argv=sh("scripts/build-native.sh") + (["--release"] if release else []),
            env=_build_env(),
        ),
        Step(
            "native libraries are current",
            call=lambda: _check_linux_native_fresh(release),
        ),
    ]
    whisper = _whisper_script("linux")
    steps.append(
        Step(
            "whisper wrapper (transcription)",
            argv=["bash", whisper] if whisper else [],
            optional=True,
            skip_if="" if whisper else "no build script for this platform",
            env=_build_env(),
        )
    )
    steps.append(
        Step(
            "flutter bundle",
            argv=[
                "flutter",
                "build",
                "linux",
                "--release" if release else "--debug",
                f"--dart-define=XVEIL_VERSION={_pubspec_version()}",
                *_native_version_defines(),
                *_network_define(),
                *([f"--dart-define=XVEIL_YGG_UPLINK={neighbour}"] if neighbour else []),
                *_publication_time_define(),
                # See _debug_hook_define. This was called "the third host and
                # the last one that was missing it" — it was not: the SIGNED
                # macOS branch had never had it, and the ad-hoc script that
                # does is only reached on a machine with no Apple account.
                *_debug_hook_define(),
                *_diagnostic_log_define(),
                *_diagnostic_report_define(release),
            ],
            env=_build_env(**_engine_policy_env(release)),
        )
    )
    steps.append(
        Step(
            "Linux Yggdrasil worker",
            argv=[sys.executable, os.path.join(ROOT, "scripts", "linux_yggdrasil.py"),
                  os.path.join("build", "linux", arch, profile, "bundle"),
                  arch, profile, "1" if neighbour else "0"],
            env=_build_env(XVEIL_YGG_UPLINK=neighbour),
        )
    )
    if release:
        steps.append(
            Step(
                "call engine in the bundle",
                # `flutter build linux` writes under the HOST architecture,
                # not always x64: on an arm64 machine the bundle is at
                # build/linux/arm64/release/bundle, and a check that looks only
                # in x64 reports "MISSING libveil_media.so" about a bundle it
                # never opened. Measured on an arm64 runner 2026-08-29, after
                # the whole build had succeeded.
                call=lambda: _check_linux_engine(
                    os.path.join(
                        "build", "linux", _flutter_host_arch(), "release", "bundle"
                    )
                ),
            )
        )
    return steps


# What a macOS bundle must carry, and what it may.
#
# The two REQUIRED ones are the app itself: without them it cannot open a
# container or reach the network. The rest are features that degrade — but they
# are REPORTED, because "the build carries no translation" is a thing to learn
# here rather than from a person tapping a button that does nothing.
_MACOS_REQUIRED_DYLIBS = (
    'libhidden_volume_ffi.dylib',
    'libveilclient_ffi.dylib',
)
_MACOS_OPTIONAL_DYLIBS = (
    'libveil_media.dylib',
    'libveil_whisper.dylib',
    'libveil_translate.dylib',
)


def _check_macos_bundle(config: str) -> None:
    """Verify the ARTIFACT, not that the bundling script exited 0.

    The bundler copies what it knows about, and what it knows about is a list
    somebody maintains. libveil_translate.dylib was built, verified and absent
    from every .app for as long as it existed, because nothing in that list
    mentioned it and nothing afterwards looked. Android had the same shape at
    the same time; this is the macOS half of that lesson.
    """
    subdir = 'Release' if config == 'release' else 'Debug'
    frameworks = os.path.join(
        ROOT, 'build', 'macos', 'Build', 'Products', subdir,
        'xveil.app', 'Contents', 'Frameworks',
    )
    if not os.path.isdir(frameworks):
        raise RuntimeError(
            f'no Frameworks directory at {frameworks}\n'
            '    The bundle was not produced, or was produced somewhere else.'
        )

    from pathlib import Path
    import macos_yggdrasil
    macos_yggdrasil.verify(Path(frameworks).parents[1])
    present = set(os.listdir(frameworks))
    missing = [name for name in _MACOS_REQUIRED_DYLIBS if name not in present]
    if missing:
        raise RuntimeError(
            'THE macOS BUNDLE IS INCOMPLETE — do not hand this out.\n'
            f'    missing: {", ".join(missing)}\n'
            f'    in {frameworks}'
        )
    print(f'    {len(present)} items in Frameworks, both required dylibs present')
    for name in _MACOS_OPTIONAL_DYLIBS:
        feature = {
            'libveil_media.dylib': 'calls and voice messages',
            'libveil_whisper.dylib': 'speech to text',
            'libveil_translate.dylib': 'message translation',
        }[name]
        if name in present:
            print(f'    {name}: {feature}')
        else:
            print(f'    {name} ABSENT — this build has no {feature}')


def _macos(release: bool) -> list[Step]:
    import macos_yggdrasil
    uplink = macos_yggdrasil.uplink()
    _diagnostic_report_define(release)  # Validate the ad-hoc branch too.
    _publication_time_define()
    config = "release" if release else "debug"
    whisper = _whisper_script("macos")
    steps = [
        Step(
            "native libraries",
            argv=sh("scripts/build-native.sh") + (["--release"] if release else []),
            # The macOS twin of the android defect: this is where all three
            # host libraries are compiled, and it ran with a bare environment.
            env=_build_env(),
        ),
        Step(
            "whisper wrapper (transcription)",
            argv=["bash", whisper] if whisper else [],
            optional=True,
            skip_if="" if whisper else "no build script for this platform",
            # CXXFLAGS reaches the clang++ that builds the wrapper. It does NOT
            # reach the whisper.cpp archives it links: those are built by hand
            # in a separate checkout, the same shape as CTranslate2, and what
            # survives from them has to be measured rather than assumed.
            env=_build_env(),
        ),
    ]
    if _apple_signing_available():
        steps.append(
            Step(
                "flutter bundle (signed)",
                argv=[
                    "flutter", "build", "macos", f"--{config}",
                    # Both defines were on the AD-HOC path only — the script
                    # taken when this machine has NO Apple account. So the
                    # better-equipped machine produced the worse build: a stand
                    # asked for with XVEIL_DEBUG_HOOK=true came up mute, and
                    # every error report from a signed bundle named no version.
                    # The other two platforms carried comments asserting macOS
                    # already had this.
                    f"--dart-define=XVEIL_VERSION={_pubspec_version()}",
                    *_native_version_defines(),
                    *([f"--dart-define=XVEIL_YGG_UPLINK={uplink}"] if uplink else []),
                    *_network_define(),
                    *_publication_time_define(),
                    *_debug_hook_define(),
                    *_diagnostic_log_define(),
                    *_diagnostic_report_define(release),
                ],
                # The Xcode build runs build-packet-tunnel-macos.sh, which is a
                # cargo build several processes down. The environment is the
                # only channel that reaches it.
                env=_build_env(),
            )
        )
        steps.append(
            Step(
                "bundle native dylibs",
                argv=sh("scripts/bundle-macos-dylibs.sh", config),
                env=_build_env(),
            )
        )
        steps.append(
            Step(
                "native libraries in the bundle",
                call=lambda: _check_macos_bundle(config),
            )
        )
    else:
        # No provisioning profile on this machine, so the restricted VPN
        # entitlement cannot be signed. The ad-hoc script drops the tunnel
        # extension, bundles, re-signs, and checks the result is not stale.
        steps.append(
            Step(
                "app bundle, ad-hoc (no Apple account here — VPN dropped)",
                argv=sh("scripts/build-macos-adhoc.sh", config),
                # Same reason as the signed branch: this script reaches
                # xcodebuild, and xcodebuild reaches cargo.
                env=_build_env(),
            )
        )
        # The ad-hoc script bundles too, so the same question applies to what
        # it produced.
        steps.append(
            Step(
                "native libraries in the bundle",
                call=lambda: _check_macos_bundle(config),
            )
        )
    return steps


_MEDIA_IOS_A = os.path.join(
    VEIL, "flutter", "veil_media", "ios", "Frameworks", "libveil_media.a"
)


def _check_ios_engine() -> None:
    """iOS had no engine check at all — neither presence nor contents.

    It is the same gitignored prebuilt as everywhere else, staged by
    build-mobile.sh into ios/Frameworks/, and on iOS the failure is quieter
    than on Android: the archive is linked INTO Runner, so a stale one links
    cleanly and the Dart lookup through DynamicLibrary.process() throws at the
    first call to whatever the archive predates.

    Two things are asked, because they can disagree:

    - the staged archive, always. This is the input, it is what the build
      consumed, and the check reads Mach-O archives directly.
    - the linked Runner, when a build left one behind. This is the only place a
      symbol dropped by dead-stripping would show up, which the archive cannot
      tell us. A release Runner may be stripped, and then the check answers
      "cannot read a symbol table" — reported as NOT CHECKED, never as a
      failure, so stripping can produce no false alarm here.
    """
    problems: list[str] = []
    if os.path.isfile(_MEDIA_IOS_A):
        problems += _media_symbols_verdict(
            _MEDIA_IOS_A, label=f"staged {os.path.basename(_MEDIA_IOS_A)}"
        )
    else:
        raise RuntimeError(
            f"MISSING {os.path.basename(_MEDIA_IOS_A)} — this build has no call media.\n"
            f"    Expected it staged at {_MEDIA_IOS_A}\n"
            "    It is gitignored, so a fresh clone never has it. Voice messages,\n"
            "    video notes, in-chat video, calls and speech-to-text all load it.\n"
            "      scripts/build-mobile.sh ios"
        )

    for directory, _, files in os.walk(os.path.join(ROOT, "build", "ios")):
        if directory.endswith("Runner.app") and "Runner" in files:
            runner = os.path.join(directory, "Runner")
            problems += _media_symbols_verdict(
                runner, label=os.path.relpath(runner, ROOT)
            )
            break

    if problems:
        raise RuntimeError(
            "THE iOS BUILD'S CALL ENGINE IS WRONG — do not hand this out.\n    "
            + "\n    ".join(problems)
        )


def _ios(release: bool) -> list[Step]:
    steps = [
        Step(
            "native libraries for iOS",
            argv=sh("scripts/build-mobile.sh", "ios"),
            # iOS is the one platform where the paths go into a STATIC archive
            # rather than a shared object, so they are carried through the link
            # into Runner instead of being resolved away.
            env=_build_env(),
        ),
    ]
    if _apple_signing_available():
        steps.append(
            Step(
                "flutter build ios",
                argv=[
                    "flutter", "build", "ios",
                    "--release" if release else "--debug",
                    f"--dart-define=XVEIL_VERSION={_pubspec_version()}",
                    *_native_version_defines(),
                    *_network_define(),
                    *_publication_time_define(),
                    # BOTH iOS branches, and neither had it. See
                    # _debug_hook_define: the file's own comment says iOS was
                    # a whole platform's worth of stand missing.
                    *_debug_hook_define(),
                    *_diagnostic_log_define(),
                    *_diagnostic_report_define(release),
                ],
                env=_build_env(),
            )
        )
    else:
        steps.append(
            Step(
                "flutter build ios (unsigned — no provisioning profile here)",
                argv=[
                    "flutter", "build", "ios",
                    "--release" if release else "--debug", "--no-codesign",
                    f"--dart-define=XVEIL_VERSION={_pubspec_version()}",
                    *_native_version_defines(),
                    *_network_define(),
                    *_publication_time_define(),
                    *_debug_hook_define(),
                    *_diagnostic_log_define(),
                    *_diagnostic_report_define(release),
                ],
                env=_build_env(),
            )
        )
    # Release only, for the same reason as windows above: this refused a plain
    # `builder.py ios --debug` on a clean checkout, which is the build someone
    # runs to find out whether the project compiles at all.
    steps.append(
        Step(
            "call engine in the iOS build",
            call=_check_ios_engine,
            optional=not release,
            skip_if="" if release else "debug build — calls may be absent",
        )
    )
    return steps


_WINDOWS_ENGINE_DLL = "veil_media.dll"
_WINDOWS_ENGINE_STAGE = os.path.join(
    VEIL, "flutter", "veil_media", "windows", _WINDOWS_ENGINE_DLL
)


def _check_windows_engine(runner: str) -> None:
    """Refuse a Windows bundle with no call media, the way linux already does.

    Windows had no engine at all until the veil_media windows/ port: every zip
    through v0.9.1 started, looked healthy, and threw at the first voice
    message. The plugin CMake fails the build when the prebuilt is absent, so
    reaching here without it means the bundle was assembled some other way —
    check the artifact rather than trusting that.
    """
    found = os.path.join(ROOT, runner, _WINDOWS_ENGINE_DLL)
    if os.path.isfile(found):
        _check_media_provenance(
            found, provenance=os.path.join(ROOT, _WINDOWS_ENGINE_STAGE) + '.provenance')
        print(f"    {os.path.relpath(found, ROOT)}")
        return
    raise RuntimeError(
        f"MISSING {_WINDOWS_ENGINE_DLL} — this bundle has no call media.\n"
        f"    Expected it bundled from {_WINDOWS_ENGINE_STAGE}\n"
        "    It is gitignored, so a fresh clone never has it. Voice messages,\n"
        "    video notes, in-chat video, calls and speech-to-text all load it.\n"
        "    Build it on a Windows host with a from-source win-x64 WebRTC:\n"
        "      veil_media/windows/build_veil_media_dll_windows.ps1\n"
        "    or download the artifact the webrtc-windows workflow produces."
    )


def _arm64_windows_cmake_env() -> None:
    """Point BoringSSL's cmake at the ARM64 toolchain file, on an ARM64 host.

    BoringSSL has no assembly path for Windows/ARM64: its CMake sends Windows
    x64 down the NASM branch and ARM64 down the generic one, where the
    assembler becomes `cl.exe` and is handed GNU-syntax `.S`. `btls-sys` knows
    the answer (`OPENSSL_NO_ASM`) but leaves its platform match earlier when
    host equals target — which is every NATIVE build. The answer is the
    target-scoped toolchain file beside this script.

    `release.yml` has exported this for its ARM64 matrix entry since v0.13.11.
    Nothing exported it for a developer running `builder.py` on an ARM64
    Windows machine, so a native build died inside `cmake-0.1.58` with a panic
    that names no cause (measured on a Snapdragon X Elite box, 2026-09-03).
    Set here rather than documented, because the machine can answer the
    question the instruction would have asked.

    Never overwritten: an operator who set it meant it.
    """
    if platform.system() != "Windows" or _flutter_host_arch() != "arm64":
        return
    for var in (
        "CMAKE_TOOLCHAIN_FILE_aarch64_pc_windows_msvc",
        "CMAKE_TOOLCHAIN_FILE_aarch64-pc-windows-msvc",
    ):
        if os.environ.get(var):
            return
    toolchain = os.path.join(ROOT, "scripts", "cmake", "aarch64-pc-windows-msvc.cmake")
    if not os.path.isfile(toolchain):
        raise RuntimeError(
            f"MISSING {toolchain} — BoringSSL cannot build for ARM64 Windows\n"
            "    without it, and the failure it produces names no cause."
        )
    os.environ["CMAKE_TOOLCHAIN_FILE_aarch64_pc_windows_msvc"] = toolchain
    print(f"    ARM64 host: CMAKE_TOOLCHAIN_FILE -> {os.path.relpath(toolchain, ROOT)}")


def _windows(release: bool) -> list[Step]:
    import macos_yggdrasil
    neighbour = macos_yggdrasil.uplink()
    _arm64_windows_cmake_env()
    profile = "--release" if release else ""
    out = "release" if release else "debug"
    hv_dll = os.path.join(HV, "target", out, "hidden_volume_ffi.dll")
    veil_dll = os.path.join(VEIL, "target", out, "veilclient_ffi.dll")
    hv_stage = os.path.join(
        HV, "experimental", "flutter_plugin", "hidden_volume", "windows", "lib"
    )
    runner = os.path.join(
        "build", "windows", _flutter_host_arch(), "runner",
        "Release" if release else "Debug",
    )
    cargo_hv = ["cargo", "build", "--manifest-path", os.path.join(HV, "Cargo.toml"),
                "-p", "hidden-volume-ffi"]
    # Which network this binary belongs to — the same rule every other build
    # path applies. Hardcoding "production-seeds" here meant a Windows DEBUG
    # build dialled the production seeds whatever the rest of the build was
    # told, and nothing in the app could see it.
    cargo_veil = ["cargo", "build", "--manifest-path", os.path.join(VEIL, "Cargo.toml"),
                  "-p", "veilclient-ffi",
                  "--features", f"node-embedded,{seed_feature(release)}"]
    whisper_win = _whisper_script("windows")
    whisper_dll = os.path.join(ROOT, "native", "whisper", "windows", "veil_whisper.dll")
    # Written before the Windows build script exists, deliberately. Every other
    # platform learned the same lesson in one week: Android built its library
    # into a directory the APK never reads, macOS never copied its dylib, and
    # iOS linked nothing at all -- three libraries that were built, verified and
    # unreachable. The skip_if below keeps this inert until there is a DLL, and
    # present the moment there is one.
    translate_dll = os.path.join(ROOT, "native", "translate", "windows", "veil_translate.dll")
    if profile:
        cargo_hv.append(profile)
        cargo_veil.append(profile)
    return [
        *([Step("current call media provenance", call=lambda: _check_staged_media_provenance('windows'))]
          if release else []),
        Step("hidden-volume FFI", argv=cargo_hv, env=_build_env(msvc=True)),
        # The plugin's CMake picks the DLL up from windows/lib; without this
        # the app builds and then cannot open its own container at runtime.
        Step(
            f"stage hidden_volume_ffi.dll -> {hv_stage}",
            call=lambda: _copy(hv_dll, hv_stage),
        ),
        Step("veil client FFI", argv=cargo_veil, env=_build_env(msvc=True)),
        # Optional like every other platform's: without it the app still
        # builds and runs, and `WhisperFfi.nativeReady()` reports transcription
        # as unavailable rather than offering a 57 MiB model download that
        # could not help.
        Step(
            "whisper wrapper (transcription)",
            argv=["bash", whisper_win] if whisper_win and have("bash") else [],
            optional=True,
            skip_if=(
                ""
                if whisper_win and have("bash")
                else "no build script for this host"
            ),
            env=_build_env(),
        ),
        Step(
            "flutter bundle",
            argv=[
                "flutter", "build", "windows",
                "--release" if release else "--debug",
                f"--dart-define=XVEIL_VERSION={_pubspec_version()}",
                *_native_version_defines(),
                *_network_define(),
                *([f"--dart-define=XVEIL_YGG_UPLINK={neighbour}"] if neighbour else []),
                *_publication_time_define(),
                # The FOURTH platform to be missed by this, after Android,
                # Linux and macOS — see _debug_hook_define. Without it a
                # Windows stand has no hook and no way to gain one, and what
                # that looks like from outside is a node that never
                # bootstrapped: no port answers and no runtime key is written.
                *_debug_hook_define(),
                *_diagnostic_log_define(),
                *_diagnostic_report_define(release),
            ],
            env=_build_env(msvc=True, **_engine_policy_env(release)),
        ),
        Step(
            "stage embedded Windows Yggdrasil",
            argv=[sys.executable, os.path.join(ROOT, "scripts", "windows_yggdrasil.py"),
                  runner, _flutter_host_arch(), out, "1" if neighbour else "0"],
            env=_build_env(msvc=True, XVEIL_YGG_UPLINK=neighbour),
        ),
        # Staged after the Flutter build, which creates the runner directory.
        Step(
            f"stage veilclient_ffi.dll -> {runner}",
            call=lambda: _copy(veil_dll, runner),
        ),
        Step(
            f"stage veil_whisper.dll -> {runner}",
            call=lambda: _copy(whisper_dll, runner),
            optional=True,
            skip_if="" if os.path.isfile(whisper_dll) else "whisper not built",
        ),
        Step(
            f"stage veil_translate.dll -> {runner}",
            call=lambda: _copy(translate_dll, runner),
            optional=True,
            skip_if=(
                "" if os.path.isfile(translate_dll) else "translation not built"
            ),
        ),
        # Release only. A debug bundle without an engine is now a supported
        # thing to have — the plugin CMake warns and the app reports calls,
        # voice messages, video notes and speech-to-text as unavailable. What
        # must not exist is a RELEASE without one.
        Step(
            "call engine in the bundle",
            call=lambda: _check_windows_engine(runner),
            optional=not release,
            skip_if="" if release else "debug build — calls may be absent",
        ),
        Step(
            "reminder: what must travel with xveil.exe",
            call=lambda: print(
                "    keep veilclient_ffi.dll, veil_vpn_helper.dll, wintun.dll, the\n"
                "    hidden-volume DLL and WINTUN-LICENSE.txt beside xveil.exe"
            ),
        ),
    ]


def _is_aot_flutter_step(step: Step) -> bool:
    return bool(step.argv) and (
        step.argv[:2] == ["flutter", "build"] or
        (step.argv[0] == "bash" and len(step.argv) > 1 and
         os.path.basename(step.argv[1]) == "build-macos-adhoc.sh"))


def _release_aot_plan(steps: list[Step], target: str) -> list[Step]:
    from pathlib import Path
    from aot_build import CHILD_ENV, child_marker, check_artifact, run_neutral_build

    start = next(index for index, step in enumerate(steps) if _is_aot_flutter_step(step))
    if os.environ.get(CHILD_ENV) == "1":
        child_marker(Path(ROOT))
        # Producers ran in the original checkout. Recheck staged inputs and
        # perform copy/packaging operations; never repeat the producer commands.
        result = [step for step in steps[:start] if step.call is not None] + steps[start:]
        for step in result:
            if step.argv[:2] == ["flutter", "build"] and "--no-pub" not in step.argv:
                step.argv.append("--no-pub")
        result.append(Step("artifact source-path privacy", call=lambda: check_artifact(Path(ROOT), target)))
        return result

    def build():
        versions = dict(define.removeprefix("--dart-define=").split("=", 1)
                        for define in _native_version_defines())
        result = run_neutral_build(Path(ROOT), target, native_versions=versions)
        if target in {"linux", "macos", "windows"} and not _diagnostic_report_define(True):
            from aot_build import artifact_directory
            import desktop_launcher
            desktop_launcher.build(Path(ROOT), target, _flutter_host_arch(),
                                   Path(ROOT) / artifact_directory(target), _pubspec_version())
        print(f"    neutral AOT artifact verified ({result['privacy']['members_scanned']} members)")

    return steps[:start] + [Step(
        "neutral AOT build, packaging and artifact privacy", call=build,
        preview=steps[start:],
    )]


def plan(target: str, *, release: bool) -> list[Step]:
    if not have("flutter"):
        from xveil_build_support import Abort

        raise Abort("flutter is not on PATH — run prepare.py first")
    builders = {
        "android": _android,
        "linux": _linux,
        "macos": _macos,
        "ios": _ios,
        "windows": _windows,
    }
    print(f"profile: {'release' if release else 'debug'}")
    steps = builders[target](release)
    return _release_aot_plan(steps, target) if release else steps


if __name__ == "__main__":
    guard(lambda: main(plan, "Build xVeil for a target."))
