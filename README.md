# xVeil

**English** · [Русский](README-RU.md)

xVeil is a decentralized messenger built on the [Veil overlay network](https://github.com/veilnetwork/veil).
Exchange an invitation by QR code or link, accept the contact request, then
start a conversation, share files or make a call.

**[Download the latest release](https://github.com/veilnetwork/xVeil/releases/latest)** ·
[Installation](INSTALL.md#english) · [Build from source](BUILDING.md#english) ·
[Security notes](doc/SECURITY-NOTES.md)

Release packages are available for **Android, Windows and Linux**.
For **macOS and iOS**, follow the [macOS](BUILDING.md#macos) and [iOS](BUILDING.md#ios-device) build instructions.

[Documentation](doc/README-EN.md) · [Online guides](https://veilnetwork.github.io/xVeil/docs.en.html) ·
[Web preview for test identities](browser/README-EN.md) · [Updating the website](doc/WEBSITE-EN.md)

## Screenshots

| Chats | Conversation | Personal cloud |
|:---:|:---:|:---:|
| [![Chat list with unread counts](docs/screenshots/chats.png)](docs/screenshots/chats.png) | [![A one-to-one conversation with call controls](docs/screenshots/conversation.png)](docs/screenshots/conversation.png) | [![Personal folders and files with local copy status](docs/screenshots/cloud.png)](docs/screenshots/cloud.png) |

These screens use sample contacts and files. Select an image to view it at full size.

## What you can do

- **Chat and call.** Message a contact or group, make audio and video calls,
  share your screen and choose your input and output devices.
- **Run a community.** Create a Space, organize channels, assign roles,
  moderate posts and review appeals. Readers can comment and react in the feed.
- **Manage files and media.** Organize folders, notes and documents in your
  personal cloud. Share files through revocable links, browse video and music
  across devices and channels, and create playlists.
- **Use several identities.** Link devices, verify them and revoke access.
  New identities use encrypted storage by default. You can also choose a
  hidden volume or explicitly select unencrypted storage.
  Read [Storage modes](doc/STORAGE-MODES.md) before choosing how to back it up.

## Connecting and recovering

After you unlock an identity, xVeil starts a Veil node inside the app. In the
overlay settings you can choose how to find peers or add a peer manually.
Public discovery can expose your network address to the services you query.
A connected peer count shows that your node has sessions. Check the message
status in the conversation to confirm delivery.

Offline mail carries contact requests and acceptances. It does
not store your chat messages. Keep your recovery certificate and a
separate backup of your messages and files. See [Security notes](doc/SECURITY-NOTES.md)
for recovery limits and [Architecture](doc/ARCHITECTURE.md) for the network
and storage design.

[Keep chatting during a Veil outage](doc/CHAT-RECOVERY.md) covers fallback routes in the native development build.

## Develop

Clone both native dependencies, [Veil](third_party/veil) and
[hidden-volume](third_party/hidden-volume), with the app.

```sh
git -c url."https://github.com/".insteadOf=git@github.com: clone --recurse-submodules https://github.com/veilnetwork/xVeil.git
cd xVeil
```

With GitHub SSH access, an existing checkout can use `git submodule update --init --recursive`.
Follow [BUILDING.md](BUILDING.md#english) for platform prerequisites. For example,
on a Mac with the toolchain installed, build a debug app with these commands.

```sh
export TMPDIR=/private/tmp/
python3 prepare.py macos
flutter doctor -v
python3 builder.py macos --debug
```

Resolve the separate browser package before running the analyzer and tests.

```sh
(cd browser && flutter pub get)
flutter analyze
flutter test
```

See [Running two clients](doc/REAL-MODE.md) for separate desktop profiles
and [End-to-end tests](test/e2e/README.md) for multi-device scenarios.

### Release candidates for manual testing

The GitHub **Actions → release → Run workflow** form on `main` has a
`publish_candidate` option. Enable it, leave `run_checks` disabled, and
choose `all`, `android`, `windows` or `linux`. The workflow compiles and
verifies the selected packages without waiting for the full test suite, then
publishes `v<version>-rc.<run-id>` as a GitHub pre-release. Its notes identify
the exact xVeil revision and both pinned submodules. Its in-app version and
diagnostics include the RC run ID. The stable update channel stays unchanged. No seed deployment is part of this workflow.

Build provenance, native dependency checks, artifact privacy scanning and
asset verification remain enabled. A stable version tag still requires the
normal successful checks and complete release artifacts. Before dispatching,
ensure the pinned dependency revisions are published and available to CI.

## Layout

```
lib/
  api/         application API
  core/        value types (NodeId)
  crypto/      key handling
  debug/       diagnostic and UI driver tools
  domain/      Identity, Contact, Conversation, Message, groups, Spaces, cloud
  data/        ports + fakes: storage/ node/ transport/
  state/       Riverpod: providers, AppController, MessagingService
  features/    bootstrap · calls · chat · common · contacts · groups · help
               home · identity · lock · media · network · onboarding · preparing
               settings · spaces · splash · storage
  routing/     go_router + AppPhase gating
  headless/    the app without a UI, for tests and diagnostics
  desktop/     desktop-only entry points
  theme/       colour and typography
  l10n/        app_en.arb · app_ru.arb · app_es.arb
browser/       separate Web preview package
third_party/   veil + hidden-volume (git submodules)
doc/           architecture, security, operations and design notes
docs/          website assets and screenshots
```

## Community

- **News:** [@xVeilNet](https://t.me/xVeilNet) — releases and project updates.
- **Discussion:** [@chat_veilnet](https://t.me/chat_veilnet) — bug reports,
  questions, suggestions.

## Support the project

Donations in crypto:

- **Ethereum:** `0x5238294aFb8F4e36D7ea091827909E0311879B1A`
- **Bitcoin:** `bc1qam33yx29et9krqc8jnnu80qvds8jz32wrwr3ph`

## License

MIT OR Apache-2.0, at your option — see [LICENSE-MIT](LICENSE-MIT) and
[LICENSE-APACHE](LICENSE-APACHE). See the respective licenses for bundled libraries
and other third-party components.

### Translation contributors

To update Spanish strings, start with the existing translation. The scaffold
preserves translations from the output file.

```sh
mkdir -p artifacts/l10n-wip
cp lib/l10n/app_es.arb artifacts/l10n-wip/app_es.arb
python3 scripts/l10n_scaffold.py es --out artifacts/l10n-wip/app_es.arb --report
```

Complete the missing translations in the working copy. Copy it back to
`lib/l10n/app_es.arb`, then run `flutter test test/arb_translations_test.dart`.
