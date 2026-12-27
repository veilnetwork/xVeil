# Building xVeil / Сборка xVeil

- [English](#english)
- [Русский](#русский)

## English

Standard desktop release builds require Go 1.24+ for xveil-start. Keep the
launcher beside the original application. See the [desktop update guide](native/desktop-update/README.md)
for offline release signing, macOS distribution and optional ZIP mirrors.

### Build model

xVeil is a Flutter application with two Rust native dependencies:

- `veilclient-ffi` provides the veil overlay client and the embedded node;
- `hidden-volume-ffi` provides deniable encrypted storage.

A plain Flutter build may be useful for UI development, but a production-capable
build must contain both native libraries. Run all commands below from the xVeil
repository root unless a command explicitly changes directory.

### The short way

Two entry points cover every target from a Windows, Linux or macOS host:

```sh
./prepare.py [target]     # bring a clean machine to the point of building
./builder.py [target]     # native libraries + the app itself
```

`target` defaults to this machine's own system and may be `android`, `linux`,
`windows`, `macos` or `ios`. Add `--debug` for a debug build, `--dry-run` to
print the plan and execute nothing — which also works for a target this host
cannot build, so a Windows plan can be reviewed from a Mac.

Release builds prepare native libraries first, then run Flutter in a private
copy of the sources. The locked packages and remapped paths keep home directory
names out of Dart AOT. Use `builder.py` for publication. It verifies the bundle
before export and keeps Apple dSYM files under `build/private-symbols/`.
Exclude those files from public archives. Debug builds run in place.

When adding a Flutter asset outside `assets/`, also check
[the workspace input list](scripts/aot_workspace.py). For example,
`browser/src/web-calls.js` and `browser/src/rtc-wire.js` are required for
the installed app even when building without the Web preview.

On macOS the native libraries are also loaded in a fresh process before export
and after copying. A valid signature alone is insufficient. Rust linking keeps
the Mach-O debug records intact; Apple's packaging tools remove them before
signing, avoiding malformed LINKEDIT produced by Rust's strip step.

`prepare.py` installs Rust and the cross-compilation targets, cargo-ndk, the
Android command-line tools and NDK, the Linux system packages, CocoaPods, the
git submodules the native libraries live in, and the Dart packages. It stops
and tells you the exact command for anything that wants a license agreement or
tens of gigabytes — Flutter itself, Xcode, Visual Studio — because starting
those unattended because someone typed a word is worse than asking. Running it
twice is safe: the second run reports what is already satisfied.

It finishes by fetching the three native dependencies that are **not in the
checkout at all** — the WebRTC call engine, a whisper.cpp checkout at the
pinned revision, and (on request) the two translation source trees — and then
printing what this host has, what it does not, and what each absence costs.
That last part is the reason to read its output rather than skim it: a missing
engine is not a build error on every platform, and on the ones where it is not,
the app builds, starts, looks healthy and has no voice messages.

To do only that part — after an expired pin, on a machine whose toolchains are
already in place, or in CI:

```sh
./fetch-deps.py [target] [--with-translate]
```

It never builds CTranslate2 or SentencePiece (hours), never moves a submodule
(they are pinned at release tags), and never checks out over an existing
whisper.cpp working tree (that can throw away uncommitted work). Each of those
is reported with the exact command instead. See
[Native dependencies](#native-dependencies-what-is-not-in-the-checkout).

`builder.py` calls the scripts documented below rather than replacing them, so
the per-platform sections stay the reference for what actually happens, and
anything unusual (staging a single DLL, a signing workaround) can still be run
by hand.

### From a clean machine

`prepare.py` deliberately stops at anything that needs a licence agreement or
tens of gigabytes. This section is what to do when it stops. Do these once,
then let `prepare.py` finish the rest.

**Disk.** Budget ~100 GB if you intend to iterate: Rust debug trees are the
dominant cost (veil alone reaches ~22 GB), and each platform you switch to adds
its own. A single build needs far less, but you will run `cargo clean` often.

**macOS host — Xcode.** The command-line tools are not enough for macOS or iOS
builds; the full IDE is required.

```sh
xcode-select --install                       # command-line tools
# then install Xcode itself from the App Store (~10 GB), and:
sudo xcodebuild -license accept
sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
xcodebuild -runFirstLaunch
```

`xcode-select -s` matters: with only the command-line tools selected, Flutter
reports Xcode as missing even though it is installed.

**macOS host — the rest.**

```sh
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
brew install --cask flutter          # or download the SDK and add bin/ to PATH
brew install cocoapods
curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh
```

**Android, on any host.** Android Studio is the easy route because it installs
the SDK, the NDK and a JDK together. Without it, install JDK 17 and the
command-line tools, then let `prepare.py android` fetch the SDK packages. Point
`ANDROID_HOME` at the SDK (`~/Library/Android/sdk` on macOS,
`~/Android/Sdk` on Linux) before running it.

**Windows host.** Visual Studio with the *Desktop development with C++*
workload — the Build Tools alone are not enough for `flutter build windows`.
Git for Windows provides the bash that `builder.py` needs for the whisper
wrapper.

**Linux host.** Everything is a package; `prepare.py` installs the list for
apt, dnf, pacman or zypper. On a Debian-family system that is:

```sh
sudo apt-get install -y build-essential binutils clang cmake ninja-build \
  pkg-config libgtk-3-dev liblzma-dev libayatana-appindicator3-dev \
  unzip curl git
sudo apt-get install -y libclang-dev        # tried separately; see below
```

That list is exactly what `prepare.py` installs. Three of those names are there
for reasons the Flutter documentation does not cover, and were missing until
the list was checked against what this tree actually invokes:

- **`build-essential`** — `native/whisper/build_veil_whisper_linux.sh` calls
  `g++` outright, and the translate script defaults `CXX`/`CC` to `g++`/`gcc`.
  Having `clang` does not provide either name. It also supplies `make`, which
  cmake needs because neither the whisper build nor the `cmake-rs` calls inside
  `btls-sys` and `librocksdb-sys` pass `-G` — so cmake picks Unix Makefiles and
  the `ninja-build` in this list is never selected.
- **`binutils`** — the `nm` and `strip` that the whisper and translate scripts
  and `scripts/check-media-symbols.sh` run.
- **`libclang-dev`** — what bindgen dlopens for `btls-sys` and
  `librocksdb-sys`. `prepare.py` installs it as its own step, and a failure is
  a warning rather than the end of the run, because distributions disagree
  about whether the plain `clang` package carries the unversioned `libclang.so`
  bindgen looks for. On Ubuntu 26.04 it does not.

`prepare.py` also tries the `libayatana-appindicator*` package individually on
dnf, pacman and zypper. It used to omit it on all three — only the apt spelling
had been verified against a live archive, and an unverified name inside a
single `install a b c` transaction takes every other package down with it. The
risk was real and the conclusion was not: the result was that
`flutter build linux` failed at CMake configure on every non-Debian distro
*after* a `prepare.py` run that reported success. Installed one at a time, a
name that distro spells differently costs one line of output.

**`libmpv-dev` is deliberately not in the list.** This document used to ask for
it and that was wrong: `media_kit`/libmpv is rejected by decision (`pubspec.yaml`
says so, as do three files under `lib/`), `linux/CMakeLists.txt` probes for GTK
and nothing else, and the release job builds the Linux bundle without it. Linux
plays video attachments through the native `veil_media` path instead. If you
have it installed, nothing here uses it.

On Linux ARM64, clone the Flutter SDK with
`git clone -b stable https://github.com/flutter/flutter.git` and add its
`bin` directory to PATH. Run `python3 fetch-deps.py linux` in the xVeil
checkout to fetch the ARM64 media engine.

**Then, for every host:**

```sh
git -c url."https://github.com/".insteadOf=git@github.com: clone --recurse-submodules https://github.com/veilnetwork/xVeil.git
cd xVeil
./prepare.py            # or: ./prepare.py android|ios|linux|windows|macos
flutter doctor -v       # should report no blocking issues for your target
./builder.py
```

**Signing, for Apple platforms only.** Both Apple targets ship a packet-tunnel
network extension, and both the app and the extension request
`com.apple.developer.networking.networkextension` — a restricted entitlement
that needs a provisioning profile, which needs an Apple Developer account. That
one fact shapes every Apple build, so read the macOS and iOS sections below
before starting: macOS has a documented way around it and **iOS does not**.
Neither Apple target is published by CI, by design — without a signing identity
the artifact would be something nobody can run — so on Apple platforms you
build locally, for yourself.

### Requirements

Common requirements:

- Git with submodule support;
- Flutter stable. Flutter 3.44.0 with Dart 3.12.0 is the currently verified
  toolchain; `pubspec.yaml` requires Dart 3.12 or newer;
- Rust stable. respect the rust-toolchain.toml pins in the native dependencies;
- the platform toolchain reported by `flutter doctor -v`.

Additional platform requirements:

- macOS/iOS: current Xcode command-line tools and CocoaPods;
- Android: Android SDK, Android NDK, JDK 17, `cargo-ndk`, and the four Android
  Rust targets;
- Linux: the Flutter Linux desktop prerequisites, including CMake, Ninja and
  the GTK development packages, plus a C++ compiler and `make` — see the
  Linux-host list above for the three names that are easy to miss;
- Windows: Visual Studio with the Desktop development with C++ workload and
  Windows SDK.

Check out and prepare the source tree:

```sh
git clone --recurse-submodules git@github.com:veilnetwork/xVeil.git
cd xVeil
git submodule update --init --recursive
flutter doctor -v
flutter pub get
```

Do not replace the recorded submodule revisions with arbitrary branches: xVeil
is tested against the exact `third_party/veil` and `third_party/hidden-volume`
commits stored by the parent repository.

### Production network material

Release builds default to the production network. Debug builds default to
the testnet. Set `XVEIL_NETWORK=prod` or `XVEIL_NETWORK=testnet` when invoking
the builder to select a network explicitly.

For production obfs4 seeds, place the deployment key in
`assets/prod/obfs4_psk.b64` before building. Keep it out of Git.
The Android builder compares `seeds.json` and `obfs4_psk.b64` in each
release APK against the selected network directory, including whether
each file exists. A successful build alone cannot confirm connectivity.

### Native dependencies: what is not in the checkout

Three native pieces are gitignored or live outside this repository entirely, so
a fresh clone has none of them, and each arrives by a different route:

| Piece | What it is for | How it arrives | Absent, you lose |
|---|---|---|---|
| `libveil_media` | WebRTC call engine | pinned engine release for Android, Linux and Windows | calls, voice messages, video notes, in-chat video and speech-to-text |
| whisper.cpp | on-device speech-to-text | upstream checkout at a pinned commit, built by a wrapper script | the Transcribe affordance |
| CTranslate2 + SentencePiece | on-device translation | two out-of-repo checkouts, built static with specific cmake flags | the translation affordance |

One command gets everything this host can have and reports the rest:

```sh
./fetch-deps.py [target] [--with-translate]
```

`./prepare.py` already ends by running it. It detects the host, fetches only
what is relevant, and finishes with a report naming what it did *not* get and
what that costs — because only the engine, and only on some platforms, is
visible as a build failure. Everything else fails by the app quietly not having
a feature.

What it will not do: build CTranslate2 or SentencePiece (hours — it clones them
on `--with-translate` and stops there); move a submodule (they are pinned at
release tags); or check out over an existing whisper.cpp working tree. Each is
reported with the exact command instead.

The three sections that follow the per-platform ones are the detail:
[Call media engine](#call-media-engine-webrtc),
[On-device speech-to-text](#on-device-speech-to-text-whispercpp) and
[On-device translation](#on-device-translation).

### macOS

**The short way, and the one to reach for first:**

```sh
./builder.py macos             # --debug for a debug build
```

`builder.py` picks the right path for the machine it is on. It looks for
provisioning profiles in `~/Library/MobileDevice/Provisioning Profiles`; if
there are none it takes the ad-hoc route described below automatically, and
says so as it goes. It then builds the native libraries, builds the optional
whisper wrapper, bundles the dylibs, and finally checks the ARTIFACT — that
both required dylibs are in `Contents/Frameworks`, naming each optional one
that is absent and the feature that goes with it. That last check is the
reason to prefer it: a bundle can be built successfully and still be missing
the library a feature needs.

**Embedded Yggdrasil on Linux**

GitHub release builds set `XVEIL_YGG_UPLINK=auto` for Linux, Windows and
Android. Set the same environment variable for local builds on these
platforms or macOS. Leave it empty for a system-only package. A fixed
`IPv4:port#publickey` selects a single pinned neighbour for isolated builds
and disables directory lookup. Never supply a private key.

Run `python3 builder.py linux --release` on a Linux x64 or arm64
host with its GNU Rust target installed. Distribute the complete bundle.
The builder checks the runner and worker ELF architectures and installs
`xveil-yggdrasil` and its licence alongside `xveil`. Without the setting
the builder removes both files. The app ignores linked workers and
workers writable by other users. System mode remains a separate choice.

**Embedded Yggdrasil on Android**

Set `XVEIL_YGG_UPLINK=auto` and run `python3 builder.py android --debug` or use `--release`.
Install cargo-ndk, the Android NDK and the Rust targets
`aarch64-linux-android`, `armv7-linux-androideabi` and `x86_64-linux-android`.
The builder stages a locked executable per ABI and checks the exact bytes
and licence in each APK. A Flutter define alone cannot package the worker.
Without the setting, the APK check rejects leftover workers. Android runs
only the executable extracted by PackageManager. The embedded mode uses
no VPN, TUN interface or subnet forwarding. It requires profile consent
and P2P permission. The system mode uses the external node's own policy.

**Embedded Yggdrasil on macOS**

To include the worker, set `XVEIL_YGG_UPLINK` before invoking the builder.
Use `auto` or a trusted neighbour's IPv4 address, TCP port and 64 lowercase hex
characters for its public key, in the form `IPv4:port#publickey`.
The neighbour sees the connecting IP address. Only automatic builds include public discovery.
If building by hand, also pass
`"--dart-define=XVEIL_YGG_UPLINK=$XVEIL_YGG_UPLINK"` to Flutter.
The bundler checks the Flutter configuration, builds the locked Rust worker
for each app architecture, installs it under `Contents/Helpers` and signs it
before the app. A release worker inherits the app sandbox. For the launch
test run `TMPDIR=/private/tmp/ XV_YGG_SANDBOX_TEST=1 python3 -B scripts/test_macos_yggdrasil.py`.

In a configured build, enabling Yggdrasil in Privacy selects the embedded
node by default. Unlock the profile again to start it. The system node is
a separate selection. Without the build setting the bundler removes stale
workers. Legacy system installations still work. A profile that selected
the embedded node keeps its address private until a worker is available
or the user selects system mode.

Note that the profile check is a heuristic — it asks whether that directory has
anything in it, not whether any profile matches this app. A machine holding
unrelated profiles from some other project will take the signed path and fail
at signing; force the ad-hoc script by hand if that happens.

Use an ad-hoc build locally on the Mac that built it. For distribution,
sign with Developer ID and submit the application for Apple notarization.

**By hand**, if you want the individual steps — debug build:

```sh
scripts/build-native.sh
flutter build macos --debug
scripts/bundle-macos-dylibs.sh debug
```

Release build:

```sh
scripts/build-native.sh --release
flutter build macos --release
scripts/bundle-macos-dylibs.sh release
```

**Without an Apple Developer account both commands above fail** — debug
included, not just release. The app and the PacketTunnel extension request
`com.apple.developer.networking.networkextension`, a restricted entitlement
that needs a provisioning profile, and no profile can be minted without an
account. Everything compiles and then signing fails. Use instead:

```sh
scripts/build-native.sh          # --release for a release build
scripts/build-macos-adhoc.sh debug     # or: release
```

That signs ad-hoc against `{Debug,Release}NoVpn.entitlements` and deletes the
built `PlugIns/PacketTunnel.appex` from the bundle, so the result has no VPN —
which costs nothing today, since the macOS VPN has never worked for exactly
this reason. The order matters and the script handles it: the bundling step it
calls re-signs with the ORIGINAL entitlements, which puts the restricted VPN
key back, so the script strips the extension and re-signs with the NoVpn
entitlements afterwards, then fails outright if `codesign` still reports the
`networkextension` key. Keeping that key on an ad-hoc signature does not
produce a warning — the process is killed at launch.

Outputs:

- debug: `build/macos/Build/Products/Debug/xveil.app`;
- release: `build/macos/Build/Products/Release/xveil.app`.

The bundling step is mandatory. It copies both Rust libraries into
`Contents/Frameworks`, verifies that `veilclient-ffi` contains the embedded-node
API, and re-signs the application with the original Flutter entitlements. If
present it also bundles the three optional libraries — call media, Whisper and
translation — and reports each one it did not find, because "this build has no
translation" is a thing to learn here rather than from a button that does
nothing. See the sections on those three below; none of them is built by a
plain macOS build.
The helper uses an ad-hoc signature for local execution. A distributable macOS
artifact must be signed with the project's Developer ID certificate and
notarized after the bundling step.

### Android

Install the native targets once:

```sh
cargo install cargo-ndk --locked
rustup target add aarch64-linux-android armv7-linux-androideabi \
  x86_64-linux-android i686-linux-android
export ANDROID_NDK_HOME="$HOME/Library/Android/sdk/ndk/<installed-version>"
```

Use the actual NDK path reported by Android Studio or your SDK installation.
On Linux and Windows the path will be different.

Fetch the pinned [call engine](#call-media-engine-webrtc) for all three
supported APK architectures, including for debug builds. Android loads it
during startup. For a first local test, use a debug APK.

```sh
python3 fetch-deps.py android
python3 builder.py android --debug
```

With Bash installed, the builder runs `scripts/build-mobile.sh android`
to prepare hidden-volume. The Veil Gradle plugin builds `veilclient-ffi`.
The builder checks native library freshness and verifies the media engine's
provenance for releases.

Release signing is read from the gitignored `android/key.properties`:

```properties
storePassword=<keystore password>
keyPassword=<key password>
keyAlias=<key alias>
storeFile=<absolute path to the keystore>
```

Without release signing credentials, [Gradle](android/app/build.gradle.kts)
rejects a release by default. Keep the signing key for future updates.
After configuring signing, run the release builder.

```sh
python3 builder.py android --release
```

Look in `build/app/outputs/flutter-apk/` for `app-debug.apk` or the three
release files `app-arm64-v8a-release.apk`, `app-armeabi-v7a-release.apk`
and `app-x86_64-release.apk`. CI publishes the split APKs. A separate
`flutter build appbundle --release` after native preparation produces
`build/app/outputs/bundle/release/app-release.aab` outside the APK checks.

### iOS device

iOS builds require macOS and Xcode. Install the Rust targets once:

```sh
rustup target add aarch64-apple-ios aarch64-apple-ios-sim x86_64-apple-ios
```

**There is one iOS build shape, and it includes the VPN.** The Runner target
depends on the `PacketTunnel` app extension and embeds it, `veilclient-ffi` is
always built with the `packet-tunnel` cargo feature, and
`ios/Runner/Runner.entitlements` requests
`com.apple.developer.networking.networkextension` in every configuration.
Unlike macOS there is **no** `NoVpn` entitlements file for iOS and no script
that strips the extension, so there is no "iOS without the VPN capability"
variant to choose. The only thing you can build without that entitlement is an
**unsigned** app, which cannot be installed on a device — see below.

Before the first build, stage the native libraries. This step is not optional
and it is the expensive one:

```sh
scripts/build-mobile.sh ios
(cd ios && pod install)
flutter build ios --release
```

`scripts/build-mobile.sh ios` builds `veilclient-ffi` for the device slice and
then calls `veil_media/ios/build_veil_media_ios.sh`, which **builds the call
engine from a from-source WebRTC checkout**. It expects one at `WEBRTC_ROOT`
(default `~/Projects/veilnetwork/webrtc-checkout`) with `depot_tools` beside
it, and exits immediately if `gn`, `autoninja` or the checkout's bundled clang
is missing. On a machine that has never built WebRTC this is hours and tens of
gigabytes, and there is no prebuilt iOS engine published anywhere to download
instead — see [Call media engine](#call-media-engine-webrtc). Skipping the step
does not degrade gracefully: the staged archives are gitignored, and both the
`veil_media` pod and the PacketTunnel target `-force_load` them, so the link
fails on a missing path.

Open `ios/Runner.xcworkspace` in Xcode first to select a development team
(Xcode → Runner → Signing & Capabilities); the project pins no
`DEVELOPMENT_TEAM`. Because the Network Extension capability is what must be
provisioned, a team that cannot carry that entitlement cannot sign this app —
the same wall `scripts/build-macos-adhoc.sh` documents on the macOS side, where
the answer was to drop the entitlement. That answer does not exist here.

Without provisioning profiles the only path is an unsigned build, which is what
`./builder.py ios` falls back to on such a machine:

```sh
flutter build ios --release --no-codesign
```

That compiles and links everything, including the extension, and produces a
bundle that **cannot be installed on a device**. It is a compile check, not a
build you can run.

Output: `build/ios/iphoneos/Runner.app`.

### iOS Simulator

On Apple Silicon use the repository helper:

```sh
scripts/build-ios-simulator.sh
```

Output: `build/ios/iphonesimulator/Runner.app`.

When using an external Cargo target, select a separate directory for each
checkout. The iOS storage build uses the `hidden-volume` subdirectory of
that target for all three architectures. Flutter resolves these symbols
through Dart FFI and does not require generated Swift reference bindings.

On hosts with the macOS 27 SDK, WebRTC forces its bundled linker for the
host protoc tool. That linker rejects the SDK's arm64e.x1 TAPI targets.
The wrapper selects the Command Line Tools MacOSX26.sdk when installed.
Set `XVEIL_WEBRTC_HOST_SDK` to an absolute path to a compatible macOS SDK
to override that selection. The iOS device and Simulator SDKs are unchanged.
With iOS SDK 27, Runner, PacketTunnel and CocoaPods use a minimum of iOS
15. Older SDKs retain the existing deployment settings. The simulator
build targets ARM64, matching the bundled native libraries.

The helper builds the production dependency graph, including `mobile_scanner 7`
and its Apple Vision implementation; dependency overrides are rejected so a
simulator-only scanner cannot accidentally enter a verified build. It also
checks that the resulting Runner contains an ARM64 slice. Device and simulator
`veilclient-ffi` slices share one staging path, so rerun
`scripts/build-mobile.sh ios` before the next physical-device build.

### Linux

The Linux CMake integration bundles both native `.so` files into the Flutter
application automatically. In-chat video needs no system media stack at all:
`media_kit`/libmpv was rejected (LGPL, plus 40-80 MB of codecs), so Linux plays
video attachments through the native `veil_media` path — WebM demuxed in Dart,
VP8 through the windowed player, Opus through the voice player. Nothing here
needs `libmpv-dev` on the build host or `libmpv2` on a deployed one; this
document asked for both until the claim was checked against the source.

Fetch the call engine before building a release.

```sh
python3 fetch-deps.py linux
python3 builder.py linux --release
```

Find the result in `build/linux/<architecture>/release/bundle/`.
For a debug build, run `python3 builder.py linux --debug`.
CI checks the x64 and ARM64 bundles against Ubuntu 22.04 symbol ceilings
of glibc 2.35 and GLIBCXX 3.4.30.

On-device voice transcription is optional and built separately; see
[On-device speech-to-text](#on-device-speech-to-text-whispercpp) below.

### Windows

From Developer PowerShell, fetch the engine and build the app.

```powershell
python fetch-deps.py windows
python builder.py windows --release
```

The builder stages `veilclient_ffi.dll` beside the executable. The hidden-volume
plugin bundles its own DLL. CMake runs `scripts/stage-windows-vpn.ps1` to build
`veil-vpn-helper` and stage the signed `wintun.dll`.
The output directory is `build\windows\<architecture>\runner\Release\`.

Keep `veilclient_ffi.dll`, `veil_vpn_helper.dll`, `wintun.dll`, and the
hidden-volume DLL beside `xveil.exe` when redistributing the directory. Keep
`WINTUN-LICENSE.txt` in the same distribution. The VPN requests UAC only when
the user starts it; the elevated copy is the same `xveil.exe`, owns ActiveStore
routes for the tunnel lifetime, and exits after rollback. Verify a fresh
extracted bundle and the VPN start/stop rollback on a clean Windows machine
before distribution.

### Call media engine (WebRTC)

Calls, voice messages, video notes and transcription use `libveil_media`.
A fresh clone omits the binaries. For Android, Linux and Windows, run
`python3 fetch-deps.py <target>` before a release build. It chooses the host
architecture for desktop and fetches all three Android variants for Android.

| Platform | What happens without the engine |
|---|---|
| Linux and Windows | Release builds via `builder.py` require the engine. A local debug build may run without calling support. |
| Android | Every selected ABI needs a media engine, including in debug builds. |
| iOS | Linking requires the static archives. Run `scripts/build-mobile.sh ios` first. |
| macOS | Packaging skips an absent library. If present, its provenance and exported symbols must pass verification. |

#### Two routes to the engine: releases, and the expiring one

[release.yml](.github/workflows/release.yml) pins an `ENGINE_RELEASE` tag.
Public engine release assets can be downloaded without a token. Older jobs
that pin only `ENGINE_RUN` require access to GitHub Actions artifacts and a
valid token. Run artifacts expire after the retention period.

The `webrtc-linux.yml` and `webrtc-windows.yml` workflows build the wrappers
against SDKs from [libwebrtc-builds](https://github.com/veilnetwork/libwebrtc-builds).
Both use the same WebRTC revision. An engine release includes seven binaries
and their provenance records.

| Target | Assets |
|---|---|
| Linux | `libveil_media-linux-x64.so`, `libveil_media-linux-arm64.so` |
| Android | `libveil_media-android-arm64.so`, `libveil_media-android-arm.so`, `libveil_media-android-x64.so` |
| Windows | `veil_media-win-x64.dll`, `veil_media-win-arm64.dll` |

Keep each library's `.provenance` record beside it, using the local library
name followed by `.provenance`. Release builds check the source digest and
binary SHA-256. A library with a matching symbol list can still contain an
outdated implementation. Rebuild stale engines from the pinned source.

When `ENGINE_RELEASE` is set, a failed download stops the release build.
The workflow does not silently substitute an older run artifact. The build jobs
have read access. Only the separate publishing job can write release assets.

To publish a new engine, use the same fresh `release_tag` for `webrtc-linux`
and `webrtc-windows`. Then update `ENGINE_RELEASE` in the Android, Linux and
Windows jobs in `release.yml`.

**Apple platforms.** Build the `veil_media` wrapper locally.

The macOS WebRTC cache must enable `rtc_enable_protobuf = true` in `args.gn`.
Rebuild `webrtc` and export its compile commands after changing that setting.
The media build rejects caches without the audio packet adaptation used by
the endpoint's packet-overhead controller. With the pinned linker and a newer
SDK containing unsupported TAPI targets, use `use_lld = false` in that cache
to select the Apple linker.

```sh
# macOS
WEBRTC_SRC=~/Projects/veilnetwork/webrtc-checkout/src WEBRTC_OUT=out/mac-arm64 \
  third_party/veil/flutter/veil_media/macos/build_veil_media_dylib.sh

# iOS — invoked for you by scripts/build-mobile.sh ios, see the iOS section
WEBRTC_ROOT=~/Projects/veilnetwork/webrtc-checkout \
  third_party/veil/flutter/veil_media/ios/build_veil_media_ios.sh [--sim]
```

The macOS builder also writes `libveil_media.dylib.provenance` beside the
library. Keep them together: local app packaging checks the binary SHA, the
current media-source digest and the exported symbols. An existing stale or
unrecorded engine stops packaging; an absent optional engine removes an older
copy from the app bundle. Rebuild the engine rather than generating a record
for a previously downloaded binary. Native wrapper compiles also remap their
source root to `/src/veil-media`, keeping `__FILE__` diagnostics useful without
embedding the local account directory.

For an ad-hoc macOS build, `XVEIL_PACKET_TUNNEL_TARGET_BASE` can place the
separate PacketTunnel Cargo cache on a disk with enough space. Architecture
subdirectories remain isolated; the ordinary FFI `CARGO_TARGET_DIR` is not reused.

On macOS, point `WEBRTC_SRC` and `WEBRTC_OUT` at a built WebRTC checkout
or a compatible mac-arm64 SDK from
[libwebrtc-builds](https://github.com/veilnetwork/libwebrtc-builds).
Run the SDK's `setup.sh` first to select the local Xcode SDK. The iOS script
runs `gn gen` and `autoninja`, so it needs a full checkout with `depot_tools`
and clang. See `third_party/veil/flutter/veil_media/BUILD-INTEGRATION.md` for
the GN arguments.

**If you build WebRTC from source for android anyway**, keep
`build_libwebrtc_android_linux.sh`'s `ARGS` identical to the argument list
`webrtc-linux.yml` pins in `WEBRTC_GN_ARGS_ANDROID` — that is what the
published bundle was configured with, and
`test/webrtc_android_args_test.dart` fails when the two diverge. An engine
built from different gn args is a different engine, and both of them link.

### On-device speech-to-text (whisper.cpp)

Voice transcription runs locally on whisper.cpp, wrapped in a small library
called `veil_whisper`. It is **optional on every platform**: absent, the
Transcribe affordance stays hidden and nothing else changes. It is a build
artifact, gitignored, so a fresh clone has none.

One prerequisite, shared by all four scripts: a whisper.cpp checkout, upstream
rather than a fork. `./fetch-deps.py` fetches it at the pin, into the directory
that target's script will look in — the `WHISPER_SRC` default is `~/whisper.cpp`
for linux and windows but `~/Projects/veilnetwork/whisper.cpp` for macOS and
android, which is easy to get wrong by hand. It fetches the single pinned
commit rather than cloning, since the scripts refuse every other revision
anyway. By hand:

```sh
git clone https://github.com/ggml-org/whisper.cpp
```

**The revision is pinned and the pin is enforced.** `native/whisper/whisper_pin.sh`
holds `WHISPER_PIN`, every build script sources it, and a checkout at any other
commit — or one that is not a git checkout at all — makes the script exit
before it builds anything. That is deliberate: it refuses rather than checking
out over your working tree. Either move the checkout to the pin, or say
explicitly that you are building from something else:

```sh
git -C "$WHISPER_SRC" fetch origin && git -C "$WHISPER_SRC" checkout <WHISPER_PIN>
WHISPER_ALLOW_UNPINNED=1 native/whisper/build_veil_whisper_<platform>.sh   # or this
```

`WHISPER_ALLOW_UNPINNED=1` is the documented escape and it is not free: it
produces an engine whose provenance is not recorded, which is the exact drift
the pin exists to stop — two machines building different engines from the same
commit of xVeil, with nothing saying so. Use it knowingly, and say so in the
commit if the result goes anywhere.

`fetch-deps.py` will not move an existing checkout to the pin either. It
reports the mismatch and the two commands above, for the same reason
`whisper_pin.sh` refuses: checking out over a working tree can throw away
uncommitted work, and that is not a build script's decision to make.

`WHISPER_SRC` points at the checkout and its default is not the same on every
platform, so it is worth setting explicitly. `WHISPER_BUILD_DIR` overrides where
the whisper.cpp build tree goes.

```sh
WHISPER_SRC=~/whisper.cpp native/whisper/build_veil_whisper_macos.sh    # native/whisper/Frameworks/libveil_whisper.dylib
WHISPER_SRC=~/whisper.cpp native/whisper/build_veil_whisper_linux.sh    # native/whisper/linux/libveil_whisper.so
WHISPER_SRC=~/whisper.cpp native/whisper/build_veil_whisper_android.sh  # android/app/src/main/jniLibs/arm64-v8a/
WHISPER_SRC=~/whisper.cpp native/whisper/build_veil_whisper_windows.sh  # native/whisper/windows/veil_whisper.dll
```

The Linux and Windows scripts configure and build whisper.cpp's static CPU
libraries themselves when they are missing; the macOS and Android scripts
expect them already built, and each script's header comment gives the exact
cmake line it wants. The Windows one is bash, not PowerShell — run it under Git
Bash with the MSVC environment already set, which is what `builder.py` does.
Android additionally needs `ANDROID_NDK_HOME`.

`./builder.py <target>` runs the right script for the target as an optional
step, so a failure here does not stop the app from building.

The ggml model is **not** bundled — it is 57 MiB, it does not compress, and
most people never transcribe anything, so the app downloads it on demand and
keeps it once for the whole app (in the support directory, shared by every
profile), verifying a pinned size and SHA-256. Nothing needs staging for that
to work.

For a build that must install without a network, put the model next to the
built library and set `XVEIL_BUNDLE_WHISPER_MODEL=1` — the opt-in Linux,
Android and macOS share. `XVEIL_WHISPER_MODEL` still points at a model
anywhere, and `XVEIL_WHISPER_MODEL_URL` changes where the download comes from
(the default is the canonical whisper.cpp distribution, fetched over plain
HTTPS from the person's own address — worth knowing in this app).

### On-device translation

Message translation uses CTranslate2 and OPUS-MT locally. The wrapper is
optional. Run `python3 fetch-deps.py --with-translate` to clone the
[CTranslate2 fork](https://github.com/veilnetwork/CTranslate2) and
[SentencePiece](https://github.com/google/sentencepiece). Build them with
the CMake flags in the [platform scripts](native/translate/). The iOS script
can build missing prerequisites and applies the SentencePiece shim. For
cross-compilation, set `SPM_PROTOC_EXECUTABLE` to a host copy of `protoc`.

Set `CT2_SRC` and `SPM_SRC` to override the source paths. Scripts default to
`~/Projects/veilnetwork/{CTranslate2,sentencepiece}` on Unix and directories
under the home folder on Windows. Set `SPM_BUILD` and `CT2_BUILD` for custom
build directories. Android uses `CT2_DIST` instead of `CT2_BUILD`.
Run the wrapper script for your target.

```bash
native/translate/build_veil_translate_macos.sh          # native/translate/Frameworks/libveil_translate.dylib
native/translate/build_veil_translate_android.sh        # android/app/src/main/jniLibs/arm64-v8a/ (+ libomp.so)
native/translate/build_veil_translate_ios.sh            # libveil_translate.a       (device)
native/translate/build_veil_translate_ios.sh --simulator # libveil_translate-sim.a  (Simulator)
native/translate/build_veil_translate_linux.sh          # native/translate/linux/libveil_translate.so
```

On Windows the script is PowerShell and wants a Developer PowerShell, because
it drives `cl.exe`, `link.exe` and `dumpbin.exe` directly:

```powershell
native\translate\build_veil_translate_windows.ps1       # native\translate\windows\veil_translate.dll
```

The scripts check the target architecture and exported symbols. For an
Android device test, connect a phone and point `VEIL_TRANSLATE_TEST_MODEL`
at a converted model directory. Packaging picks up the wrapper at the path
shown above. Keep `libomp.so` with the Android wrapper.

On iOS, build separate archives for device and Simulator, even on arm64.
The generated `ios/Flutter/TranslateLink.xcconfig` selects the archive for
each SDK if present. Rebuild the app and check exports for each product
you built.

```bash
scripts/check-ios-translate-link.sh --simulator
scripts/check-ios-translate-link.sh --device
```

Models are separate from the wrapper. Run
`native/translate/convert-model.sh <from> <to>` in a Python environment
with `ctranslate2`, `transformers` and `torch`. The script reports sizes
and SHA-256 digests. Install a converted language pair from Settings or
receive a `.veiltranslate` file in chat.

### Verification

Fast Flutter checks:

```sh
(cd browser && flutter pub get --enforce-lockfile)
flutter analyze
# macOS: export TMPDIR=/private/tmp/
flutter test
```

On macOS, run the Flutter suite against the freshly built native libraries with:

```sh
export TMPDIR=/private/tmp/
scripts/build-native.sh
VEIL_FFI_DYLIB="${CARGO_TARGET_DIR:-$PWD/third_party/veil/target}/debug/libveilclient_ffi.dylib" \
XVEIL_HV_DYLIB="${CARGO_TARGET_DIR:-$PWD/third_party/hidden-volume/target}/debug/libhidden_volume_ffi.dylib" \
flutter test
```

Native smoke checks:

```sh
cargo test --manifest-path third_party/veil/Cargo.toml \
  -p veilclient-ffi --features node-embedded
cargo test --manifest-path third_party/hidden-volume/Cargo.toml --workspace
```

If the macOS app cannot load its native libraries, inspect the installed
bundle with `python3 scripts/check_macos_native_load.py /path/to/xveil.app`.
Rebuild it with the matching profile. If iOS reports a
wrong-architecture linker error, rebuild the correct device or simulator slice.
If Android cannot find a linker or target, verify `ANDROID_NDK_HOME`,
`cargo-ndk`, and all four Rust targets.

---

## Русский

Для обычной релизной сборки на компьютере требуется Go 1.24+.
Оставьте xveil-start рядом с приложением. [Инструкция по обновлению](native/desktop-update/README.md)
описывает подпись релиза, распространение на macOS и раздачу архивов.

### Схема сборки

xVeil — Flutter-приложение с двумя нативными зависимостями на Rust:

- `veilclient-ffi` предоставляет клиент overlay-сети veil и встроенный узел;
- `hidden-volume-ffi` предоставляет отрицаемое зашифрованное хранилище.

Обычная Flutter-сборка подходит для работы над интерфейсом, но полноценная
сборка должна содержать обе нативные библиотеки. Если явно не указано обратное,
все команды ниже выполняются из корня репозитория xVeil.

### Коротко

Две точки входа покрывают все цели с хоста Windows, Linux или macOS:

```sh
./prepare.py [target]     # довести чистую машину до состояния «можно собирать»
./builder.py [target]     # нативные библиотеки и само приложение
```

`target` по умолчанию — система самой машины; допустимы `android`, `linux`,
`windows`, `macos`, `ios`. `--debug` даёт отладочную сборку, `--dry-run`
печатает план и ничего не выполняет — в том числе для цели, которую этот хост
собрать не может, так что план для Windows можно посмотреть с мака.

Релизная сборка сначала готовит нативные библиотеки, затем запускает Flutter
в отдельной защищённой копии исходников. Фиксация зависимостей и замена путей
к пакетам исключают имена домашних каталогов из Dart AOT. Для выпуска используйте
`builder.py`. Он проверяет результат до экспорта и сохраняет файлы Apple dSYM
отдельно в `build/private-symbols/`. Не включайте их в публичные архивы.
Отладочные сборки выполняются в исходном каталоге.

Добавляя ресурс Flutter вне `assets/`, проверьте
[список файлов рабочей копии](scripts/aot_workspace.py). Например,
`browser/src/web-calls.js` и `browser/src/rtc-wire.js` нужны приложению
даже при сборке без браузерного превью.

На macOS нативные библиотеки дополнительно загружаются в отдельном процессе
до экспорта и после копирования: одной корректной подписи недостаточно.
Отладочные записи Mach-O удаляются средствами Apple перед подписью, а не
во время Rust-линковки, которая могла повредить LINKEDIT.

`prepare.py` ставит Rust и кросс-цели, cargo-ndk, командные инструменты
Android и NDK, системные пакеты Linux, CocoaPods, git-подмодули с нативными
библиотеками и пакеты Dart. Для того, что требует принятия лицензии или
десятков гигабайт — сам Flutter, Xcode, Visual Studio — он останавливается и
называет точную команду: запускать такое без спроса, потому что человек ввёл
одно слово, хуже, чем спросить. Повторный запуск безопасен: скрипт сообщает,
что уже сделано.

В конце он забирает три нативные зависимости, которых **в чекауте нет вообще**
— движок звонков WebRTC, чекаут whisper.cpp на закреплённой ревизии и (по
запросу) два дерева исходников для перевода, — а затем печатает, что на этом
хосте есть, чего нет и чего стоит каждое отсутствие. Последнее и есть причина
читать вывод, а не пролистывать его: отсутствующий движок ломает сборку не на
всех платформах, а там, где не ломает, приложение собирается, запускается,
выглядит здоровым и не умеет голосовые.

Только эта часть — после истёкшего пина, на машине с уже готовыми
инструментами или в CI:

```sh
./fetch-deps.py [target] [--with-translate]
```

Он никогда не собирает CTranslate2 и SentencePiece (это часы), не двигает
подмодули (они закреплены на релизных тегах) и не делает checkout поверх
существующего рабочего дерева whisper.cpp (так можно потерять незакоммиченное).
Вместо этого он называет точную команду. См.
[Нативные зависимости](#нативные-зависимости-чего-нет-в-чекауте).

`builder.py` вызывает скрипты, описанные ниже, а не заменяет их — поэтому
разделы по платформам остаются источником правды о происходящем, а всё
нестандартное (выкладка одной DLL, обход подписи) по-прежнему можно выполнить
руками.

### С нуля

`prepare.py` намеренно останавливается на всём, что требует согласия с
лицензией или десятков гигабайт. Этот раздел — что делать, когда он
остановился. Один раз выполняете это, дальше `prepare.py` доделывает остальное.

**Диск.** Закладывайте ~100 ГБ, если собираетесь работать итеративно: основная
статья — debug-деревья Rust (один veil дорастает до ~22 ГБ), и каждая новая
платформа добавляет своё. Разовая сборка требует заметно меньше, но `cargo
clean` придётся звать часто.

**macOS — Xcode.** Одних command-line tools для сборок под macOS и iOS
недостаточно, нужен полный Xcode.

```sh
xcode-select --install                       # command-line tools
# затем сам Xcode из App Store (~10 ГБ), и:
sudo xcodebuild -license accept
sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
xcodebuild -runFirstLaunch
```

`xcode-select -s` здесь существен: если выбраны только command-line tools,
Flutter сообщает, что Xcode отсутствует, хотя он установлен.

**macOS — остальное.**

```sh
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
brew install --cask flutter          # либо скачать SDK и добавить bin/ в PATH
brew install cocoapods
curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh
```

**Android, на любом хосте.** Проще всего через Android Studio — он ставит SDK,
NDK и JDK разом. Без него: поставьте JDK 17 и command-line tools, а пакеты SDK
докачает `prepare.py android`. Перед запуском укажите `ANDROID_HOME` на SDK
(`~/Library/Android/sdk` на macOS, `~/Android/Sdk` на Linux).

**Windows.** Visual Studio с нагрузкой *Desktop development with C++* — одних
Build Tools для `flutter build windows` не хватает. Git for Windows даёт bash,
который нужен `builder.py` для обёртки whisper.

**Linux.** Здесь всё ставится пакетами; `prepare.py` знает списки для apt, dnf,
pacman и zypper. Для семейства Debian это:

```sh
sudo apt-get install -y build-essential binutils clang cmake ninja-build \
  pkg-config libgtk-3-dev liblzma-dev libayatana-appindicator3-dev \
  unzip curl git
sudo apt-get install -y libclang-dev        # ставится отдельно, см. ниже
```

Этот список — ровно то, что ставит `prepare.py`. Три имени в нём стоят по
причинам, которых нет в документации Flutter, и до сверки списка с тем, что
это дерево на самом деле вызывает, их не было:

- **`build-essential`** — `native/whisper/build_veil_whisper_linux.sh` прямо
  вызывает `g++`, а скрипт перевода берёт `g++`/`gcc` по умолчанию в `CXX`/`CC`.
  `clang` ни одного из этих имён не даёт. Оттуда же берётся `make`: ни сборка
  whisper, ни вызовы `cmake-rs` внутри `btls-sys` и `librocksdb-sys` не
  передают `-G`, поэтому cmake выбирает Unix Makefiles, а `ninja-build` из
  этого списка не используется вовсе.
- **`binutils`** — `nm` и `strip`, которые вызывают скрипты whisper и перевода
  и `scripts/check-media-symbols.sh`.
- **`libclang-dev`** — то, что bindgen открывает через dlopen для `btls-sys` и
  `librocksdb-sys`. `prepare.py` ставит его отдельным шагом, и неудача там —
  предупреждение, а не конец работы: дистрибутивы расходятся в том, лежит ли
  неверсионированный `libclang.so` в обычном пакете `clang`. В Ubuntu 26.04 —
  не лежит.

`prepare.py` также ставит `libayatana-appindicator*` отдельным пакетом на dnf,
pacman и zypper. Раньше на всех трёх его не было вовсе: против живого архива
проверено только имя для apt, а непроверенное имя внутри одной транзакции
`install a b c` уронило бы вместе с собой все остальные пакеты. Риск был
настоящий, а вывод — нет: получалось, что `flutter build linux` падал на
configure на любом не-Debian дистрибутиве *после* успешного отчёта
`prepare.py`. Если ставить по одному, иначе названный пакет стоит одной строки
вывода.

**`libmpv-dev` в списке нет намеренно.** Этот документ раньше его требовал, и
это было неверно: `media_kit`/libmpv отвергнут решением (об этом говорят
`pubspec.yaml` и три файла в `lib/`), `linux/CMakeLists.txt` проверяет GTK и
больше ничего, а релизная задача собирает Linux-бандл без него. Видео в чате
Linux проигрывает нативным путём `veil_media`. Если он у вас установлен —
ничто здесь его не использует.

На Linux ARM64 клонируйте Flutter SDK командой
`git clone -b stable https://github.com/flutter/flutter.git` и добавьте его
каталог `bin` в PATH. В каталоге xVeil запустите `python3 fetch-deps.py linux`
для загрузки движка звонков под ARM64.

**Дальше — одинаково для всех хостов:**

```sh
git -c url."https://github.com/".insteadOf=git@github.com: clone --recurse-submodules https://github.com/veilnetwork/xVeil.git
cd xVeil
./prepare.py            # или: ./prepare.py android|ios|linux|windows|macos
flutter doctor -v       # для вашей цели не должно остаться блокирующих пунктов
./builder.py
```

**Подпись — только для платформ Apple.** Обе Apple-цели содержат расширение
packet-tunnel, и приложение вместе с расширением просят
`com.apple.developer.networking.networkextension` — ограниченное право, которому
нужен provisioning-профиль, а профилю нужна учётная запись Apple Developer. Из
этого следует всё остальное, поэтому сначала прочитайте разделы macOS и iOS
ниже: для macOS обход описан, а для iOS **его нет**. Ни одна из Apple-целей не
публикуется через CI намеренно — без подписи артефакт всё равно никто не сможет
запустить, — так что на платформах Apple вы собираете локально и для себя.

### Требования

Общие требования:

- Git с поддержкой submodule;
- стабильный Flutter. Сейчас проверена связка Flutter 3.44.0 и Dart 3.12.0;
  `pubspec.yaml` требует Dart 3.12 или новее;
- стабильный Rust. Учитывайте версии из rust-toolchain.toml нативных зависимостей;
- платформенный toolchain, который проверяет `flutter doctor -v`.

Дополнительные требования:

- macOS/iOS: актуальные Xcode Command Line Tools и CocoaPods;
- Android: Android SDK, Android NDK, JDK 17, `cargo-ndk` и четыре Android target
  для Rust;
- Linux: зависимости Flutter Desktop для Linux, включая CMake, Ninja и
  заголовочные файлы GTK, плюс компилятор C++ и `make` — три легко
  пропускаемых имени перечислены в разделе про Linux-хост выше;
- Windows: Visual Studio с workload «Desktop development with C++» и Windows
  SDK.

Клонирование и подготовка:

```sh
git clone --recurse-submodules git@github.com:veilnetwork/xVeil.git
cd xVeil
git submodule update --init --recursive
flutter doctor -v
flutter pub get
```

Не заменяйте зафиксированные ревизии submodule произвольными ветками: xVeil
тестируется с конкретными коммитами `third_party/veil` и
`third_party/hidden-volume`, записанными в родительском репозитории.

### Материалы production-сети

По умолчанию релизные сборки используют production-сеть, а отладочные —
тестовую сеть. Для явного выбора задайте `XVEIL_NETWORK=prod` или
`XVEIL_NETWORK=testnet` при запуске сборщика.

Для подключения к production-узлам через obfs4 до сборки поместите общий
ключ в `assets/prod/obfs4_psk.b64`. Этот файл исключён из Git. Не добавляйте
его в коммиты. Сборщик Android сверяет наличие и содержимое файлов
`seeds.json` и `obfs4_psk.b64` в каждом релизном APK с каталогом выбранной
сети. Доступность узлов нужно проверять отдельно.

### Нативные зависимости: чего нет в чекауте

Три нативных куска лежат в gitignore или вообще вне этого репозитория, так что
в свежем клоне их нет, и каждый добывается своим способом:

| Кусок | Для чего | Как приходит | Без него теряется |
|---|---|---|---|
| `libveil_media` | движок звонков WebRTC | готовая библиотека из закреплённого релиза для Android, Linux и Windows | звонки, голосовые, видеозаметки, видео в чате и распознавание речи |
| whisper.cpp | распознавание речи на устройстве | чекаут апстрима на закреплённом коммите, собирается обёрткой | кнопка «Расшифровать» |
| CTranslate2 + SentencePiece | перевод на устройстве | два чекаута вне репозитория, собираются статически с конкретными флагами cmake | перевод |

Одна команда забирает всё, что этот хост может иметь, и сообщает об остальном:

```sh
./fetch-deps.py [target] [--with-translate]
```

`./prepare.py` уже вызывает её в конце. Она определяет хост, забирает только
уместное и заканчивает отчётом, где названо, чего она НЕ получила и чего это
стоит, — потому что только движок и только на части платформ виден как ошибка
сборки. Всё остальное отказывает тем, что приложение молча остаётся без
функции.

Чего она не делает: не собирает CTranslate2 и SentencePiece (это часы — с
`--with-translate` она их клонирует и на этом останавливается), не двигает
подмодули (они закреплены на релизных тегах) и не делает checkout поверх
существующего рабочего дерева whisper.cpp. В каждом случае она называет точную
команду.

Подробности — в трёх разделах после платформенных:
[Движок звонков](#движок-звонков-webrtc),
[Распознавание речи](#распознавание-речи-на-устройстве-whispercpp) и
[Перевод](#перевод-на-устройстве).

### macOS

**Коротко — и начинать стоит с этого:**

```sh
./builder.py macos             # --debug для отладочной сборки
```

`builder.py` сам выбирает путь под машину, на которой запущен. Он смотрит
provisioning-профили в `~/Library/MobileDevice/Provisioning Profiles`; если их
нет — молча уходит на ad-hoc-путь, описанный ниже, и сообщает об этом. Дальше
он собирает нативные библиотеки, необязательную обёртку whisper, укладывает
dylib'ы и в конце проверяет РЕЗУЛЬТАТ: что обе обязательные библиотеки лежат в
`Contents/Frameworks`, называя каждую отсутствующую необязательную вместе с
функцией, которая с ней пропала. Ради этой проверки его и стоит предпочесть:
бандл может собраться успешно и всё равно остаться без библиотеки, которой
нужна функция.

**Встроенный Yggdrasil на Linux**

Релизные сборки Linux, Windows и Android задают `XVEIL_YGG_UPLINK=auto`.
Для локальной сборки, включая macOS, используйте то же значение. Пустое
значение оставляет только системный режим. Для изолированной сборки можно
указать одного соседа в формате `IPv4:порт#публичный_ключ`. В этом случае
поиск отключён. Закрытый ключ передавать нельзя.

На Linux x64 или arm64 с установленной целевой платформой GNU для Rust
выполните `python3 builder.py linux --release`. Распространяйте каталог
сборки целиком. Сборщик сверяет архитектуры ELF и помещает
`xveil-yggdrasil` и лицензию рядом с `xveil`. При сборке без заданного
соседа оба файла удаляются. Приложение отклоняет символьные ссылки и
исполняемые файлы узла, доступные на запись группе или остальным
пользователям. Системный режим выбирается отдельно.

**Встроенный Yggdrasil на Android**

Укажите `XVEIL_YGG_UPLINK=auto` для автоматического поиска.
Выполните `python3 builder.py android --debug` или укажите `--release`.
Нужны cargo-ndk, Android NDK и целевые платформы Rust
`aarch64-linux-android`, `armv7-linux-androideabi` и `x86_64-linux-android`.
Сборщик готовит исполняемый файл для каждой архитектуры и побайтно сверяет
его и лицензию в каждом APK. Одного параметра Flutter для упаковки мало.
Без настройки проверка отклонит APK с оставшимся от прошлой сборки модулем.
Узел запускается только из каталога библиотек, куда его установил Android.
Встроенный режим требует согласия в профиле и разрешения P2P, работает
без VPN, TUN и маршрутизации подсетей. Для системного узла действуют
настройки внешней службы.

**Встроенный Yggdrasil на macOS**

Задайте `XVEIL_YGG_UPLINK=auto` или укажите одного соседа в формате
`IPv4:порт#публичный_ключ`, ключ состоит из 64 строчных шестнадцатеричных
символов. Сосед видит IP-адрес подключения. Поиск доступен в режиме `auto`. При ручной сборке передайте Flutter также
`"--dart-define=XVEIL_YGG_UPLINK=$XVEIL_YGG_UPLINK"`. Упаковщик сверит
параметр с конфигурацией Flutter, соберёт процесс для каждой архитектуры
приложения и подпишет его в `Contents/Helpers`. В релизе процесс наследует
песочницу приложения. Проверка запуска выполняется командой
`TMPDIR=/private/tmp/ XV_YGG_SANDBOX_TEST=1 python3 -B scripts/test_macos_yggdrasil.py`.

В такой сборке при включении Yggdrasil в настройках приватности выбран
встроенный узел. Для запуска снова откройте профиль. Системный узел
выбирается отдельно. Если параметр сборки не указан, упаковщик удаляет
старый вспомогательный процесс из комплекта. Прежние установки с
системным узлом продолжат работать. После выбора встроенного узла
приложение не перейдёт на системный адрес без разрешения пользователя.

Проверка профилей — эвристика: спрашивается, есть ли хоть что-то в том
каталоге, а не подходит ли профиль этому приложению. Машина с чужими профилями
от другого проекта уйдёт на путь с подписью и упадёт на ней — тогда запускайте
ad-hoc-скрипт руками.

Сборка с локальной подписью ad-hoc предназначена для проверки на этом Mac.
Для распространения приложения используйте Developer ID и нотариализацию Apple.
**Руками**, если нужны отдельные шаги. Debug-сборка:

```sh
scripts/build-native.sh
flutter build macos --debug
scripts/bundle-macos-dylibs.sh debug
```

Release-сборка:

```sh
scripts/build-native.sh --release
flutter build macos --release
scripts/bundle-macos-dylibs.sh release
```

**Без аккаунта Apple Developer обе команды выше падают** — и debug тоже, не
только release. Приложение и расширение PacketTunnel просят
`com.apple.developer.networking.networkextension`, а это ограниченное право:
ему нужен provisioning-профиль, который без аккаунта не выпустить. Всё
компилируется и падает на подписи. Вместо этого:

```sh
scripts/build-native.sh          # --release для релизной сборки
scripts/build-macos-adhoc.sh debug     # или: release
```

Скрипт подписывает ad-hoc по `{Debug,Release}NoVpn.entitlements` и удаляет из
бандла уже собранный `PlugIns/PacketTunnel.appex`, поэтому VPN в результате
нет — сегодня это ничего не стоит, потому что macOS-VPN ровно по этой причине
никогда и не работал. Порядок здесь важен, и скрипт его соблюдает: вызываемый
им шаг bundling переподписывает ИСХОДНЫМИ entitlements и тем самым возвращает
ограниченное право VPN обратно, поэтому расширение выбрасывается и подпись
переделывается по NoVpn уже после него, а затем скрипт падает, если `codesign`
всё ещё показывает `networkextension`. Оставленное при ad-hoc подписи, это
право не даёт предупреждения — процесс убивают при запуске.

Результаты:

- debug: `build/macos/Build/Products/Debug/xveil.app`;
- release: `build/macos/Build/Products/Release/xveil.app`.

Шаг bundling обязателен. Он копирует обе Rust-библиотеки в
`Contents/Frameworks`, проверяет наличие API встроенного узла и повторно
подписывает приложение с исходными Flutter entitlements. При наличии
добавляются и три необязательные библиотеки — звонки, Whisper и перевод, — а
про каждую ненайденную он сообщает: «в этой сборке нет перевода» лучше узнать
здесь, чем от кнопки, которая ничего не делает. Ни одна из трёх обычной
сборкой macOS не собирается — см. разделы про них ниже.
Скрипт использует ad-hoc подпись для локального запуска. Дистрибутив macOS нужно
после bundling подписать сертификатом Developer ID проекта и нотариализовать.

### Android

Один раз установите необходимые target:

```sh
cargo install cargo-ndk --locked
rustup target add aarch64-linux-android armv7-linux-androideabi \
  x86_64-linux-android i686-linux-android
export ANDROID_NDK_HOME="$HOME/Library/Android/sdk/ndk/<installed-version>"
```

Используйте реальный путь к NDK из Android Studio или вашего Android SDK. В
Linux и Windows путь будет отличаться.

Загрузите закреплённый [движок звонков](#движок-звонков-webrtc) для всех трёх
архитектур APK. Android загружает его при запуске даже в отладочной сборке.
Для первой локальной проверки соберите отладочный APK.

```sh
python3 fetch-deps.py android
python3 builder.py android --debug
```

При наличии Bash сборщик запускает `scripts/build-mobile.sh android`
для подготовки hidden-volume. Плагин Veil для Gradle собирает `veilclient-ffi`.
Сборщик проверяет актуальность нативных библиотек, а при выпуске ещё и
происхождение движка звонков.

Параметры release-подписи читаются из игнорируемого Git файла
`android/key.properties`:

```properties
storePassword=<пароль хранилища>
keyPassword=<пароль ключа>
keyAlias=<алиас ключа>
storeFile=<абсолютный путь к keystore>
```

По умолчанию [Gradle](android/app/build.gradle.kts) отклоняет релизную
сборку без данных для подписи. Сохраните ключ для будущих обновлений.
Настроив подпись, запустите сборку.

```sh
python3 builder.py android --release
```

В каталоге `build/app/outputs/flutter-apk/` появится `app-debug.apk` либо три
релизных файла `app-arm64-v8a-release.apk`, `app-armeabi-v7a-release.apk`
и `app-x86_64-release.apk`. CI публикует отдельные APK для каждой архитектуры.
Команда `flutter build appbundle --release` после подготовки нативных библиотек
создаёт `build/app/outputs/bundle/release/app-release.aab`. Проверки APK
к этому файлу не применяются.

### Физическое устройство iOS

Для iOS необходимы macOS и Xcode. Один раз установите Rust target:

```sh
rustup target add aarch64-apple-ios aarch64-apple-ios-sim x86_64-apple-ios
```

**Вариант сборки под iOS ровно один, и он с VPN.** Цель Runner зависит от
расширения `PacketTunnel` и встраивает его, `veilclient-ffi` всегда собирается
с cargo-фичей `packet-tunnel`, а `ios/Runner/Runner.entitlements` просит
`com.apple.developer.networking.networkextension` во всех конфигурациях. В
отличие от macOS, для iOS **нет** файла entitlements `NoVpn` и нет скрипта,
выбрасывающего расширение, — то есть выбрать «iOS без VPN» негде. Без этого
права собирается только **неподписанное** приложение, которое нельзя поставить
на устройство (см. ниже).

Перед первой сборкой выложите нативные библиотеки. Шаг обязательный, и он же
самый дорогой:

```sh
scripts/build-mobile.sh ios
(cd ios && pod install)
flutter build ios --release
```

`scripts/build-mobile.sh ios` собирает `veilclient-ffi` под срез устройства, а
затем вызывает `veil_media/ios/build_veil_media_ios.sh`, который **собирает
движок звонков из исходного чекаута WebRTC**. Он ждёт чекаут в `WEBRTC_ROOT`
(по умолчанию `~/Projects/veilnetwork/webrtc-checkout`) с `depot_tools` рядом и
завершается сразу, если нет `gn`, `autoninja` или clang из самого чекаута. На
машине, где WebRTC никогда не собирали, это часы и десятки гигабайт, и скачать
готовый iOS-движок неоткуда — см. [«Движок звонков»](#движок-звонков-webrtc). Пропустить шаг не выйдет:
архивы в gitignore, а и pod `veil_media`, и цель PacketTunnel делают по ним
`-force_load`, так что линковка падает на отсутствующем пути.

Откройте `ios/Runner.xcworkspace` в Xcode и выберите Development Team (в
проекте `DEVELOPMENT_TEAM` не задан). Провизионить нужно именно возможность
Network Extension, поэтому команда, которая не может нести это право, подписать
приложение не сможет — та же стена, что описана в
`scripts/build-macos-adhoc.sh` для macOS, где выходом было убрать право. Здесь
такого выхода нет.

Без provisioning-профилей остаётся только неподписанная сборка — на такой
машине `./builder.py ios` сам уходит на неё:

```sh
flutter build ios --release --no-codesign
```

Она компилирует и линкует всё, включая расширение, и даёт бандл, который
**нельзя поставить на устройство**. Это проверка компиляции, а не сборка,
которую можно запустить.

Результат: `build/ios/iphoneos/Runner.app`.

### Симулятор iOS

На Apple Silicon используйте скрипт проекта:

```sh
scripts/build-ios-simulator.sh
```

Результат: `build/ios/iphonesimulator/Runner.app`.

Для каждой рабочей копии выбирайте отдельный внешний каталог Cargo.
Библиотеки хранилища для трёх архитектур iOS собираются в его подкаталоге
`hidden-volume`. Flutter обращается к ним через Dart FFI. Генерировать
отдельные привязки Swift для этой сборки не требуется.

Для сборки утилиты protoc на Mac WebRTC принудительно выбирает свой
линковщик. Он не распознаёт arm64e.x1 в файлах TAPI из macOS SDK 27.
Если установлена MacOSX26.sdk из Command Line Tools, скрипт выбирает
её для инструментов Mac. Абсолютный путь к другой совместимой macOS SDK
можно задать через `XVEIL_WEBRTC_HOST_SDK`. Выбор SDK устройства и
симулятора iOS при этом сохраняется. Для iOS SDK 27 минимальная версия
системы для Runner, PacketTunnel и CocoaPods составляет 15. Для прежних
SDK настройки сохранены. Архитектура симулятора ARM64 совпадает с
архитектурой встроенных нативных библиотек.

Скрипт собирает production-граф зависимостей, включая `mobile_scanner 7` и его
реализацию на Apple Vision; dependency overrides запрещены, чтобы в проверенную
сборку случайно не попал simulator-only сканер. Также проверяется наличие ARM64
slice в готовом Runner. Device- и simulator-варианты `veilclient-ffi` используют
один путь staging, поэтому перед следующей сборкой для физического устройства
снова выполните `scripts/build-mobile.sh ios`.

### Linux

Linux-интеграция CMake автоматически добавляет обе нативные `.so` в Flutter-
приложение. Никакой системный медиастек для видео в чате не нужен:
`media_kit`/libmpv отвергнут (LGPL плюс 40-80 МБ кодеков), поэтому Linux
проигрывает видеовложения нативным путём `veil_media` — WebM разбирается в
Dart, VP8 идёт через оконный плеер, Opus — через плеер голосовых. Ни
`libmpv-dev` на машине сборки, ни `libmpv2` у пользователя не требуются; этот
документ требовал и то и другое, пока утверждение не сверили с исходниками.

Для релизной сборки загрузите движок звонков и соберите приложение.

```sh
python3 fetch-deps.py linux
python3 builder.py linux --release
```

Результат находится в `build/linux/<архитектура>/release/bundle/`.
Для отладки используйте `python3 builder.py linux --debug`.
В CI сборки x64 и ARM64 проходят проверку версий символов на совместимость
с Ubuntu 22.04. Верхние границы составляют glibc 2.35 и GLIBCXX 3.4.30.

Локальная транскрипция голосовых необязательна и собирается отдельно — см.
[«Распознавание речи на устройстве»](#распознавание-речи-на-устройстве-whispercpp) ниже.

### Windows

Из Developer PowerShell выполните следующие команды.

```powershell
python fetch-deps.py windows
python builder.py windows --release
```

Сборщик помещает `veilclient_ffi.dll` рядом с приложением. Плагин hidden-volume
добавляет свою DLL. CMake запускает `scripts/stage-windows-vpn.ps1` для сборки
`veil-vpn-helper` и установки подписанной `wintun.dll`.
Результат находится в `build\windows\<архитектура>\runner\Release\`.

При распространении оставляйте рядом с `xveil.exe` `veilclient_ffi.dll`,
`veil_vpn_helper.dll`, `wintun.dll` и DLL hidden-volume, а также включайте
`WINTUN-LICENSE.txt`. VPN запрашивает UAC только при включении: elevated-копия —
это тот же `xveil.exe`, она владеет маршрутами ActiveStore до остановки и
завершается после rollback. Перед публикацией проверьте свежераспакованный
каталог и полный start/stop rollback VPN на чистой Windows-машине.

### Движок звонков (WebRTC)

Звонки, голосовые сообщения, видеозаметки и распознавание речи используют
`libveil_media`. Репозиторий не хранит готовые библиотеки. Для Android, Linux
и Windows выполните `python3 fetch-deps.py <платформа>` до релизной сборки.
Скрипт выберет архитектуру компьютера для настольной версии и загрузит
все три варианта для Android.

| Платформа | Что происходит без движка |
|---|---|
| Linux и Windows | `builder.py --release` требует движок. Локальная отладочная сборка может работать без звонков. |
| Android | Каждой выбранной ABI нужен движок, в том числе в отладочной сборке. |
| iOS | Для линковки нужны статические библиотеки. Подготовьте их командой `scripts/build-mobile.sh ios`. |
| macOS | Упаковка пропускает отсутствующую библиотеку. Если она есть, проверяются происхождение и экспортируемые символы. |

#### Два пути к движку: релизы и истекающий

В [release.yml](.github/workflows/release.yml) указан тег `ENGINE_RELEASE`.
Библиотеки этого релиза доступны без токена. Для старых версий с одним
`ENGINE_RUN` нужен доступ к артефактам GitHub Actions и действующий токен.
После истечения срока хранения артефакты прогона могут быть недоступны.

Процессы `webrtc-linux.yml` и `webrtc-windows.yml` собирают обёртки на основе
SDK из [libwebrtc-builds](https://github.com/veilnetwork/libwebrtc-builds).
Оба процесса используют одну ревизию WebRTC. В релиз движка входят семь
библиотек и записи о происхождении каждой.

| Платформа | Библиотеки |
|---|---|
| Linux | `libveil_media-linux-x64.so`, `libveil_media-linux-arm64.so` |
| Android | `libveil_media-android-arm64.so`, `libveil_media-android-arm.so`, `libveil_media-android-x64.so` |
| Windows | `veil_media-win-x64.dll`, `veil_media-win-arm64.dll` |

Храните файл `.provenance` рядом с библиотекой, добавив это расширение
к её локальному имени. Релизная сборка проверяет хеш исходников и SHA-256
библиотеки. Даже при совпадении списка символов реализация может оказаться
устаревшей. В этом случае пересоберите движок из закреплённых исходников.

Если задана переменная `ENGINE_RELEASE`, ошибка скачивания останавливает
релизную сборку. Автоматической подмены старым артефактом нет. Задачи сборки
получают доступ на чтение. Право записи есть у отдельной задачи публикации.

Чтобы выпустить новую версию движка, используйте один новый `release_tag`
в процессах `webrtc-linux` и `webrtc-windows`. После публикации обновите
`ENGINE_RELEASE` для Android, Linux и Windows в `release.yml`.

**Платформы Apple.** Соберите обёртку `veil_media` локально.

В кэше WebRTC для macOS в `args.gn` нужно включить `rtc_enable_protobuf = true`,
заново собрать `webrtc` и экспортировать команды компиляции. Сборка движка
проверяет наличие адаптации аудиопакетов, которую использует контроллер
накладных расходов отправителя. Если закреплённый линковщик не распознаёт
TAPI нового SDK, добавьте в этот кэш `use_lld = false` для линковщика Apple.

```sh
# macOS
WEBRTC_SRC=~/Projects/veilnetwork/webrtc-checkout/src WEBRTC_OUT=out/mac-arm64 \
  third_party/veil/flutter/veil_media/macos/build_veil_media_dylib.sh

# iOS — вызывается из scripts/build-mobile.sh ios, см. раздел про iOS
WEBRTC_ROOT=~/Projects/veilnetwork/webrtc-checkout \
  third_party/veil/flutter/veil_media/ios/build_veil_media_ios.sh [--sim]
```

Сборщик macOS создаёт рядом с библиотекой `libveil_media.dylib.provenance`.
Сохраняйте оба файла: упаковка проверяет SHA бинарника, digest текущих исходников
и экспортируемые функции. Старый движок или отсутствие записи о его сборке
останавливает упаковку. Если необязательный движок отсутствует, его прежняя
копия удаляется из app bundle. Нужно пересобрать движок, а не создавать запись
для ранее скачанного бинарника. Компиляция wrapper также заменяет локальный
корень исходников на `/src/veil-media`: `__FILE__` сохраняет имя файла для
диагностики, не встраивая каталог учётной записи.

Для ad-hoc macOS-сборки `XVEIL_PACKET_TUNNEL_TARGET_BASE` задаёт каталог
отдельного Cargo-кэша PacketTunnel на диске с достаточным местом. Подкаталоги
архитектур остаются раздельными; обычный `CARGO_TARGET_DIR` FFI не используется.

На macOS укажите WEBRTC_SRC и WEBRTC_OUT для собранного дерева WebRTC
или совместимого комплекта mac-arm64 из
[libwebrtc-builds](https://github.com/veilnetwork/libwebrtc-builds).
Для комплекта сначала выполните его `setup.sh`, чтобы выбрать SDK локального Xcode.
Для iOS нужен полный чекаут с `depot_tools` и clang, поскольку скрипт запускает
`gn gen` и `autoninja`. Параметры GN описаны в
`third_party/veil/flutter/veil_media/BUILD-INTEGRATION.md`.

**Если всё же собираете WebRTC из исходников под android**, держите `ARGS` в
`build_libwebrtc_android_linux.sh` в точности такими же, как список в
`WEBRTC_GN_ARGS_ANDROID` из `webrtc-linux.yml`: именно с ними собран
опубликованный комплект, и `test/webrtc_android_args_test.dart` краснеет, когда
они расходятся. Движок с другими аргументами gn — это другой движок, и оба
слинкуются.

### Распознавание речи на устройстве (whisper.cpp)

Расшифровка голосовых работает локально на whisper.cpp через небольшую обёртку
`veil_whisper`. Она **необязательна на всех платформах**: без неё кнопка
расшифровки просто не появляется. Это артефакт сборки, он в gitignore, и в
свежем клоне его нет.

Нужен один чекаут — апстрим, не форк. `./fetch-deps.py` забирает его на пине,
причём в тот каталог, куда смотрит скрипт именно этой цели: умолчание
`WHISPER_SRC` — `~/whisper.cpp` для linux и windows, но
`~/Projects/veilnetwork/whisper.cpp` для macOS и android, и руками это легко
перепутать. Забирается один закреплённый коммит, а не клон: скрипты всё равно
отвергают любую другую ревизию. Руками:

```sh
git clone https://github.com/ggml-org/whisper.cpp
```

**Ревизия закреплена, и пин проверяется.** В `native/whisper/whisper_pin.sh`
лежит `WHISPER_PIN`, его подключают все четыре скрипта, и чекаут на другом
коммите (или вовсе не git-чекаут) останавливает скрипт до начала сборки. Это
сделано намеренно: он отказывается работать, а не переключает вам рабочее
дерево. Либо переведите чекаут на пин, либо скажите явно, что собираете из
другого:

```sh
git -C "$WHISPER_SRC" fetch origin && git -C "$WHISPER_SRC" checkout <WHISPER_PIN>
WHISPER_ALLOW_UNPINNED=1 native/whisper/build_veil_whisper_<платформа>.sh
```

`WHISPER_ALLOW_UNPINNED=1` — это задокументированный обход, и он не бесплатный:
получается движок с незаписанным происхождением, ровно тот дрейф, ради которого
пин и существует, — две машины собирают разные движки из одного коммита xVeil, и
ничто об этом не говорит. Пользуйтесь осознанно и упоминайте в коммите, если
результат куда-то уходит.

`fetch-deps.py` тоже не переводит существующий чекаут на пин: он сообщает о
расхождении и печатает две команды выше — по той же причине, по которой
отказывается `whisper_pin.sh`. Checkout поверх рабочего дерева может стереть
незакоммиченное, и это не то решение, которое принимает build-скрипт.

`WHISPER_SRC` указывает на чекаут, и умолчание у него на разных платформах
разное — задавайте явно. `WHISPER_BUILD_DIR` меняет каталог сборки whisper.cpp.

```sh
WHISPER_SRC=~/whisper.cpp native/whisper/build_veil_whisper_macos.sh    # native/whisper/Frameworks/libveil_whisper.dylib
WHISPER_SRC=~/whisper.cpp native/whisper/build_veil_whisper_linux.sh    # native/whisper/linux/libveil_whisper.so
WHISPER_SRC=~/whisper.cpp native/whisper/build_veil_whisper_android.sh  # android/app/src/main/jniLibs/arm64-v8a/
WHISPER_SRC=~/whisper.cpp native/whisper/build_veil_whisper_windows.sh  # native/whisper/windows/veil_whisper.dll
```

Скрипты для Linux и Windows при отсутствии статических CPU-библиотек
whisper.cpp конфигурируют и собирают их сами; macOS- и Android-скрипты ждут их
готовыми, и точную строку cmake каждый называет в своей шапке. Windows-скрипт —
на bash, а не на PowerShell: запускать из Git Bash с уже настроенным окружением
MSVC, как это делает `builder.py`. Android дополнительно требует
`ANDROID_NDK_HOME`.

`./builder.py <цель>` запускает нужный скрипт как необязательный шаг, поэтому
неудача здесь не останавливает сборку приложения.

Ggml-модель **не вшивается**: она весит 57 МиБ, не сжимается, а расшифровкой
пользуются немногие — поэтому приложение скачивает её по требованию и хранит
один раз на всё приложение (в каталоге поддержки, общем для всех профилей),
сверяя закреплённые размер и SHA-256. Готовить для этого ничего не нужно.

Для сборки, которая должна ставиться без сети, положите модель рядом с
собранной библиотекой и задайте `XVEIL_BUNDLE_WHISPER_MODEL=1` — тот же флаг,
что у Linux, Android и macOS. `XVEIL_WHISPER_MODEL` по-прежнему указывает на
модель в любом месте, а `XVEIL_WHISPER_MODEL_URL` меняет адрес загрузки (по
умолчанию — канонический whisper.cpp, обычным HTTPS с адреса самого человека,
что в этом приложении стоит учитывать).

### Перевод на устройстве

Перевод сообщений работает локально через CTranslate2 и OPUS-MT. Обёртка
необязательна. Команда `python3 fetch-deps.py --with-translate` клонирует
[форк CTranslate2](https://github.com/veilnetwork/CTranslate2) и
[SentencePiece](https://github.com/google/sentencepiece). Соберите их с
параметрами CMake из [скриптов для вашей платформы](native/translate/).
Скрипт iOS может собрать недостающие зависимости и подключает файл совместимости
для SentencePiece. При кросс-компиляции укажите в `SPM_PROTOC_EXECUTABLE`
путь к `protoc`, который запускается на сборочной машине.

Переменные `CT2_SRC` и `SPM_SRC` задают пути к исходникам. По умолчанию
скрипты ищут их в `~/Projects/veilnetwork/{CTranslate2,sentencepiece}`
на Unix и в домашнем каталоге на Windows. Для изменения каталогов сборки
задайте `SPM_BUILD` и `CT2_BUILD`. Android использует `CT2_DIST` вместо
`CT2_BUILD`. Запустите скрипт обёртки для своей платформы.

```bash
native/translate/build_veil_translate_macos.sh          # native/translate/Frameworks/libveil_translate.dylib
native/translate/build_veil_translate_android.sh        # android/app/src/main/jniLibs/arm64-v8a/ (+ libomp.so)
native/translate/build_veil_translate_ios.sh            # libveil_translate.a      (устройство)
native/translate/build_veil_translate_ios.sh --simulator # libveil_translate-sim.a (Симулятор)
native/translate/build_veil_translate_linux.sh          # native/translate/linux/libveil_translate.so
```

Под Windows скрипт — на PowerShell, и запускать его нужно из Developer
PowerShell, потому что он напрямую вызывает `cl.exe`, `link.exe` и
`dumpbin.exe`:

```powershell
native\translate\build_veil_translate_windows.ps1       # native\translate\windows\veil_translate.dll
```

Скрипты проверяют архитектуру и экспортируемые символы. Для проверки на
Android подключите телефон и укажите в `VEIL_TRANSLATE_TEST_MODEL` каталог
преобразованной модели. При упаковке приложение найдёт обёртку по пути
выше. Для Android сохраните рядом с ней `libomp.so`.

Для устройства iOS и симулятора соберите отдельные архивы даже на arm64.
Файл `ios/Flutter/TranslateLink.xcconfig` создаётся скриптом и выбирает
архив для соответствующего SDK, если он есть. Пересоберите приложение
и проверьте экспорт символов для каждой готовой сборки.

```bash
scripts/check-ios-translate-link.sh --simulator
scripts/check-ios-translate-link.sh --device
```

Модели поставляются отдельно. Запустите
`native/translate/convert-model.sh <from> <to>` в окружении Python с
`ctranslate2`, `transformers` и `torch`. Скрипт выводит размеры и
контрольные суммы SHA-256. Установите преобразованную языковую пару
через настройки или получите файл `.veiltranslate` в чате.

### Проверка

Быстрые Flutter-проверки:

```sh
(cd browser && flutter pub get --enforce-lockfile)
flutter analyze
# macOS: export TMPDIR=/private/tmp/
flutter test
```

На macOS полный Flutter-набор с только что собранными нативными библиотеками
запускается так:

```sh
export TMPDIR=/private/tmp/
scripts/build-native.sh
VEIL_FFI_DYLIB="${CARGO_TARGET_DIR:-$PWD/third_party/veil/target}/debug/libveilclient_ffi.dylib" \
XVEIL_HV_DYLIB="${CARGO_TARGET_DIR:-$PWD/third_party/hidden-volume/target}/debug/libhidden_volume_ffi.dylib" \
flutter test
```

Быстрые нативные проверки:

```sh
cargo test --manifest-path third_party/veil/Cargo.toml \
  -p veilclient-ffi --features node-embedded
cargo test --manifest-path third_party/hidden-volume/Cargo.toml --workspace
```

Если macOS не загружает нативные библиотеки, проверьте установленное приложение
командой `python3 scripts/check_macos_native_load.py /path/to/xveil.app`.
Пересоберите его с нужным профилем. При ошибке архитектуры в iOS пересоберите
библиотеку для устройства или симулятора.
Если Android не находит linker или target, проверьте `ANDROID_NDK_HOME`,
`cargo-ndk` и наличие всех четырёх Rust target.
