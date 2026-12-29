# Changelog

All notable changes to xVeil are documented here.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and
versioning follows [SemVer](https://semver.org/). The app is pre-1.0: minor
bumps may change behaviour a user notices.

## [Unreleased]

## [0.14.16] - 2026-12-29

### Changed

- Updated hidden-volume to 2.8.1. The storage format and the FFI interface
  are unchanged.
- Separated folder sync version checks, file transfers and conflict decisions
  so each can be reviewed independently.

### Fixed

- The local API stops serving attachments after a profile change or removal
  of the last live reference, including during a download. Files kept only
  for cloud trash recovery stay recoverable without granting download access.
- The browser profile worker closes a session only once and ignores delayed
  callbacks after shutdown.

## [0.14.15] - 2026-12-28

### Added

- Public search can find a listed community from its first verified
  announcement. Owners can opt in up to eight ordinary text channel names
  per community on this device. Search results point to the community.
  Channel messages stay with members. Subscribers and members can renew
  availability for the signed list until the owner descriptor expires
  (up to seven days). A signed withdrawal stops renewal once received.
- Community owners can appoint a successor and two trusted members.
  Both must approve and the successor must claim ownership. This can
  happen even while the owner is online. Public succession proofs include
  signer IDs and signed control references. All participants need updated
  clients. Without an appointment, members can start a private continuation
  linked to the original, with separate membership and history.

## [0.14.14] - 2026-12-27

### Added

- Desktop releases include xveil-start. It downloads developer-signed
  updates from official GitHub releases with optional peer delivery of
  verified archives. The Update button restarts after calls and transfers.

### Changed

- Discover Yggdrasil neighbours through voluntary Mainline DHT announcements
  without relying on a periodically signed directory. Personal pins and
  independent fallback neighbours remain available.
- Mobile GitHub release checks now require opt-in on fresh installs.

### Fixed

- Stop desktop update checks when locking or switching profiles, even
  after a rapid unlock. Turning off automatic downloads or peer discovery
  takes effect immediately for the session if saving preferences fails.
- Allow subsequent desktop updates after an interrupted installation.
- Restore clean iOS builds with external Cargo output and Xcode 27.
  SDK 27 builds require iOS 15 or newer.

## [0.14.13] - 2026-12-27

### Added

- Use the built-in Yggdrasil node on Android, Linux and Windows when
  Yggdrasil and direct connections are enabled. Choose automatic routing
  neighbours, your own pinned TCP addresses or a combination. System
  Yggdrasil remains available by explicit choice.
- Retry the last working neighbour, refresh pinned entries from GitHub
  and fall back to a signed directory over Mainline DHT when allowed.
  Three bundled addresses remain available if discovery fails. Public
  services see your IP when contacted. Choose **Only my neighbours**
  to disable external neighbour lookup.
- Show pending sync in group and channel settings even while connected.
  After an abrupt node restart, direct delivery can take over a minute
  to resume. Keep the original queued message to avoid duplicates.
- Look up recent addresses when starting or joining a group call for contacts
  who enabled both group updates and P2P address sharing over Nostr.
- Look up recent encrypted endpoint offers when placing a direct call
  with P2P and Nostr address sharing enabled. The first responding relay
  can supply an address while other requests are still pending.
- Exchange signed group attachment requests and availability notices over
  encrypted Nostr mail when both contacts enable groups. File transfers
  still require a separate connection.

- Start a cloud or group download as soon as the sole eligible source
  advertises the requested content. Keep the existing wait for multiple
  sources or when no matching reply arrives.
- Reuse admitted direct sessions for group call participants who are
  accepted contacts with P2P enabled. The room shows which participants
  have a direct media channel and periodically rechecks their routes.
- Sign automatic Yggdrasil announcements for each recipient and check
  current device delegation for hybrid identities. Older unsigned
  Yggdrasil hints require a fresh exchange after upgrading.
- Allow individual contacts to exchange short-lived encrypted P2P addresses
  over Nostr when both the chat setting and P2P policy allow it. Existing
  profiles keep address exchange off. Files travel over the direct link.
- Opt into encrypted group and community updates over Nostr separately
  for each contact. Existing Nostr settings keep this option off.
- Choose whether to list a new public community in search. Community
  settings show the choice recorded when it was created.
- [Native chat recovery](doc/CHAT-RECOVERY.md) with Veil 0.12.15. Reuse
  responsive Mainline DHT contacts after restart, exchange direct messages
  and receipts over Yggdrasil or Nostr, or join a temporary relay by invitation.
- Temporary relays can reuse a device-specific identity saved in the encrypted
  profile. One-time IDs remain the default. Stop the relay to switch modes
  or replace its saved identity. A stable ID can link sessions across IP addresses.

### Fixed

- Recheck identity data once when it becomes visible during device sync.
  If the file is still unreadable, stop without using an older copy.

- Use reliable receipts for address updates between linked devices so
  cloud sync can finish while both devices exchange their documents.
- Retry a pending attachment manifest over a newly available direct session
  when permitted. Leave connected streams alone.
- Queue up to twelve additional group snapshot chunks behind four active
  Nostr writes so a fifth chunk can follow without waiting for outbox retry.
- Resume an interrupted group attachment from another authorized holder
  without downloading the verified prefix again.
- Use a single audio and video call menu on Android, iOS and macOS.
  An open web conversation can answer a silent compatibility check.
- Show the offline notice even when the peer count stays at zero after startup.
- Resume interrupted cloud downloads from verified pieces when a linked
  device replies after a restart. Stop waiting on a stalled stream once
  the sole source advertises the file.
- Allow a temporary relay to finish starting its local control socket.
- Complete local device pairing after the node restarts, including when
  the old overlay connection is no longer available.

## [0.14.12] - 2026-12-20

### Added

- [Browser preview](https://veilnetwork.github.io/xVeil/app/) for **test identities only**. GitHub Pages shares browser storage access across projects on the same origin. Keep your everyday identity and recovery certificate off the preview.
- Create a test identity in the browser or pair a browser with a native device using a QR code. Search synchronized chat history, download attachments and manage personal cloud folders.
- Exchange comments, shared documents, calendar entries and tasks. Browser calls with supported native clients require consent.
- Select public Veil entry points with pinned node identities. Veil 0.12.13 supports signed announcements for direct WSS connections to public IPv4 addresses.

### Fixed

- Show messages sent in the same millisecond in the same order on linked devices and on the recipient’s device.
- Recheck device authorization before sending messages over existing sessions and reject unverified history updates after revocation.
- Explain unavailable browser routes and retry interrupted connections. Keep the last complete offline client available during updates.
- Reject older device documents after a newer verified grant and remember revocations across browser restarts.
- Improve delivery retries for messages and attachments and recovery after a failed identity startup in a multi-identity workspace.

## [0.14.11] - 2026-12-16

### Added

- Run xVeil in a browser: pair a web device with a native identity, exchange invitations, messages, attachments, reactions and shared notes, and hold audio, video and screen calls with consent.
- Discover signed WSS entry points across Nostr epochs and follow a rotated tunnel address by its node signer, so a changing address stays tied to one seed.

### Changed

- Raise the process descriptor ceiling before any node boots on every host, not only macOS, so more identities can be online at once.
- Update Veil to 0.12.11 for signed browser WSS seed advertisement and WebAssembly verification paths.

### Fixed

- Explain a refused descriptor allocation as a capacity limit instead of an opaque system error.
- Let a browser editor keep writing after its device delegation is renewed, without ever overriding a known revocation.

## [0.14.10] - 2026-12-16

### Added

- Browse chats, communities, posts, mentions and calls across unlocked identities. Share chat folders and choose a sender in shared discussions.
- View media and network connections across identities and open each identity’s cloud separately.
- Set incoming call preferences independently for each identity.

### Changed

- Simplify sign-in, device pairing, recovery and settings. Move screen capture controls to Privacy.
- Offer optional speech and translation downloads during setup and show a battery warning for extra proof of work.

### Fixed

- Register each online identity for incoming invitations and refresh the warning after registration.
- Increase the macOS file descriptor budget before node startup and fix the incoming call identity badge.
- Update Veil to 0.12.10 to limit discovery delays across Nostr relays.

## [0.14.8] - 2026-12-14

### Fixed

- Recover one-way conversations after a key rotation or a restart.
- Confirm a new encrypted session when device clocks disagree, both
  directly and through a relay. Update both devices for this recovery path.
- Update Veil to 0.12.9.

## [0.14.7] - 2026-12-14

### Fixed

- An existing device can publish its signed identity document and mailbox
  keys through one storage node after starting with an incorrect date.
  Each node checks its own placement independently.
- Keep live connections visible in network settings when the local clock
  suggests that a device credential has expired. Check the displayed date
  before renewing a credential that already appears expired at startup.
- Prevent a transport-only connection from inheriting identity permissions
  cached during a previous session.
- Update Veil to 0.12.8.

## [0.14.6] - 2026-12-14 (unpublished)

The locked filesystem fixture prevented packaging. The fixes shipped in 0.14.7.

## [0.14.5] - 2026-12-14

### Fixed

- Restore Android mailbox key publication after device certificate renewal.
  This fixes a case where an invitation reached the recipient but its
  confirmation stayed pending on the phone.
- Update Veil to 0.12.6 for Android file locking and safer update handling.

## [0.14.3] - 2026-12-13

### Fixed

- Reduce video freezes in group calls. When a participant loses a packet,
  xVeil can resend it to that participant and request a fresh keyframe sooner.
- Keep the group camera running through brief audio repairs when another
  participant's audio measurements are out of date.
- Reduce relay connection failures when starting a group call after a busy
  chat. Repair the affected media route without restarting healthy streams.
- Limit offline mailbox delivery to contact invitations and confirmations.

## [0.14.2] - 2026-12-13

The 0.14.0 and 0.14.1 builds stopped before publication. This release
includes their changes.

### Added

- Choose a network name and optional connection key for discovery.
  Devices using the same settings can find a stable meeting point even
  when their calendars disagree.
- Support issuing, renewing and verifying device certificates using
  signed time from two of three configured witnesses. This requires
  a build with trusted witness keys and reachable services. The release
  includes three public keys. Direct queries reveal the connecting IP
  address to the witnesses. Anonymous profiles skip these direct queries.
- Discover time service addresses through the public meeting points enabled
  for this profile. Verify the Veil node identity before querying the
  corresponding time key. Anonymous profiles, private rendezvous keys and
  custom networks skip this production lookup.
- Keep the last signed time sample across an app restart on the same
  system boot for up to ten minutes from the original measurement.
- Sign storage grants separately for each connected node using that
  node's signed time interval. A single connected node can store the
  identity document and its signed mailbox and relay keys.
- Set up a new identity with one authenticated time reply if the other
  configured sources are unavailable. A wrong date can still cause other
  devices to reject the certificate. Renewal, pairing and verification
  retain their stronger evidence requirements.

### Fixed

- Preserve the last confirmed mailbox key across restarts during a time
  service outage. Keep in-flight mail readable across the first rotation
  for the remaining overlap period.
- Use elapsed time for call ringing, media recovery, delivery retries
  and stalled file transfers. Keep local dates for display.
- Synchronize message edits, read positions, avatar changes and history
  across devices without treating a later wall clock as proof of freshness.
- Recover from lost local transport subscriptions and report delivery
  failures when the native message queue refuses an incoming message.

## [0.13.131] - 2026-12-07

### Added

- Trust this device for recovery-certificate renewal, and explicitly choose
  trust during recovery. Reissue a certificate for the same identity with a
  generated code, a user-selected password, or an explicitly unprotected
  bearer file. Old offline copies remain valid.
- Separate Video and Music libraries with local private imports, cloud and
  channel media, search, favorites, playback history, playlists, resumable
  queues, shuffle and repeat.
- Music metadata, artist/album/genre filters, compact player and opt-in
  background playback that still respects identity privacy.
- Video creator tools for signed channel publications, including cover,
  description, tags, scheduled publishing and optional SRT/VTT subtitles.
- Playback timeline, speed, volume, external subtitles and actual audio
  track selection on supported system backends. Windows uses Media Foundation;
  Linux can optionally use its installed GStreamer codecs and embedded tracks.

### Fixed

- Keep local data export available when the device certificate is expired
  or the network cannot start. Preserve trusted-device choice safely across
  recovery and restart.
- Keep mobile modal controls above system navigation and keyboard insets.
- Improve direct file transfer progress and throughput, including Windows
  loopback QUIC, bounded stream admission and independent transfer recovery.
- Recover interrupted storage, shared-document and attachment operations
  without blocking unrelated work or losing pending changes.

## [0.13.130] - 2026-12-06

### Fixed

- Keep notification permission and cleanup operations responsive when the
  operating system does not return a result.
- Cancel interrupted voice and video note recording safely; prevent a
  recording from being sent to a different conversation or post after navigation.
- Bound media opening, playback and seeking operations. Retire delayed
  player responses without changing a newer playback session.
- Coordinate voice messages, video notes and full-screen video so that a
  previous player releases its resources before the next one starts.
- Stop private recording and playback when the screen locks and prevent
  deferred playback from starting behind the lock screen.
- Close streamed attachment reads and media servers reliably on cancellation
  and identity changes, including reads still waiting for storage.

## [0.13.129] - 2026-12-06

### Fixed

- Explain identity admission failures and expired device certificates on
  unlock, with an explicit recovery-secret renewal flow. Distinguish a
  reachable network from a device whose identity cannot be admitted.
- Preserve existing identity keys and addresses when persisted identity
  material is missing or unreadable. Use the same verified receive address
  for invitations, calls and mailboxes.
- Validate identity material and file manifests during archive restoration.
  Verify large files in bounded encrypted staging, and safely reclaim
  abandoned staging without touching an active import.
- Keep requested background operation settings consistent even when the OS
  or preference store is slow. Report unavailable permission checks and
  prevent duplicate outstanding camera, microphone and notification prompts.

## [0.13.128] - 2026-12-05

### Fixed

- Recover stalled file routes and resume verified download pieces without
  discarding the final bytes of a relayed stream. Keep cancellation responsive
  and allow independent transfers to continue.
- Keep background work and Android node retention state accurate, including
  delivery and recovery after connectivity changes.
- Retry private media routes, mailbox registration and pending delivery when
  a previous route or shared request stalls.
- Coalesce repeated history, cloud and peer recovery work so unrelated
  operations remain responsive, and bound waits on storage and network I/O.
- Retire pending Linux network observations when the app closes, and retain
  the shared cloud shutdown result. Keep headless diagnostics independent of
  the Flutter runtime.

## [0.13.125] - 2026-12-04

### Fixed

- Recover network detection and message delivery after temporary startup
  failures and reconnects. Let retries for separate conversations and
  identities progress independently.
- Keep calls connected during Android camera, screen sharing and remote
  video recovery. Retry call signaling when the media control path fails.
- Keep the active identity usable while another profile opens, and stop
  background actions from crossing into a different identity after a switch.
- Verify attachments and recovery material in archives and saved exports.
  Restore large attachments and report files that could not be recovered.
- Preserve unsaved cloud notes and shared document drafts. Keep conflicting
  note versions available until a version is chosen.

## [0.13.124] - 2026-12-04

### Added

- Save data on metered Android connections by reducing background relay
  discovery once enough relays can receive messages. The setting can be
  turned off for the normal discovery behavior.

### Fixed

- Resume audio and video across direct and relayed call routes, and keep
  calls connected when camera capture or media setup needs to recover.
- Retry pending delivery and download work after reconnects and temporary
  storage failures. Confirm a file download after its final save succeeds.
- Preserve drafts, scheduled publications and newer local group history
  during interrupted writes and synchronization.
- Keep concurrent changes to the group list and restore groups whose local
  journals survived an older index failure.
- Update the native cryptography dependencies for RustSec advisory
  RUSTSEC-2026-0620.
- Let a running node add its first peer by link from Overlay network.

## [0.13.122] - 2026-11-28

### Fixed

- On Android, repair or disable an unreadable quick sign-in entry after
  confirming the container password. Recover an entry again if its
  replacement key is lost.
- Preserve working quick sign-in when a new fingerprint enrollment is
  cancelled. Explain when Android revokes the biometric key.
- Keep independently saved sign-in entries usable when the legacy
  settings file is damaged.

### Added

- Let Android users allow screen capture on protected screens in Privacy
  settings.

## [0.13.120] - 2026-11-27

### Changed

- Keep password, biometrics and pattern available on the unlock screens
  regardless of which quick unlock methods are configured. Select the pattern
  grid on the unlock screen.
- On Android, open the fingerprint prompt automatically when biometrics are
  configured for the lock screen. After cancelling, use the password or
  pattern, or request biometrics again.
- Explain how to check the saved biometric sign-in setting when quick unlock
  cannot open the app after a restart.

## [0.13.118] - 2026-11-27

### Fixed

- On Windows, explain the permissions on network control folders and let
  users start the node after accepting the risk for this session or remembering
  the decision. Recheck access on subsequent launches.
- Show the accepted folder and profile access warnings from the yellow icon
  on the password screen and in Settings.
- Include the required Visual C++ runtime libraries in diagnostic Windows ZIPs.

## [0.13.116] - 2026-11-27

### Fixed

- Ask before using shared permissions for storage, folder sync and exports.
  Show the affected path and access, and recheck permissions after consent.
  The command-line client also explains risky secret-file locations.
- Use a verified private Windows runtime fallback when ProgramData permits
  creating entries and an existing entry protects the directory from redirection.
- Keep existing files intact when exports race, downloads resume, or settings
  cannot be saved. Preserve approved read access when storage is repacked.
- Show the exact additional entries before erasing a managed identity or its
  profile. Refresh the review when entries or their access change.
- Explain system refusals for files, background operation, camera, microphone
  and notifications. Preserve partial-import results after a system read error.

## [0.13.112] - 2026-11-25

### Fixed

- Show whether a Windows startup recheck is running or has completed, and
  explain why each tested network control folder was refused.
- Allow selection of a private Windows runtime folder from the error screen.
  Validate its access and parent folders before creating the runtime.
- Include refusal codes per tested location in manual diagnostics.

## [0.13.111] - 2026-11-25

### Fixed

- On Windows, try a private per-user directory under ProgramData for network
  control files when Roaming and LocalAppData fail their permission checks.
- Provide a retry on the startup screen after a runtime-directory refusal.
- Record the outcome of each runtime location in diagnostic reports without
  including paths or account details.

## [0.13.110] - 2026-11-25

### Fixed

- Show affected profile ancestor folders together so one startup choice
  covers the permissions shown for each folder.
- Let the operating system close the window during startup and on error
  screens. Enable close-to-tray once the tray menu is ready.
- On Windows, try a verified local application-data folder when the default
  location for network control files fails its permission checks. If startup
  still stops, show the affected folder and available access details locally.

## [0.13.109] - 2026-11-24

### Changed

- Explain startup failures that a user or administrator can address,
  including denied access, an invalid profile path and an unreadable drive.
- Show the affected object, owner and available permission details when
  profile storage does not meet xVeil’s default access policy. Users can
  close xVeil, start once, remember their choice for the same object and
  permissions, or recheck the permissions after changing them.
- Remove the PowerShell repair script and its startup copy action.

This diagnostic release uses Veil 0.11.59.

## [0.13.108] - 2026-11-24

### Changed

- On Windows, explain when another account or group has permission to
  delete or rename the xVeil app-data folder. The startup warning shows
  the folder and the account or group locally. Users can close xVeil,
  start once, or remember their choice for that folder and its current
  permissions.
- Offer a PowerShell repair for an explicit delete grant. The script
  previews the change and asks before removing that right.

### Diagnostics

- Explain startup refusals involving a folder's owner or permissions.
  Exported reports include the cause and folder depth without paths or
  account names.

This release uses Veil 0.11.59.

## [0.13.107] - 2026-11-24

### Fixed

- Keep video moving during relayed Windows calls by reducing Windows audio
  capture interruptions and using current playout measurements for recovery.
- Preserve audio and camera frames through brief relay stalls and recheck
  direct calling after the relay route recovers.
- Keep messaging retry deadlines stable across changes to the system clock.

### Diagnostics

- Report specific startup refusal reasons when Windows cannot safely open
  profile settings. The earlier `filesystemUnsafe` report from Windows 10
  build 19045.2311 remains unresolved. Startup passed on build 19045.7850
  with an isolated profile, and the original profile state was unavailable.
- Record relative RTP packet arrival delay to help diagnose audio playback
  problems.

This release uses Veil 0.11.59.

## [0.13.106] - 2026-11-22

### Fixed

- Start on Windows 10 when an older profile settings file has the Windows
  Administrators group as its owner and its access permissions are safe.
- Create encrypted and unencrypted identities on Windows 10, including from
  an elevated process. Reopen the saved identity on restart.
- Recover ongoing calls after network changes. Stop waiting for an old route
  when the network has changed, and try restoring direct calling as soon as
  the retry pause expires.
- Retry pending calls promptly when the node reconnects. Keep live contact
  requests and confirmations retrying independently of offline delivery.
- Keep video adaptation responsive when an audio decoder resets or a
  receiver estimate becomes unavailable.

This release uses Veil 0.11.58.

## [0.13.105] - 2026-11-21

### Fixed

- Recover calls through relays after stalled connections. Free expired
  message fragments and combine parts of the same call signal across relays.
- Stop outgoing call preparation at the dialing deadline and give each
  reliable call signaling attempt a bounded wait.
- Improve Windows camera startup and clear the previous preview when the
  capture device changes. Include camera startup errors in diagnostics.
- Tell users when a container is busy with another xVeil instance. Preserve
  confirmed delivery status across shutdown and unlock.
- Keep profile settings available if two app instances start writing them
  while the profile directory's permissions are being tightened.
- Keep notification delivery responsive during settings reads and respect
  the current chat settings before showing queued alerts.

This release uses Veil 0.11.57. Relay video calls were tested in both
directions between Windows 11 and an Android ARM64 emulator.

## [0.13.104] - 2026-11-19

### Fixed

- Open Windows profile settings when the app's support folder was created
  with the Administrators group as its owner. Include a reason code in
  diagnostic reports if the profile settings still fail to open.
- Ask for Android notification permission when the app is ready. Keep queued
  message and chat-clear alerts in sync with the current settings.
- Preserve contact requests and pending messages after interrupted writes.
  A response to an older request no longer consumes its replacement.
- Resume an approved incoming chat clear after a storage interruption,
  including when several identities are open. Keep messages received later.
- Keep call previews current when switching cameras or restarting video.
  Large text fits within incoming-call, preview and unlock controls.
- Recover relay routes after mobile network changes using Veil 0.11.56.
  The relay can try another route when a send queue is full.

Audio can still pause during a mobile network change. The startup fix was
verified on Windows 11. The original Windows 10 report still needs verification.

## [0.13.103] - 2026-11-18

### Fixed

- On Android, pressing Back from the main screen now backgrounds the app
  without leaving its container locked by an earlier instance. This fixes
  a case where reopening the app rejected the correct password.
- Detect Android network changes even between networks of the same type.
  Retry call recovery when a usable connection returns after a partial outage.
- Apply verified device revocations to cached routes and recheck group and
  call recipients against current authorization before sending.
- Remove the embedded node's Unix application IPC socket reliably on shutdown
  with Veil 0.11.55.

Mobile network changes can still interrupt audio during an active call.

## [0.13.102] - 2026-11-17

### Added

- Choose independently encrypted storage (the new-identity default), optional
  hidden storage or explicitly unencrypted local storage. Existing hidden
  containers keep their protection. Visible identities own their data and can
  reclaim it without other identities' passwords.

### Changed

- Shorten the start-over explanation and distinguish passwords for encrypted
  or hidden identities from passwordless unencrypted storage.

### Fixed

- Preserve current contact consent across delayed request, retry, acceptance,
  cancellation and mirrored-history operations. Avoid sending obsolete request
  feedback after a contact decision or identity switch.
- Preserve current camera and screen-sharing intent across delayed starts,
  device changes and call teardown. A retired operation cannot take over the
  next capture or leave a failed source advertised as enabled.
- Keep group call-control network waits outside the incoming mutation queue,
  while retaining ordered sends and current authorization checks.
- Keep Windows incoming-call alerts ordered with global notification cleanup;
  bound window-state queries and cancel obsolete or uncertain posts.
- Provide a way back from a chat whose local identity is still loading or
  could not be read, including entry without a previous navigation page.
- Keep desktop ringing alerts from waiting indefinitely for optional caller
  metadata. Skip unused avatar reads, use a short-ID fallback for slow name
  lookups and release obsolete waits when the call or privacy policy changes.
- Complete crossed contact requests after one side accepts. Preserve the local
  outgoing request across an incoming request and restart, while keeping
  incoming-only peers and blocked or forgotten contacts behind consent gates.
- Recheck outgoing-request acceptance inside its storage write turn. A peer's
  delayed response can no longer undo a concurrent local block; already accepted
  requests still receive their acknowledgment without another decision write.
- Keep local camera preview updating when reading an incoming video frame fails.
  Retain independent preview-error counters in opt-in desktop diagnostics.
- Show desktop incoming-call notifications through one owner. On Windows,
  check window visibility and focus without opening or activating the window;
  retire old alerts through the same ordered notification queue.
- Retry a refused incoming-call desktop notification up to three times while
  the same call still rings in the background. Stop retries when its call,
  identity, visibility or notification policy changes.
- Keep an accepted or blocked contact from reverting to a pending request
  when an older send action completes. Text for an already accepted contact
  follows ordinary message delivery instead of restarting the handshake.
- Preserve acceptance and blocking when an incoming request or reconnect
  finishes after a newer decision. Keep unprocessed requests available to
  their carrier when the messaging service closes during admission.

### Release preparation

- Require source-current media producer records and verify the actual packaged
  library bytes. Select the fresh seven-target engine-2026.11.17.1 set.
- Build and load the SDK/storage test libraries before the full CI suite,
  rather than running native tests against absent libraries.
- The three-mode default requires native hidden-volume assets rebuilt from the
  current API. Published 2.7.2 binaries must not be reused with these bindings;
  use matching hidden-volume 2.8.0 and Veil 0.11.53 native libraries.

## [0.13.101] - 2026-11-13

### Fixed

- Keep endpoint binds from blocking the Dart event loop while local IPC is
  pending. Preserve native errors, callback ownership and app-handle cleanup,
  including a bind completing after its parent client closes.

### Dependencies

- Use Veil 0.11.52. Keep hidden-volume 2.7.2 and the verified
  `engine-2026.11.12.2` media engines; container and wire formats are unchanged.

### Known limits

- The ongoing-call network-handover interruption remains under investigation.
  Moving binds off the UI isolate does not establish its cause or prove that
  mobile audio recovery has improved. Other limits from 0.13.100 remain.

## [0.13.100] - 2026-11-13

### Fixed

- Keep a slow network notification for one online identity from delaying other
  identities' later handovers. Share OS observations while preserving independent
  bounded retries and safe retirement of each node's admitted notification.

### Dependencies

- Keep Veil 0.11.51, hidden-volume 2.7.2 and the verified
  `engine-2026.11.12.2` media engines.

### Known limits

- The original ongoing-call network-handover interruption remains under
  investigation. This fix removes a confirmed delay between independent online
  identities; it does not establish the cause of the single-identity report.
- Other qualification limits from 0.13.99 remain unchanged.

## [0.13.99] - 2026-11-12

### Fixed

- Join public communities by link without manual approval. Retain the signed
  membership checks and retry interrupted joins; accept fragmented initial
  snapshots only from the exact pending join authority.
- Query public-community discovery through the active transport device rather
  than the logical identity. Keep device-signed carriers bound to authorized
  identity attestations and count independent identities for discovery quorum.
- Preserve master-to-child references before atomically publishing compacted
  storage. Keep the source intact when preparation is interrupted or aborted.
- Recover delivery status after local persistence failures, including ACKs that
  arrive during writes. Refresh the chat after reading back the saved status.
- Persist device-group credentials, recovery certificates and the active group
  pointer atomically. Retry linking and revocation from durable device state.
- Preserve camera ownership and preview state across asynchronous switches.
  Negotiate supported Windows formats, reflect capture failures/stops honestly,
  and retain Apple camera state until deferred startup/teardown has completed.
- Preserve camera access in exported Windows bundles while keeping private
  configuration and container permissions restricted.

### Dependencies

- Use Veil 0.11.51, hidden-volume 2.7.2 and freshly rebuilt media engines
  from `engine-2026.11.12.2`.
  The storage format is unchanged.

### Known limits

- Audio interruptions during ongoing-call network handover remain under
  investigation. Carrier allowlists can independently prevent node reachability.
- The original Windows 10 camera report and camera-switch mirroring need
  qualification on the affected devices. Windows 11 controls do not close them.
- The reported compaction failure affecting both passwords has not been
  reproduced. The confirmed interrupted master-reference defect is fixed;
  power-loss safety and the full multi-device matrix are not fully qualified.
- Large-history latency remains in the backlog. Own-device synchronization
  requires an online source and does not use relay mailboxes.
- Public discovery from previously unknown sovereign publishers and Android
  cross-device public joining have not been fully qualified end to end.
  Existing unrecoverable legacy group-transfer fragments are unchanged.

## [0.13.98] - 2026-11-12

### Fixed

- Prepare the required native filesystem fixture in both source and release
  checks, so tagged builds run the same folder tests before packaging.
- Preserve compaction ownership through cancellation, route changes, identity
  switching and teardown. Keep typed passwords, retained rosters and recovery
  copies available after interrupted repair instead of applying late work to a
  different session.
- Restore system microphone capture when a saved input is unavailable; retain
  the previous working camera or audio device after rejected switches. Improve
  avatar refresh and complete authorized avatar exchange after contact approval.
- Keep onboarding, unlock, identity edits and API mutations within their
  original container session. Bound imports and preserve folder publication
  conflicts, saved copies and recovery across interruption.
- Reject native macOS artifacts that cannot actually load, even if signing and
  privacy checks pass. Build release packages in neutral workspaces and check
  embedded source paths and native-library provenance before publication.
- Keep Windows ARM64 assembly builds compatible with the same path-hiding flags
  used by C/C++ compilation, without dropping path remapping.
- Omit source paths retained by OpenMP debug metadata in Android speech
  dependencies while retaining OpenMP parallel execution.
- Skip repeated ordering lookups when an own-device mirror already matches the
  stored effective position. Keep fresh checks for delivery changes and actual
  ordering corrections.
- Bound concurrent history-frame handlers to four so a slow fresh device-roster
  read does not park every queued frame. Preserve admission budgets and serialized
  page publication/checkpoints.
- Keep device-admission cache checks on the wall clock so read volume cannot
  expire their leases early or move later signed-message timestamps forward.
  Refresh a cache whose recorded wall time is in the future after clock rollback.
- Avoid repeating a fresh message lookup just to check an existing mirror's
  delivery status. Keep the later fresh read for ordering adoption.

### Added and changed

- Add optional QR-paired server management scripts without requiring SSH or
  adding the installer to the main node executable.
- Shorten long setup/settings explanations, keep details behind expandable
  sections, and emphasize saving the one-time recovery code.
- Use Veil 0.11.50, hidden-volume 2.7.1 and verified media engines from
  `engine-2026.11.12`.

### Known limits

- Remaining history latency is in the backlog. The extended multi-device matrix
  is not fully qualified; own-device synchronization still requires an online
  source and does not use relay mailboxes.
- The reported Windows 10 outgoing audio/video and avatar behavior still needs
  reproduction on that OS. Windows 11 checks do not close that report.
- Ongoing-call network handover remains under investigation. A carrier website
  allowlist may prevent reaching overlay nodes independently of the application.
- Historical call/file reports deferred until recurrence are not claimed fixed;
  old incomplete group transfers can remain unrecoverable. Update devices
  together; mixed-version compatibility is not a release requirement.

## [0.13.96] - 2026-11-10

### Fixed

- Add a clear Windows "System output" choice for calls, retain a working output
  when a switch fails, and show a selection only after the engine accepts it.
  Choosing System output clears a previous saved output override. If an old
  saved device plays to the wrong endpoint, select this choice in the call's
  device picker.
- Ship a rebuilt media engine that destroys Windows audio devices on their COM
  owner thread. Ending calls no longer corrupts the caller's COM apartment and
  breaks later notification cancellation during application locking.
- Configure biometric startup entry independently of an existing screen-lock
  pattern. The biometric button is available without drawing that pattern;
  confirmed pattern enrollment and password fallback remain supported.
- Reduce repeated history reads, projections and writes during large own-device
  catch-up. Keep delivered status, ordering, erasure and durable progress intact
  across retry, identity close and crashes.
- Bound certificate/image imports and file-picker memory fallbacks. Cancel the
  Android incoming-call screen when its foreground-service start fails, instead
  of leaving a stale call screen. Restore a readable identity label in devices.

### Changed

- Shorten identity-creation backup instructions, emphasize the required backup,
  and keep the certificate text/copy controls inside an expandable section.
- Use Veil 0.11.49; hidden-volume remains at 2.7.0. Large-history qualification
  includes 100,000-message convergence and interrupted recovery on native
  storage. These checks do not complete the entire multi-device matrix or
  establish universal catch-up timing on mobile networks.

## [0.13.95] — 2026-11-09

### Fixed

- Notify the node when the active network changes, reconnect stale sessions and
  retry call signaling promptly. A call started after leaving Wi-Fi recovered
  in physical checks; interruption of an ongoing call remains under review.
- Reduce multi-device catch-up work through batched writes, indexed history
  lookups and durable handling of receipts arriving before their messages.
  Preserve delivery state, edits, reactions and ordering across retry and close.
- Keep admitted incoming reactions during shutdown and allow ordinary ordering
  metadata to complete during deletion without restoring deleted content.
- Recheck certificate lookups against current device revocations, keep edit
  delivery durable after a local synchronization failure and bound discovery
  admission. Preserve contact approval and anti-spam checks.
- Correct Android quick-entry key storage and use one biometric prompt when
  reopening a container, including after an application restart.
- Show a dedicated incoming-call screen with caller details, avatar and clear
  answer/decline controls. Improve locked-screen call setup and permission errors.
- Export received files through the system document picker, distinguish refusal
  and cancellation from success, and explain where saved files go.
- Separate sharing and adding a contact into tabs and collapse the contact link.
  Add a Debian node setup guide with nginx deployment boundaries explained.
- Enable echo cancellation and noise suppression by default with user controls,
  improve audio jitter handling and report unavailable audio devices honestly.
  Digital-path checks do not establish the cause of every speech-quality report.
- Keep diagnostic exports anonymous and make artifact privacy checks fail before
  publication without printing the detected private strings in CI logs.

### Dependencies and limitations

- Use Veil 0.11.48, hidden-volume 2.7.0 and media engines from
  `engine-2026.11.09`. Verify all seven source digests and binary checksums;
  the artifact privacy gate covers engine publication as well as application
  and dependency releases.
- Large-history recovery and the extended multi-device matrix remain unfinished.
  In one physical series, 2,000 messages converged in approximately 46–51 seconds;
  this is a scenario result, not a general performance guarantee.
- Ongoing-call network handover and cold connections on some mobile paths remain
  under investigation. Carrier website allowlists can prevent network access
  independently of the application.
- Historical call/file/Windows reports deferred until recurrence are not claimed
  fixed. Existing incomplete group transfers from old senders may be unrecoverable.
- Update all devices together; compatibility with earlier versions is not a
  release qualification requirement for this release.

## [0.13.94] — 2026-10-31

### Fixed

- Await durable publication of message edits to the device log before returning
  success or acknowledging an incoming edit. Closing immediately after editing
  can no longer interrupt that publication after the API reported completion.
- Keep a pending deletion's durable synchronization obligation when its device
  publisher is replaced during storage work; retry under the current binding
  instead of invoking the closed owner.
- Recheck asynchronous device-family certificate results against current
  revocations. Propagate verified device revocations on newly accepted sessions
  and preserve their durable authorization evidence under cache pressure.
- Keep file operations within their original identity session, including close
  and erase. Preserve download intents across temporary destination failures
  and prevent cancelled resume work from restoring an obsolete destination.
- Reduce multi-device catch-up work by caching verified rows correctly,
  batching journal metadata reads and avoiding repeated history hashing.
  Keep snapshot fragments moving past slow ordinary ingress work and isolate
  retries to different peers. Slow large-backlog recovery remains under review.
- Coordinate Android microphone/camera permission requests and keep incoming
  audio active while awaiting microphone permission. Enable the foreground
  service when granting background operation instead of only requesting the
  system exemption.
- Start nodes under long Android adopted-storage paths using authenticated
  loopback IPC when a pathname Unix socket would exceed the platform limit.
- Require prebuilt media engines to match the native source digest as well as
  their binary checksum and exported ABI. Rebuild engines when native audio
  implementation changes even if its symbol names are unchanged.
- Save anonymous diagnostic reports through the document-export writer and
  report success only after writing and completing the document. Cover desktop
  path-only save pickers, cancellation and write failures.
- Bound and peer-scope delivery receipt caches, including mailbox suppression.
  Retire retry state for terminal/deleted messages and stop retrying a message
  in the pass that marks it failed.
- Complete the Spanish background-setup error translation and repair the
  default test gate for native file-lifecycle qualification.

- Retry authenticated content reoffers while awaiting their receipt, using a
  bounded budget and the same frame ID. Avoid a full timeout when a restart
  drops the first request/proof or its ACK; stop on cancellation or blocking.
- Link an independently configured device by its physical key without trying
  to merge its previous identity document into the source identity. Preserve
  source confirmation and verification of the approved family document. Save
  admission before restarting into that identity instead of reloading it into
  a node still running the previous identity.
- Accept a copied current device-pairing QR code in the setup field, expose
  that field outside legacy linking and add a short-lived copy action beside
  the source QR. Keep the same LAN-only exchange and source approval.
- Keep QR device pairing usable across multiple local interfaces: try bounded
  authenticated exchanges concurrently, cancel losing connections, retain
  listeners when an adapter disappears and advertise only bound addresses.
- Update Veil's local pointer to recover message and call signaling after a
  restored session loses proof of its sender's previous rotating key. Validate
  recovery and a subsequent restart on retained macOS/Android profiles.
- Include bounded video controller state in anonymous diagnostic AOT reports
  while keeping detailed stand history disabled in product builds.

### Dependencies and qualification

- Use Veil 0.11.47, unchanged hidden-volume 2.6.4 and media engines from
  `engine-2026.10.31.2`. Verify the binary checksum, native source digest and
  exports; canonicalize source ordering across Windows, Linux and macOS.
- Refresh Veil compression bindings for RUSTSEC-2026-0418/0410 without adding
  audit exceptions. The reported environments differ from the shipped native
  runtime; see the Veil release notes for their conditions.
- Four isolated process scenarios verified device revocation with online,
  offline and warm-cache recipients. Separate crash/reconnect and four-process
  partition scenarios converged in the revision-scoped validation record.
- Slow large-backlog catch-up remains a known issue: the last physical series
  recovered 100/100 messages in 106 seconds with matching IDs/order and no
  duplicates. Full multi-device and long-offline qualification is incomplete.
- Historical call termination, file-stall, Windows and speech-volume reports
  remain deferred until recurrence; this release does not claim their causes
  have been established. Anonymous diagnostics are available for follow-up.

## [0.13.93] — 2026-10-26

### Fixed

- Preserve signed causal references in Public Space authority changes and apply
  verified changes before evaluating the current holder quorum.
- Resolve bounded independent holder samples beyond the former five-result
  limit. Reserve the signed carrier overhead inside the discovery payload cap.
- Pace healthy video recovery probes using validated RTT, bounded to 950–3000
  ms, with conservative timing when RTT is unknown. Retain causal decoder ACKs,
  audio safeguards and congestion drain; bound cruise FPS growth to 25%.

### Dependencies and validation

- Use Veil 0.11.46 and hidden-volume 2.6.4.
- Public Space discovery passed its isolated native three-node gate. The video
  model passed focused regressions, but a physical recovery speedup and cellular
  call quality are not qualified by this cycle: the candidate physical attempt
  stopped before incoming ringing and never started media.

## [0.13.92] — 2026-10-26

Includes the work prepared for 0.13.89–0.13.91; those tags did not produce a
published release.

### Added

- Profile avatars, public nickname headers with the node ID beneath, and
  optional device-local pattern or biometric quick unlock, including container
  opening after restart. Keep password-based unlock available.
- Node deployment documentation and clearer recovery-certificate file export
  through the platform's system document picker.

### Fixed

- Build Windows Hello on current MSVC with its explicit legacy-coroutine
  compatibility option. Keep the dependency's coroutine implementation and
  authentication API intact; scope the adjustment to its plugin target until
  upstream migrates away from `/await` and ordinary coroutine returns.
- Preserve MSVC switches when Git Bash invokes the Windows Whisper linker and
  export checker, so `/nologo` and `/exports` are not rewritten as file paths.
- Install and document the Linux secure-storage plugin's `libsecret` runtime
  dependency, including the Alpine/musl startup verification and launcher.
- Carry the Tokio 1.53.3 security update in both native Rust dependencies and
  the k256/crypto-bigint/ctutils constant-time fixes in Veil.
- Recover offline linked-device history beyond compacted journal entries;
  converge concurrent edits, reactions, message ordering and local deletions.
  Persist mutation retries and deletion scrubs across interrupted commits.
- Revalidate revoked-device authorization for messages, content and calls;
  checkpoint peer revocation state inside the encrypted identity container.
- Restore resumable file transfers after source restarts by reestablishing
  authenticated requester proof before retrying streams. Retain resume intents
  beyond the general settings limit and preserve bounded application credits.
- Route anonymous calls to authorized sibling devices, isolate fallback
  ownership per call, and retain independent incoming routes while constructing
  outgoing routes. Remove runtime publication/mailbox-pause experiments.
- Keep the active audio route when enabling video, recover video across Opus
  packet-duration changes, and pace cautious startup probes with causal remote
  decoder acknowledgements. Permit bounded probes on a measured healthy route
  with a high stable RTT baseline; retain loss, buffer and freshness vetoes.
- Load Android background-service preferences before node startup and serialize
  notification updates while rejecting callbacks from retired sessions.

### Changed

- Repair malformed native group statistics caused by binary peer keys; include
  only numeric time-stretch counters in anonymous diagnostics.
- Reopen Android AAudio capture/playout after speaker or headset route
  disconnects, avoiding silent streams and a subsequent false path recovery.
  Propagate failed initial device starts; preserve native ABI and relay policy.
- Bound reliable content responses to a negotiated 256 KiB application-read
  window to prevent receive-queue overflow with a slow sink. Retain hash checks,
  resumable ranges and compatibility with older senders and receivers.
- Preserve the audio decoder's adaptive local reserve during RTP-age catch-up;
  retain the independent hard buffer budget and route/relay policies.
- Stop counting intentionally paused video as a growing decoder queue. Recovered
  audio can retry the sparse floor; larger probes still need new decoder ACKs.
- Probe video bitrate and frame rate using fresh remote decoder progress,
  accelerating startup without treating static scenes as link capacity.
- Derive growing video backlog from decoder RTP progress instead of WebRTC's
  adaptive playout target; retain the drain interval after acknowledged cuts.
- Resume bounded source trials after three fully measured healthy observations
  following cold startup or short soft impairment. Actual audio loss, buffer
  pressure and interruptions keep their stricter recovery requirements.
- Preserve paid source allowance across growth-hold boundaries and keep ready
  relay source paths available while preferred paths warm up.
- Avoid repeated video cuts for rejected retransmissions or an individual
  first-hop warning while authenticated consumer health remains fresh.
- Retain conservative overload protection for callers without consumer health
  feedback, and exclude synthetic video/bitrate test inputs from production.

### Diagnostics

- Extend the existing `-debug` builds with an explicit allow-listed JSON report
  instead of raw developer traces; add matching signed diagnostic Android APKs.
- Export startup stages, native send error codes, message ACK/retry counters,
  call transitions, numeric media stats, download retries and foreground-service
  outcomes. Include dependency versions and remove free-text OS descriptions.
- Include numeric frame counters, video pause/packetization holds, audio receive
  age and local catch-up/discard counts to distinguish frozen video from stale FPS.
- Offer clipboard and user-chosen file export in Settings and on onboarding.
  Reports omit exception text, peer identifiers/addresses, keys, message content,
  device labels and paths; instrumentation is off in normal releases. The journal
  is memory-only and must be exported before closing or restarting the app.

### Dependencies and verification

- Veil 0.11.45, hidden-volume 2.6.4 and rebuilt native call engines.
- P2P and relay camera tests reached sustained 29–30 FPS; decoder-backed
  startup reached >=25 FPS in complete windows within 13–19 seconds on the
  retained stand. Resolution can recover more slowly after audio catch-up.
- Network-dependent stand measurements are not universal latency or acoustic
  quality guarantees. Relay media classification and priority remain disabled;
  no call/own-device mailbox fallback or container-format change is added.
- The pre-existing native public Space discovery test still can return an
  older authority generation or miss holder quorum after an ownership transfer.
  This limitation predates 0.13.88; the video changes do not establish its fix.
- Remaining call-quality failures are documented, including a physical cellular
  Poco-to-Mac P2P run in which each receiver decoded only three video frames in
  60 seconds and audio interruption counters increased. Other relay/anonymous
  runs also retained stalls; these changes do not establish a universal video
  startup improvement, live speech intelligibility or headphone loudness fix.
- Multi-device regression repeats cover specific topologies and operations;
  they do not certify the entire 63-scenario matrix or immediate revocation
  across disconnected partitions. Own-device history needs an available source;
  no own-device mailbox copy is added.

## [0.13.88] — 2026-10-21

### Fixed

- Update TLS certificate verification and root certificates for the October
  rustls-webpki/webpki-roots security advisories.
- Elect one answering endpoint when two devices of the same identity accept a
  call together; stop the other endpoint without sharing the media key.
- Restore initial linked-device history despite concurrent adoption, delayed
  settings reads and early manifest-omitting deltas. Current identity documents
  override sessions left open under a device's temporary identity.
- Deliver messages and calls to online siblings when other devices are offline;
  create groups before linking a second device and transfer their history later.
- Authenticate durable call offers and make bootstrap retries idempotent.
- Improve video startup and recovery from measured audio pressure, retain earned
  quality through brief spikes and align cadence with actual frame funding.
- Improve audio playout recovery and Android capture/voice-stream handling;
  retain independent opaque transport sources without relay media priority.
- Reject malformed imported profile fields, bind local pairing only to explicit
  advertised interfaces and verify Linux VPN helper requests before elevation.
- Keep stand video decision histories out of production builds and strengthen
  workflow pin and dispatch-input handling.

### Dependencies

- Veil 0.11.43 and hidden-volume 2.6.3; refreshed native call engines.
- No call or own-device mailbox fallback is added; container format stays compatible.

### Verification and limitations

- The five multi-device defects from the October 21 audit passed targeted
  repeats, including independent-process revoke and simultaneous-answer tests.
  See `doc/validation/report28-2026-10-21/README.md` for the report28 decisions.
- These repeats do not certify every topology or all 63 multi-device scenarios.
  A verifier disconnected from identity updates can retain the old device list
  until it receives a newer signed document.
- Automated native-media checks do not establish headphone loudness or live
  speech intelligibility on every device; strict latency guarantees under all
  network/combined-load conditions are not claimed.

## [0.13.87] — 2026-10-17

### Fixed

- Persist outgoing contact requests before delivery and retry them after an
  application restart, including requests without a greeting. Acceptance and
  cancellation retire the pending request; manual resend preserves its wire ID
  and refreshes mailbox deposit IDs.
- Restore nickname ownership for existing standalone Ed25519 profiles after
  deferred native startup, retaining the original key and address.
- Resolve cold identity delegation before admitting live call routes. Keep
  private media paths alive on their datagram carrier and avoid replacing a
  healthy channel with an already closed prepared channel.
- Keep decoded-audio loss identities stable across engine recreation and
  avoid counting the same recovery event through RTCP and health feedback.
- Require distinct fresh receiver reports before increasing video quality.
  Rebuilt engines begin with fresh feedback state. Group audio retains a
  24-kbit payload floor and recovers its packet rate only with measured
  transport headroom.
- Pace complete authored video work after SDK frame assembly. Idle camera and
  screen channels can be prepared again without replacing active audio.

### Diagnostics

- Add bounded local group RTCP, video repair, keyframe and source-scheduling
  measurements. Relays continue forwarding opaque traffic without media
  classification or media priority.

### Known limitations

- Intermittent audio delay under simultaneous group video and file transfer
  remains under investigation. Retained full tests include both a 180-ms pass
  and a 220-ms failure against the unchanged strict 200-ms audio gate.
- Group video repairs still reach participants that did not request them.
- The pre-existing native public Space discovery test can return an older
  authority generation or fail to reach a new holder quorum after ownership
  transfer. The call/contact changes do not establish a fix for this issue.
- Full reproduction of the reported Windows/Android contact-acceptance
  failure and live speech intelligibility checks remain outstanding.
- Contact requests left pending before this update need one manual resend to
  acquire durable retry state.

Native dependencies: Veil 0.11.42, hidden-volume 2.6.1, with call engines
rebuilt from matching Veil sources for this release.

## [0.13.86] — 2026-10-16

### Fixed

- Bounded audio-buffer oscillations and measurements already draining from a
  recent peak no longer trigger video degradation as sustained growth. Genuine
  continued growth, the buffer ceiling and fresh audio loss retain protection.
- Group calls discard stale decoded audio after delayed rendering. Fresh
  recovery events reduce competing video once; cached counters cannot repeat
  the reduction, and engine restarts establish a new baseline.

### Diagnostics

- Add a native three-party mixed-audio timing fixture and tests that detect
  whole-period stale audio rather than reporting a misleading short delay.
  Three-party SDK delivery qualification remains under investigation.

### Known issue

- Sustained audio-buffer growth and catch-up can still pause video under load.
  The broader call-quality investigation is continuing.

Native dependencies: veil 0.11.41, hidden-volume 2.6.1, and freshly rebuilt call
engines from the matching Veil sources in `engine-2026.10.16`.

## [0.13.85] — 2026-10-15

### Changed

- Calls use separate endpoint transport resources for audio, video, screen
  sharing and feedback. Audio measurements constrain competing video, file
  transfer and background publication work without disclosing media roles or
  adding media priority at relays.
- Video quality decreases on fresh media loss or sustained audio-buffer growth,
  and recovers gradually with fresh receiver measurements. The one-frame-per-
  second trial must itself show audio pressure before video is paused.
- Mailbox storage is restricted to contact requests and their acceptance;
  call signaling and media use live routes.

### Fixed

- Contact requests retain their pending state while delivery catches up, use
  fresh mailbox keys on retry, and route identity-addressed call signaling to
  the correct device.
- Front-camera preview mirrors camera pixels without reversing its labels.
- Capture and rendering work no longer share audio processing queues. Adaptive
  audio and bounded decoded catch-up are included in freshly rebuilt native
  call engines rather than relying on the previous published binaries.
- Video bursts are retried within their original transport lifetime when an
  independent sender briefly lacks capacity, instead of dropping the burst's
  tail immediately.
- Durable live retries to long-silent devices retain their probe backoff even
  when those frames are ineligible for mailbox storage; a returning device
  immediately receives its queued frames.
- Android screen-capture acknowledgements no longer emit development logs in
  release builds.
- Veil includes the current rustls and Quinn security fixes while preserving
  local datagram deadlines and endpoint traffic separation.

### Diagnostics

- The explicitly enabled, authenticated development API can capture bounded
  native encode, RTP and playout timing into a private file before a call.
  This API remains absent from release builds and records no audio samples.
- Media contention fixtures retain complete file hashes and immutable timing
  evidence rather than accepting arrivals after the measurement ends.

### Known issue

- Intermittent late audio bursts can still trigger catch-up and sharply lower
  video quality. Their remaining source is under investigation; this release
  does not claim the call-quality investigation is complete.

Native dependencies: veil 0.11.40, hidden-volume 2.6.1, and call engines rebuilt
from the matching Veil sources in `engine-2026.10.15`.

## [0.13.84] — 2026-10-02

### Added

- Translation languages can be downloaded from published xVeil GitHub release
  assets. The download is checked against the release size and SHA-256 before
  installation. Russian–English and English–Russian models are available;
  their sources and licenses are linked from the model list.
- Installed translation models can be shared from a phone through the system
  share sheet or exported to a file on desktop. Model discovery now explains
  what contacts are asked and that files are sent separately.

### Fixed

- Linked devices receive an existing claimed nickname and the previously
  chosen language, reactions and message-signing settings after pairing.
- The device list refreshes last-seen times while it stays open.
- Choosing a top folder panel now shows it even when the chat list is empty.
- Cloud file and note menus explain that selecting an item enables automatic
  download to this device only when the storage mode is “Selected”; clearing
  the selection leaves already downloaded content in place.

The native dependencies remain veil 0.11.39 and hidden-volume 2.6.1.

## [0.13.83] — 2026-10-02

### Fixed

- The UDP listener-port test waits for its socket to close before checking that
  the port can be reused. This removes a timing failure seen in branch CI.

The native dependencies remain veil 0.11.39 and hidden-volume 2.6.1.

## [0.13.82] — 2026-10-02

### Fixed

- Device linking waits until the phone has restarted under the joined identity
  before the computer sends its group snapshot. A failed restart is reported
  instead of leaving the computer waiting indefinitely.
- The device list no longer presents the identity's routing address as an
  additional physical device. Its connection status now says when this device
  has no recorded contact with a sibling.
- The connected-node list refreshes when the live session count changes. A
  stalled peer query times out and the list retries without discarding the
  last good result.

### Added

- About shows the xVeil version and the veil and hidden-volume source versions
  used for the build.

The native dependencies remain veil 0.11.39 and hidden-volume 2.6.1.

## [0.13.81] — 2026-10-01

### Added

- Link a phone to an existing identity by scanning one QR code on the computer.
  The phone sends its invitation over a temporary encrypted direct connection
  on the local network. The computer shows a comparison code and requires the
  recovery credential before approving the phone.
- If the direct connection does not respond, the phone stops trying after 20
  seconds and explains that the devices may be on different networks. The
  earlier manual linking method remains available for older app versions.

### Changed

- Account settings explain the recovery certificate backup, onion routing
  status, and optional background identity proof of work more clearly.

The native dependencies remain veil 0.11.39 and hidden-volume 2.6.1.

## [0.13.80] — 2026-09-30

### Fixed

- When a call rings on several devices, answering on a second device now
  reaches the caller without a pre-existing direct session. The other device
  stops ringing, and sealed media reaches both sides.
- An edit on one device and a local deletion of the same message on another
  now converge after reconnect and restart: the signed device journal applies
  the deletion to both visible histories.
- A file sent from one device now downloads automatically to another device of
  the same identity, including after that device reconnects while the sender
  remains online.

An offline device still needs an available source to recover messages and
files. This release does not add relay mailbox copies for sibling devices.
The native dependencies remain veil 0.11.39 and hidden-volume 2.6.1.

## [0.13.79] — 2026-09-30

### Changed

- Group row deltas now send the manifest ID and hash. A receiver that already
  holds the same manifest restores it locally; membership changes still send
  the full manifest.
- Receiving group rows without a full manifest requires xVeil 0.13.78 or newer
  on the receiving device.

## [0.13.78] — 2026-09-30

The v0.13.77 build passed its checks but was not published because of a release
infrastructure error. This version includes the same application changes.

*Messages and files converge more reliably across an identity's devices.*

### Added

- My devices compare message deletions, including older history, and remove a
  copy only after an authenticated sibling confirms that exact message was
  erased.
- Messages received while a contact is blocked stay hidden and acknowledged.
  After unblocking, the chat offers to show or discard them; clearing the chat
  also clears its older held messages.
- A device announces when it reconnects, so its siblings promptly send queued
  work. Sticker packs and their images now travel between my devices.
- Group receivers can restore an omitted manifest from a matching local copy.
  Senders still include the manifest in this release for compatibility with
  older builds; omission is reserved for a later release.

### Fixed

- Boot group sync uses compact state vectors instead of repeatedly sending
  whole group snapshots. A linked device can pull content and sync directly
  from its master, and a recovered master announcement replaces stale ones.
- Ratchet state writes share a short commit window and are drained before the
  container closes. Interrupted sticker sync retries after restart.
- Updated veil to 0.11.39 for per-device routing and key-tree ratchets, and
  hidden-volume to 2.6.1 for consistent licensing and documentation checks.

## [0.13.76] — 2026-09-20

*Calls between a phone and a restored identity carried no media at all.*

### Fixed

- **Every sealed media cell arrived and none of them opened.** The call-media
  key derivation hashes `(callerNode, calleeNode)` into its master key, and the
  call site handed it the transport's own node id — the DEVICE. A peer can only
  put our IDENTITY in that slot: a contact, an invite and a certificate all
  carry that one. So the two ends hashed different pairs and every packet
  failed its AEAD, in both directions, for the whole call. Measured on a
  two-device stand as `arrived n=1000` against
  `drop reason=seal-open-failed n=1000`, while signalling over the same session
  was perfect.

  It only bites where a device's key is not its identity — a device restored
  into an existing identity, or a second device linked to one. For an identity
  with no document the two coincide, the derivation is unchanged bit for bit,
  and calls that work today keep working against an older build. Only the case
  that is broken today changes.

- **The node refused to start in every debug build.** Naming a log file while
  the sink was still `stderr` is a pair the node rejects outright, and then it
  starts nothing at all. Release never saw it, because there the path is null.

### Added

- **The call offers to drop video when the link cannot carry it.** The bitrate
  ladder walks 900 → 675 → 450 → 270 kbps and then has nowhere left to go; at
  that floor a failing link was measured still losing 68% of outbound video,
  and the call went on sending, because "held the rung because all is well" and
  "held it because there is nothing smaller left" were the same value to
  everything above. The second one is now a state of its own: after eight
  consecutive bad samples at the floor, the call offers to turn video off, and
  offers to ask the peer to do the same.

  Advisory on both sides. Neither the measurement nor the remote party switches
  off a camera its user turned on — the request raises the same offer the local
  measurement raises, and the person decides.

- **Opus is configured for a lossy link** — mono, inband FEC, DTX — and the
  Android engine is rebuilt so that reaches a phone. The engine is not built by
  the app's own build and had been pinned to a 24 July artifact; all three
  pins now name one engine set built from one veil commit.

### Changed

- **Licensed `MIT OR Apache-2.0`**, together with veil and hidden-volume, so a
  build of xVeil is permissively licensed end to end. The GPL dependency that
  reached the packet tunnel through a vendored SOCKS5 crate is gone, replaced
  by a clean-room codec written from RFC 1928 and RFC 1929.

## [0.13.75] — 2026-09-19

*The release that 0.13.74 could not publish.*

### Fixed

- **The CI step that installs Android's CMake deleted it again on every
  retry.** It was added one release earlier so a build would stop dying
  part-way through on a half-unpacked package, and it fed the licence prompt
  with `yes |`. Under `pipefail`, `yes` taking SIGPIPE makes the whole pipeline
  exit 141 — even when the install succeeded — so the loop read each success as
  a failure and removed the files it had just installed, three times, before
  giving up. 0.13.74 built every bundle except Android and therefore published
  nothing. The prompt is answered without a pipeline now, and the step judges
  the result by whether the binary is there rather than by an exit code.

Nothing else changes: the application code is identical to 0.13.74, whose
Linux, Windows and macOS bundles were all green.

## [0.13.74] — 2026-09-19

*Two fixes that were finished everywhere except where they mattered.*

### Fixed

- **A restart could still delete a message's honest copies.** 0.13.72 stopped a
  failed open from acking a blob away: an ack names a content id and nothing
  else, so the relay cannot tell the copy that failed from any other under that
  id and deletes them all — including an honest copy on another relay that
  nothing has looked at, which for a message fetched in slices is the only one
  there is. But two ack sites keyed on the quarantine were left behind, and the
  hint that keeps a relay from re-serving a known-bad blob was filled only from
  memory. After a relaunch that hint was empty, the relay served the blob again,
  and the ack went out after all. The quarantine is now told to the relay
  directly, so the first fetch of a session already names it, and neither branch
  acks.

### Added

- **An owner can settle a Space's early history.** The rule that lets them has
  existed since 0.13.54 and nothing could reach it. A Space's control log is
  ordered without clocks, because a date is set by whoever writes the row, so
  rows written before the log carried a causal edge do not say which promotion
  authorised them — and a moderator action can be re-read as one they were not
  entitled to make. The owner can now vouch for what their Space has already
  applied, from Space settings. It undoes no verdict already reached and grants
  nobody a new power; it stops the question being asked again.

## [0.13.73] — 2026-09-17

*The Windows bundle builds again.*

### Fixed

- **veil 0.11.37.** The 0.13.72 release run built every bundle except Windows,
  where `veilclient-ffi` failed on a one-line type error in code that is
  Windows-only and had therefore never been compiled by anything. veil now has
  a Windows type-check in its hygiene gate, so the question is asked before a
  tag rather than an hour into a release. Nothing else about 0.13.72 changes —
  its Linux, Android and macOS artifacts were green.

## [0.13.72] — 2026-09-17

*A backup that is actually a backup.*

### Added

- **Groups and Spaces travel in the archive.** They were not in it at all — not
  the manifest, not the signed control log, not the membership, not a message.
  A person who kept a backup and lost the device lost every group in it, while
  the screen offered to save "everything this identity has". They travel as one
  snapshot each, the same one a device seed sends another device of this
  identity, so the epoch keys come with them and the history is readable on the
  other side rather than arriving as an empty group. The device list stays
  behind: device membership is established by the link ceremony, and a file is
  not a ceremony.

- **The cloud tree travels too** — items, folders, the note history behind each
  winner, the trash and the share registry. The blobs already travelled as
  files; the structure did not, so a restore gave the bytes back with no
  folders and no record of what had been shared. Share grants are carried
  deliberately: a restored device that cannot see what this identity shared
  cannot revoke it either.

- **Content manifests travel with or without the bytes**, so an archive
  exported without files still tells the restored device what this identity
  has, and the content can be fetched from a peer instead of being invisible.

### Changed

- **The export preview says what the archive carries, and what it does not.**
  It listed conversations, messages and calls; it now counts the groups and the
  cloud rows too, and the size it shows includes the groups — a preview that
  left them out answered "megabytes" for a file that turns out to be gigabytes.

- **A control row is judged by the signing key's window at the moment it
  arrived.** A device secret used to keep the authority its delegation granted
  long after the delegation lapsed — it could still add and remove members and
  hand ownership away. The check runs at ADMISSION, never inside the control-log
  fold, which has to stay a pure function of signed bytes or two devices of one
  person would compute two different member lists and never converge.

- veil 0.11.36 and hidden-volume 2.6.0. veil's anycast records now carry a
  signed publication time, so a provider that departs expires on its own clock
  instead of being held alive by its neighbours' refreshes.

## [0.13.71] — 2026-09-16

*The seed you lost was the one whose name sorted below yours.*

### Fixed

- **A client kept only the seeds whose node id sorted above its own.** Reported
  from a phone: three of the four seeds, never the fourth, and the missing one
  was always the same. The rule that decides which side of a pair places the
  call needs two sides — and at a public meeting point this app only reads,
  there is only one: a seed found there holds no row for the phone that found
  it and can never dial back. The first meeting worked, so it looked like a
  network that had worked yesterday and lost a seed today; every reconnect
  after that was cancelled, waiting for a call that could not come. Measured on
  the production network with all four seeds healthy, on one version and
  announcing continuously. veil 0.11.35 carries the fix: a node that announces
  nothing keeps every outbound, whatever the ids say.

### Changed

- **An Android release build can be asked for the diagnostic trace and the
  debug hook**, the way Linux, macOS and iOS already could. It matters most
  here: a phone that already carries an identity is signed with the release
  key, so a debug APK cannot be installed over it — without this, making a
  phone diagnosable meant deleting somebody's container.

## [0.13.70] — 2026-09-16

*A compaction can only keep what it is given, and now it says so.*

### Fixed

- **Compacting with a master password would have deleted every identity under
  it.** Compaction keeps spaces, and only the ones whose own passwords it is
  given; each identity under a master is a separate space with a separate
  password. The offer listed a master as keeping "N more under it" — under the
  heading "Will be kept" — so the one screen that exists to prevent a data loss
  was the likeliest way to cause one. A master names its identities, so the app
  builds the checklist itself now: each password typed ticks off the space it
  opened, and nothing can start a compaction while a known identity is
  unaccounted for. The refusal sits in the code that compacts, not in the
  screen that asks.
- **Automatic compaction no longer outlives the statement it rests on.**
  Turning it on says "this container holds only this identity" — something the
  app cannot verify, because a deniable container is built so that it cannot
  see what it has no password for. It is now asked as a statement rather than
  offered as a switch, and the app takes it back the moment it makes it false:
  adding an identity, binding one, or creating a decoy master clears it in
  every identity in the container.
- **The password already in hand is on the list again.** The offer tried to
  unlock it before the screen had finished being built, which threw — so the
  identity being used was the one password the dialog silently skipped.

### Added

- **The offer to reclaim storage now finds you.** A container with several
  identities can never compact unattended: it takes every password, and there
  is nobody to ask at the time. When there is a gigabyte or more to reclaim and
  it has not asked in three days, a banner says so on the main screen instead
  of waiting to be found in settings.

## [0.13.69] — 2026-09-16

*The look is yours, and a theme can be handed to somebody.*

### Added

- **Themes.** Seven to choose from, and a way to make your own: a colour, light
  or dark, and — new here — the background everything is drawn on. The choice
  belongs to the profile, so a decoy does not open in the look the real one
  wears.
- **A theme can be sent in a chat.** Copy it, paste it into a conversation, and
  it arrives on the other side as a miniature of the app in the colours it
  would take — not as sixty characters of base64. One tap puts it on. Whatever
  you wrote around it is still shown as words.
- **Nothing a theme brings can hide a warning.** This app writes what a person
  cannot afford to miss in the error colour, and a background is the one field
  that could make those unreadable without ever naming them. The chosen
  background is honoured exactly; every colour that carries text is moved as
  little as it must be to stay readable on it, on the background and on every
  panel, bubble, chip and button raised above it. Against any colour there is,
  black or white reaches a contrast of 4.58, so the repair always succeeds and
  never refuses what somebody asked for. Proved against 100+ backgrounds chosen
  to break it, including the reds a red warning would vanish into.

### Fixed

- **An outgoing bubble's text belongs to the bubble.** It inherited the page's
  text colour, which matched only while the page and the bubble happened to be
  similar — a theme that brings its own background is free not to be.

## [0.13.68] — 2026-09-16

*A restart no longer starts from nothing.*

### Fixed

- **Peers found at a meeting point were forgotten on every restart.** They
  lived in the node's memory and nowhere else, so each launch paid the whole
  discovery round again — reported from the field, and true in the code: no
  discovery path ever wrote them down. The app now keeps a bounded set of the
  addresses it reached in its container and hands them back on the next boot.
  Addresses only: no key, no claim about who is there, dialled exactly as an
  address found at a meeting point is.
- **Copying the recovery certificate now counts as keeping it.** The create
  step let nobody past until it had been written to a file, though copying it
  into a password manager is how a great many people keep a secret. It does not
  count as *saved* — that clipboard clears itself — so the standing reminder
  stays.
- **A chosen certificate file looks chosen.** The paste box stayed on screen
  beside it, so nothing said the file had been taken.
- **The archive password is asked only when the archive has one.** It used to
  be put to everyone, including the majority whose archive is not sealed.

### Changed

- **Restoring by 24 words is gone**, and the mention of them with it. For every
  identity this app has made in months the words restore a different one. An
  identity old enough to have no sovereign credential at all is restored
  exactly by its words, and those people lose this door — said plainly because
  it is a real cost.
- veil 0.11.34: a seed can choose when to be findable. Four seeds on eight-hour
  UTC shifts show an index-watcher one or two addresses at a time instead of
  four, and not the same ones tomorrow. A seed outside its window still
  accepts, still relays and still serves everyone who knows it.

## [0.13.67] — 2026-09-16

*The words were never the backup, so the app stopped handing them out.*

### Changed — read this one

- **macOS 12 is now the minimum.** xVeil no longer installs on Catalina or Big
  Sur. Xcode 27 refuses to build for anything below 12.0, and there is no way
  to keep the old floor and a working build at once.
- **Creating an identity no longer shows 24 words.** They never restored it:
  the phrase fixes half of the identity key and the other half is drawn at
  random, so the words bring back a DIFFERENT identity at an address nobody
  holds. Measured, twice, from one phrase. Creating now mints the identity on
  the certificate step and hands over a file and a code — and will not let you
  past until the file is saved, because nothing else can restore that identity.
  The code is the one secret from then on: restoring, linking a device,
  claiming a nickname, reissuing the certificate.
- Identities made by earlier versions are untouched. Their words still open
  their credential, and restoring by phrase is still there.

### Fixed

- **An archive that said it carried the identity carried the wrong key.** The
  export wrote the node's transport key and called it the identity; the key an
  identity is NAMED by was never in the file, so restoring from an archive
  produced a different address. The credential now travels with it, encrypted
  exactly as the container holds it — the archive is a locked box, and the
  restore asks for the secret that opens it, naming the right one. An archive
  written before this says plainly that it restores a different identity.
- **The export did not say which secret a future restore would need.** It names
  it now, and asks the identity rather than assuming: a certificate-born
  identity is opened by its code, not by words.
- A cancelled file dialog was reported as a damaged archive, and a refused
  archive would not say why.
- The words step claimed the 24 words were the identity.

## [0.13.66] — 2026-09-15

*A recovery code nobody checked, a certificate that had to be a file, and a
door that closed behind you.*

### Fixed

- **The recovery code was never checked.** Reported from the field: any string
  was accepted where the certificate's code belongs, and typing the 24 words
  there produced a DIFFERENT identity. Four links, all of them ours: the screen
  checked nothing; the native refusal was swallowed and answered "no master
  behind this identity", which is the honest answer for a mined one; and the
  node had already minted a device key, so it came up at a brand new address
  without a word. The code is now proved against the certificate before the
  container exists, and a certificate that will not open fails setup instead of
  substituting an identity.
- **The restored address is checked against the one promised.** Bytes 6..38 of a
  recovery certificate are the node id in the clear. Everything upstream is a
  reason to believe the restore lands there; the document that was written is
  now read back and compared.
- **A certificate that was copied, not downloaded.** The export sheet offers a
  copy button, and the restore screen took files only. It now takes a paste,
  and tolerates how a copy comes back — wrapped across lines, with a label in
  front. The certificate's own header says where it ends, so a sentence typed
  after it can no longer be glued onto the body into a silently wrong file.
- **"Start over" closed the only door back.** It forgets that this device was
  set up and leaves the container untouched — and removed the one screen that
  takes that container's password. Setup now offers "open a container already
  on this device", shown whether or not one is there.
- **Setting up over a container that already holds an identity is refused.**
  The password that made a container opens it, and the ceremony would have
  written a fresh sovereign credential over the old one — which IS the
  identity, since its Falcon half exists nowhere else.

### Changed

- veil 0.11.33: the rendezvous no longer dials whoever the public index listed
  first. The order is the node's own, drawn fresh each pass and never from its
  identity. Carries rustls 0.23.45 for RUSTSEC-2026-0285.

## [0.13.65] — 2026-09-14

*Two ways back into an identity that had none.*

**A recovery certificate could not be used to recover anything.** It was only
accepted from Settings → Devices, which needs an identity to open — so by the
time you could hand it over, the app had already started as a different
identity, the one the 24 words alone produce. The words fix half of the key;
the other half exists only in the certificate. Restoring is now offered on the
first screen, before anything is created: choose the certificate file, type the
code you stored apart from it, and this install becomes the identity the
certificate names, at the address your contacts hold.

**An archive that carried your identity had nowhere to go either.** The export
screen promised that a clean install could become this device from one archive;
the app applied such an archive only to a device with no identity, and its
importer lived behind a setup you had to finish first. A closed circle, with
you outside it holding the file. The first screen now takes the archive too: it
says whose identity it holds and when it was written, tells a password-protected
archive from a damaged one, and adopts the identity before the node starts.

Your conversations do not arrive with it — they cannot, because the machinery
that merges them needs the identity that is still being fetched. The screen
says so, and says where to finish: Settings → Account → Data transfer → Import,
the same file.

Also: the rule that stops one device taking another device's key now compares
keys instead of merely noticing that one exists. The clone it guards against is
refused exactly as before; an archive carrying the key this device already runs
on is no longer mistaken for one.

analyze clean, 4608 tests green with 113 skipped.

## [0.13.64] — 2026-09-14

*Reaching the network was a coin toss, and the way back out was a file that named nobody.*

**You could not get onto the network at all, and it depended on your name.**
Reported as "0 nodes connected" on a fresh identity. The rule that decides
which side of a pair makes the lasting dial compares the two node ids: it
cancels one dial and relies on the far side making the other. A seed found at
a public meeting point holds no row for the client that found it — the app
only reads that index and announces nothing there — so the cancelled dial
never happened, and an identity sorting after every seed sat at zero sessions
for good. Roughly one in five, redrawn with every identity, which is why it
looked like it had worked before. Measured on the production network with the
same config and a clean state, only the binary differing: an identity minted
to sort after all three seeds went from 0 sessions to 3. veil 0.11.32 carries
the fix.

**The recovery certificate is now offered while the phrase is still in your
hands** — right after the 24 words, as part of making the identity, instead of
afterwards on a screen that asked you to type them back in.

It also says what each thing is for, which nothing did: the words are half of
the key and the password to the certificate; the certificate is the only
complete copy of the key; the code unlocks it and belongs somewhere else. That
wording is not a simplification of the old one, it is a correction. The master
is a hybrid of two signatures, and while the 24 words fix the Ed25519 half,
the Falcon half is drawn at random — one phrase, run twice, produces two
different identities. So the words alone restore a DIFFERENT identity, at an
address none of your contacts hold, and the certificate is what brings the
real one back. Declining is a proper answer, and it names where to go later.

**A phrase you pasted was refused, and the phrase was correct.** Nothing below
the app normalizes that secret — it goes into the key derivation as raw bytes
— and of the four places that ask for it, only one collapsed spacing and
capitals. A paste carrying a line break was therefore the wrong key, reported
as "could not complete" with no cause. One rule now serves all four, and it
knows a recovery CODE is not words: its capitals are content. The sheet counts
the words as you type, and says when it was the secret that did not fit.

**Wiping every trace warned that the tunnel might still be running.** There is
no tunnel in the macOS build — the packet extension is not shipped — and the
app was reading "there is no tunnel here" as "the tunnel would not stop". A
false alarm on the one screen that has to be believed. A tunnel that really
refuses to stop is still reported.

**Also:** a node could fail to boot with "could not create a private staging
directory" when the container's tmp had been swept — the staging base is now
created rather than assumed.

analyze clean, 4614 tests green with 94 skipped.


## [0.13.61] — 2026-09-13

*A node was posting what it would itself refuse.*

Found on the production seeds hours after 0.13.60 went out, and it is the app's
defect too: every node republishes the DHT records it holds, and the filter
deciding what to re-send asked whether the record TYPE is self-authenticating —
never whether THIS record would be accepted.

One stale `NicknameRecord` from before the format gained a version was enough.
Each holder re-fanned it; each recipient refused it as an invalid store,
counted the refusal as a session violation, and auto-banned the sender — 5
seconds at first, 60 seconds an hour later, the duration escalating with the
count. On the seeds that showed up as four honest nodes making each other look
like attackers; in the app it is the same code, with a user's phone in the
sender's place.

veil 0.11.31 applies the receiver's own rule before sending, so a record this
node would refuse on arrival does not go out. Measured on the seeds: violations
stopped dead at the rollout — the counters have not moved since, against ~7 per
minute before it.

analyze clean, 4588 tests green with 96 skipped.

## [0.13.60] — 2026-09-13

*An identity you can actually own on more than one device.*

The sovereign identity was a name the app could create and then not use. This
release is the epic that makes it work, and almost every part of it was found
by measuring against real devices rather than by reading the code — three
stands, two daemons on the production network, and a simulation where the code
reading turned out to be wrong about three steps out of four.

**A hybrid identity could hold exactly one device.** Adding or revoking a
device rebuilt the master from the 24 words, which reproduce the Ed25519 half
and nothing else, so a hybrid master never matched its own document and every
device operation was refused. Creation now mints the credential FIRST, so the
identity is hybrid from the start; the credential decides which identity a
phrase names; a device whose delegation is running out says so in the devices
screen and renews it with the secret already being typed; and a recovery
certificate provisions a new device without the phrase at all. Verified live:
two daemons, one certificate, one address — `2d3d8572…` on both, with their own
device keys and open circuits.

**An invite pointed where nobody listens.** For a hybrid identity the invite
carried the device key, so a contact derived an address the identity does not
answer at. It now names the identity, taken from the document. The same defect
had a second home: the daemon's ready line and `/v1/account` printed the
transport node id under a heading that asks "who is it?", which is the value an
operator copies and hands out.

**The directory holding this device's signing key was world-readable.** Six
staging directories were created under the process umask — measured 0755 — and
one of them holds the device signing key between provisioning steps. They are
created 0700 now.

Two daemon defects found on the stand: an hourly maintenance pass could kill
the daemon outright during shutdown, and a daemon joining an identity with a
stored certificate died on a value it no longer needs.

Under the app, veil 0.11.30 closes what none of the above could: a receiver is
now findable at the address its contacts hold, so the live sub-second path
reaches a hybrid identity and not only the 8-10 second mailbox. Store-and-
forward was never affected, which this release measured before changing
anything — the deposit names the identity and the fetch proves the asker, and a
test now holds that second half in place.

**Tagged as 0.13.59 first, and that tag published nothing.** Its release run
found the permission defect below on Linux, where this repository's own guard
had been passing on macOS for a platform-specific reason — which is the whole
argument for running the gate somewhere other than the machine that wrote the
code.

The staging directory holding `device_identity_sk.bin` was fixed here twice.
The first attempt moved five call sites to `createTemp`, on the grounds that
mkdtemp is specified to create 0700; the Linux runner measured 0755 on exactly
that directory. The mode is now this call's own — `posixMkdir(path, 0700)`,
the same call the runtime directory already used — and the name is claimed
exclusively, so a planted directory is never handed the key. And a transfer
test's recovery bound went from twenty seconds to sixty: it is a failure
bound, not a delay, and twenty was sized against a quieter machine.

analyze clean, 4588 tests green with 96 skipped.

## [0.13.58] — 2026-09-11

*A backup you can actually keep.*

The 24 words restore the node identity, and they do not restore the sovereign
credential. Its Ed25519 half derives from the phrase; its Falcon-512 half is
random, minted lazily on the first sovereign operation, and exists only in the
local copy. That credential governs the device group and device revocation, so
a device lost with only the words written down takes those with it — reported
by a user who noticed the ritual offers 24 words and nothing else.

The artifact that closes the gap already existed: the XVRC recovery
certificate, encrypted under an independent 256-bit code. What it lacked was a
way out of the app — it could be read off the screen or copied to a clipboard
that clears itself after a minute. It can now be written to a file and picked
back from one, in the devices screen, which is also how a new device adopts an
existing identity.

The CODE is not in the file, by design. The two together are the identity;
apart, the certificate is useless, and that is the only reason it may leave the
device at all. A test reads the writer and fails if it ever reaches for the
code.

Loading fills the field instead of recovering immediately, and the certificate
is parsed before it is shown — so a file picked by mistake says so before a
code is typed.

analyze clean, 4562 tests green with 85 skipped.

## [0.13.57] — 2026-09-11

*The claim asked for a secret that did not exist, and offered the wrong key.*

0.13.56 prompted for the identity secret on every claim. On a fresh identity
there is no stored credential yet, so the prompt ended in "Bad state: No local
sovereign bundle" — reported from the app within the hour, and reproduced.

The prompt was wrong twice over. A standalone identity's own node key IS its
master, so there was nothing to unlock and no reason to ask. And the
credential it would have opened is an Ed25519+Falcon-512 hybrid whose node id
is BLAKE3 over 929 bytes, while an identity named by a bare ed25519 master is
BLAKE3 over 32 — never equal, so the claim would have refused that key as
belonging to another identity, after the mining was already spent. The second
failure is the one worth naming: it would have looked like a broken key rather
than a wrong question.

The decision is now a named function taking the two ids, and the secret is
asked for only when they differ — which is exactly when the master lives on
another device. A device that then turns out to have no credential says so in
words, in all three languages, instead of surfacing a StateError.

analyze clean, 4561 tests green with 85 skipped.

## [0.13.56] — 2026-09-11

*A name you could never claim, on any device you could ever own.*

"Занять имя" was offered to identities that could not use it. The refusal said
"this device holds a multi-device subkey", which read like a second-device
problem and was not one: every identity created through the master ceremony
gets a random per-device subkey on its FIRST device, so the claim refused all
of them everywhere. A name is the identity's — the design said so all along —
so the identity's master signs it.

The master is not in the process on any device but a standalone one, so the
screen now asks for the secret at the moment of publishing, opens the
credential for that one signature, and closes it. The mining run, which for a
short name is hours, holds nothing. Declining the prompt keeps the mined seeds
cached, so answering later resumes without re-mining.

Mining moved to the identity's id as well. The proof-of-work is bound to the
owner id, and the app mined under the node's own id — so on any identity whose
master lives elsewhere the seeds proved nothing for the record that would be
published, and the work was lost before the refusal was even reached.
Ownership comparisons — "is this name still mine?" — move with it.

The secret prompt already existed inside the devices screen; it is lifted into
a shared widget rather than copied, so one place knows that a recovery
certificate is unlocked by a CODE and a bundle by the phrase.

Carries veil 0.11.29. analyze clean, 4557 tests green with 85 skipped — the
same counts as 0.13.55.

## [0.13.55] — 2026-09-10

### Fixed

- **A system language the app does not ship threw instead of falling back.**
  `lookupAppL10n` refuses a language it has no translation for, and the app
  ships three. Inside the widget tree that never shows — `MaterialApp` resolves
  the OS locale first. Three places call the lookup from outside it, each
  because it has no `Localizations` in scope, and the cost differs by site:
  the desktop tray's menu refresh died, and a call threw BEFORE
  `VeilBackground.start`, so the foreground service never came up — which, as
  the comment at that site already said, means the OS takes the mic capture
  and then the process. A backgrounded call on a German, French or Chinese
  phone was losing its service. There is one door now (`l10nFor`), and the
  test holds every production caller to it.

- **The VPN launch guard read permissions from a path, not from a handle.** It
  refuses to elevate xVeil when an ordinary user can rewrite the executable or
  a directory above it, and on Windows it answered that through PowerShell
  `Get-Acl` — the code's own comment called it the part of the fix writable
  without a Windows host. Reading by name leaves the window between checking
  and using, and follows a junction whose target's permissions say nothing
  about who can repoint it. The probe now calls `veil_path_security_facts`,
  which opens the path once and answers from that handle; a junction is
  refused, and one above the leaf shows up as a resolved path that does not
  match. When the native read is unavailable the answer is undetermined, which
  refuses the launch — deliberately not a fallback to the read that was the
  hole.

### Changed

- Carries veil 0.11.28. One fewer place in the app that starts a subprocess:
  the allowlist noticed by itself that the launch guard no longer does.

## [0.13.54] — 2026-09-09

### Fixed

- **Linux could not start the app at all.** Every released Linux build died
  before `runApp` with `VeilAbiContractMismatch ... library reports: <no
  veil_abi_contract_hash symbol>` — and the symbol was there all along. The
  shipped `lib/libveilclient_ffi.so` exports it and 162 other entry points;
  what was missing was the SCOPE. `dlopen` puts a library in the global symbol
  table on macOS and in a local one on glibc, and the loader here was written
  from the first of those: preload the library, then ask
  `DynamicLibrary.process()` for its symbols. Correct on macOS, empty on Linux
  — and the ABI check asks first, so the app refused its own library one symbol
  before any call could be made through it. Measured on real Linux against the
  library 0.13.53 actually shipped: the handle answers `providesSymbol` true
  and the process image answers false. The loader now hands back the handle it
  opened, and a caller that never preloaded gets the same candidate search
  rather than an empty process image. Guarded by a test that builds a
  one-symbol library with `cc -shared` and goes through the same two calls
  production does; it runs under `flutter test`, which CI runs on Linux — the
  platform where the two answers differ.

### Changed

- Carries veil 0.11.27: twelve modules out of the three largest files, five
  tests for the IPC bridges that had none, and two CI gates that were reading
  the wrong thing. The FFI split reorders the generated C header, so the ABI
  contract hash changes with it; the library and its bindings ship together,
  so an installed build is unaffected.

Each release pins the two projects it is built on. Those pins are part of the
release: an app version means nothing without knowing which network and which
storage it was built against.

## [0.13.53] — 2026-09-09

### Added

- **Take everything to another device through a file.** Export in the clear or
  under a password, and import that file on the other device. The import is a
  MERGE, not a replacement: what is already here stays, what is missing is
  filled, and what is stale loses — because every record that describes state
  two devices can both have is handed to the same appliers a sibling device's
  sync feeds. Merging two devices offline therefore means the same thing as
  letting them see each other. Attachments are optional and the export screen
  shows both sizes before you choose. The archive carries the identity itself,
  so an import that would replace an identity already on the device is refused
  rather than reconciled.

- **The twenty-four recovery words can be copied.** The clipboard is cleared
  thirty seconds later, and the screen says so before you tap.

### Fixed

- A refused operation in a Space could stop its author writing anything ever
  again. Order between two authors comes from the edges the log carries, and
  rows written before those edges existed carry none across authors — so a
  promotion and the first operation of the author it promoted could be merged
  the wrong way round. The operation was refused for a role its author already
  had, the next row failed its chain check against a predecessor that was never
  accepted, and the promoted admin was locked out for good. The refusal now
  costs the operation and not the chain. It does not un-refuse the operation:
  for those rows there is nothing in the signed bytes that says whether it was
  written after the promotion or before it, and accepting it on a later grant
  would revive every operation an author wrote too early.

- A newly promoted admin's first protected channel carried no causal edge, so
  the fold could place it before the promotion that authorised it.

- The automation API never delivered a PUT body. The transport read one for
  POST, PATCH and DELETE while the route table also dispatches on PUT, so
  saving a Space draft answered 400 to a correct request for as long as that
  route has existed. Handler-level tests could not see it: they build the body
  themselves.

- Closing a translation engine mid-translation leaked its model. The worker is
  single-threaded, so the shutdown request queues behind the translation, and
  the kill that followed the grace arrived before the message that frees the
  model. The caller is still released after the grace; the worker is now left
  retiring, bounded by the deadline one message already has.

- An update whose `install` failed part-way could leave the node's binary
  truncated. `install` writes its destination in place and fails under
  `set -e`, several lines above the restore meant to catch exactly that — so
  that shape had no rollback at all. Both update paths now write beside the
  binary and rename onto it.

- The export preview counted settings the export does not carry, and the
  archive's own KDF parameters were acted on before a single tag had been
  checked. They are bounded now, and refused rather than clamped: a clamped
  cost derives a different key and reports a wrong password for an archive that
  is merely too expensive.

- Fifteen further findings from the same report, listed in the commits behind
  this tag: a file served by descriptor rather than by name again, an attachment
  download that could be pointed at internal storage keys, a folder mirror that
  read its own hidden files as deletions and a download that recorded success it
  had not achieved, a camera that kept capturing after the call it belonged to,
  and an identity activation race that could leave the screen naming one person
  while storage followed another.

- The Linux bundle would not start on Ubuntu 22.04. It takes libc and libstdc++
  from the host, so which hosts it can run on is decided by the machine it was
  built on — and that machine was a moving label that moved to 24.04. Measured
  on the published 0.13.52 bundle, exactly two files were above 22.04, and both
  are built in that job. The build is pinned to 22.04 now, and a new check reads
  the version requirements out of the finished bundle and refuses one above the
  declared floor: the musl bundle has had proof of this shape since it existed,
  and the glibc bundle had none.

### Changed

- veil 0.11.26 and hidden-volume 2.5.0. veil brings the DHT store gate that
  binds a record to the key its own content derives, a route penalty that
  survives a probe, an anti-rollback floor that cannot be lowered by a
  concurrent update, discovery that publishes the port it is bound to right now
  rather than the one it saw at startup, and a pre-decode bound on a received
  keyframe's geometry. hidden-volume brings a commit history that reaches the
  horizon it publishes rather than stopping 64 eras in, a log branch identified
  by what it holds rather than where it put it, and two plaintext buffers that
  are cleared on the paths that fail.

## [0.13.52] — 2026-09-08

### Fixed

- 0.13.51 published nothing. Its Android build failed to compile, so the step
  that draws up the release never ran and the tag stands with no bundles behind
  it. The break was in veil: a file-mode comparison whose two sides are not the
  same width on a 32-bit phone — which every check before that tag agreed with,
  because not one of them ever built for that target.

- The tool that builds the APKs was installed unpinned, so two runs of the same
  commit could produce phone builds made by different tooling, changed with no
  commit here to point at. It is pinned now, and a check in CI keeps it that
  way: veil and hidden-volume already had that check, and this repository — the
  one that actually ships the phone build — did not.

### Changed

- veil 0.11.25. Besides the build itself, a positional read on a 32-bit phone
  used an offset that could wrap in silence: 4 GiB + 5 became 5, and the caller
  was handed a different part of the file with a success code. Those reads use
  the 64-bit calls now, and the 32-bit target is built on every push to `main`
  rather than for the first time at a tag.

## [0.13.51] — 2026-09-08

### Security

- A file you shared was looked up twice: once to check that it really was
  inside a folder you granted, and again — by name — to read it. Between those
  two lookups the name could be made to mean something else, and what left the
  device would be a file you never granted. Sending now walks to the file one
  directory at a time, each step opened relative to the one before it, and
  reads through that descriptor alone: a link put into the path after the check
  is refused rather than followed. This covers a single file, a file sent to a
  group, and the temporary file folder sync creates while it downloads.

- Provisioning a server read the node's config by name after checking that
  name, in a directory the node's own service account is meant to write. The
  privileged side now opens the file once and satisfies itself through that
  descriptor, so what it reads is what it checked.

### Changed

- veil 0.11.24.

  The walk itself lives there, and it exists on Windows too: Win32 has no
  `openat`, but a name resolved against a directory handle can be told to
  refuse a junction instead of walking through it. Those tests ran on a Windows
  machine rather than under cross-compilation.

## [0.13.50] — 2026-09-08

### Fixed

- A failed read of this identity's discovery settings re-enabled the ways of
  finding peers that somebody had switched off — including the ones that hand a
  stranger's server the address this device connects from. A silence that means
  "we could not ask" is no longer read as "no preference": an unreadable space
  looks on the local network and nowhere else, because widening somebody's
  exposure is not a thing to do on a guess.

- Settings claimed "Up to date" about a release it knew about. Dismissing the
  home banner cleared the offer itself, and Settings reads the same thing — so
  "not now" turned into "there is nothing newer", for up to a day. It is now an
  answer about the banner, and about the version that banner named: a newer
  release found later in the same session still gets one.

- The update banner sent you somewhere it had not checked. Any `https://`
  address passed; it must now be this project's own release page.

- A release page that failed to open looked like one that had opened: the
  banner went away, nothing was said, and there was no way back to the offer
  from that screen.

- One failed write silenced the diagnostic log for the rest of the session —
  and the write that failed was most likely somebody copying the log to send
  it, on Windows, where an ordinary copy stops the next write.

### Changed

- veil 0.11.23, hidden-volume 2.4.0.

  hidden-volume fixes two things in its command-line tool: `put --value-stdin`
  echoed the secret it was given, and a blank line meant an empty password at
  the prompt while `repack` skipped it — so a space created with one was
  silently left out of a repacked container.

  veil corrects signing instructions that had been failing since the command
  changed, and pins every tool its CI installs.

## [0.13.49] — 2026-09-07

### Added

- A diagnostic build beside each Windows and Linux artifact, `-debug`, for the
  person who can reproduce a crash and has no way to send anything. It writes
  what it sees to two files next to the binary it was started from:
  `xveil-debug.log` from the app, and `xveil-node-debug.log` from the node,
  which is a separate runtime with its own view of transports and peers — and
  whose output, on a Windows GUI process, otherwise goes nowhere at all.

  It is a release build with the trace put back rather than a debug one: same
  timing, same production network. A debug build runs slower and would have
  joined the test network, so a crash that happens at release speed on the real
  network might not happen in it at all.

  An ordinary build writes none of this. The trace carries node ids and message
  ids, and the code that emits it is removed by the compiler from anything but
  the build somebody asked for.

### Fixed

- The self view was mirrored on a phone and reversed on a desktop. A person
  looking at themselves expects a mirror; Android gave them one and every other
  platform did not. A shared screen is still never mirrored — text on it would
  be unreadable, and a desktop is not a face.

- The strip called an ordinary start an outage: "offline, no other nodes found"
  over a node that was finding them, taken back a moment later. It waits now,
  because a node reports itself connected when it is up and its first peer
  arrives seconds later. The two verdicts that are not about waiting — no way
  in at all, and a node that is not running — still appear at once.

- Confirming a re-sent request covered the buttons it was confirming. It moved
  into the line above them, where it says the one thing that line does not:
  that the request went out again.

### Changed

- veil 0.11.22, hidden-volume 2.3.0 — unchanged from 0.13.48.

## [0.13.48] — 2026-09-07

### Fixed

- Confirming a re-sent request covered the buttons it was confirming. Pressing
  "Send again" raised the sentence already standing one line above it, on top
  of "Send again" and "Cancel". The confirmation moved into that line, where
  the eye already is, and now says the one thing the standing text does not:
  that it went out again.

### Changed

- veil 0.11.22, hidden-volume 2.3.0.

  The veil release carries the instrument for the one question still open here:
  a peer found at a rendezvous is dialled to be asked for contacts and broken
  straight after, and when the session ended first the ask was skipped in
  silence — three seeds dialled, three sessions opened and closed inside the
  same millisecond, and a node reporting itself connected with no peers for the
  rest of the process. It now says when the ask could not happen, and every
  session says how long it lived.

  The hidden-volume pin moves for a sharper reason than the version: the commit
  it was pinned to does not build with its own features enabled. `SpaceState`
  gained a field that only the sequential scan filled, so the parallel and mmap
  backends failed to compile under `--all-features` while a default build
  stayed green.

## [0.13.47] — 2026-09-06

### Fixed

- The mailbox was asked who could carry for it once, at a moment when the
  answer is always "nobody". A node reports itself connected when it is UP, and
  its first peers arrive a second later — so the list was empty, and
  `MailboxService` retries registration only among relays it was already given.
  Empty stayed empty for the life of the process: connected, and unreachable by
  anyone who had not spoken to us before, which is indistinguishable from
  having no network at all. It now keeps asking until somebody can carry.

  Measured on a daemon built for the purpose: three sessions established one
  second after the mailbox had already been handed nothing.

### Added

- The app says when it is connected and still cannot be reached. That state is
  the only silence that does not look like one — everything a person tries
  first works — and until now the headless daemon was the only half of this
  project that mentioned it, to an operator reading a terminal. Shown after 45
  seconds rather than the usual six: registering a mailbox is a job with a
  backoff, not a blip, and "not yet" is the honest answer for the first half
  minute of any launch.

- The daemon says that it is mining its identity and roughly how long that
  takes. It used to spend those minutes in total silence, which is
  indistinguishable from a hang — and the first thing anybody does about a hang
  is kill it, which throws the work away and starts it again.

### Changed

- veil 0.11.21 plus three fixes, hidden-volume 2.3.0 — unchanged from 0.13.45.

## [0.13.46] — 2026-09-06

### Fixed

- Nothing could be delivered to a device that had no nodes of its own
  configured — which is every stock install. A contact request is deposited at
  the recipient's mailbox relay, and the candidates for that relay were taken
  from the configured list alone. That list is empty on the production network
  by design: neither the app nor the node ships one any more, and peers are
  found by discovery instead. So a device sat there connected, saying so, while
  it had no mailbox at all and answered every deposit with a refusal. A contact
  request is the one send with no second chance, so first contact could not be
  made and the sender was told only that nothing had carried it.

  Carriers are now the configured nodes PLUS the ones the node actually found,
  asked afresh at each start rather than once at boot — discovery is not
  instant, and a reconnect is exactly the moment there is an answer that was
  not there before. Nodes chosen by hand come first; discovered ones are the
  fallback that makes a stock install work. Being on the list is not trust: a
  peer that hosts no mailbox drops out when its relay key does not resolve, and
  a deposit is sealed to the recipient either way. Worth knowing all the same —
  where your mailbox lives is now a node you did not pick.

  The headless daemon had the same gate, and had been warning its operator
  about the consequence for as long as the gate existed.

### Changed

- veil 0.11.21 plus three fixes, hidden-volume 2.3.0 — unchanged from 0.13.45.

## [0.13.45] — 2026-09-06

### Fixed

- A direct connection could never be established by anyone whose session keeps
  all identities online — the default for a master profile with more than one.
  Such a node bound the loopback address only, so nothing outside the device
  could reach it: not a contact on the same network, not a punched flow from
  the far side of a NAT. With both ends in that state there was no direct route
  in either direction, and every call and every transfer quietly took the long
  way round through a relay. Nothing reported it; the ladder ran, offered an
  address it did not have, and fell back.

  The setting was there and said yes. The other boot path — one identity active
  — read it and passed it on; this one never asked. The answer is now resolved
  per identity, from that identity's own space, because one answer for the
  whole session would open a port for an identity whose owner had refused P2P
  just because a neighbour in the same container allows it. A setting that
  cannot be read is a refusal.

### Changed

- veil 0.11.21 plus three fixes (an elevated VPN tunnel any process of the user
  could stop, a rendezvous encoder that could emit what its own decoder
  refuses, and an overwritten cold copy that stayed on the byte books),
  hidden-volume 2.3.0.

## [0.13.44] — 2026-09-05

### Fixed

- The conversation menu started under the status bar. `isScrollControlled`
  lifts the height cap a long sheet needs, and that also lets the sheet reach
  the very top of the screen — where its first row ("Rename") sat behind the
  clock and the battery icon. The SafeArea already inside it does not help:
  that pads the child of a sheet which is already full height, and the
  intrusion is the sheet's own top edge. Twenty sheets across the app, not
  only the one in the report.
- A call that happened in a conversation now appears in it. The journal was
  already there — encrypted, capped, mirrored between this identity's devices
  — but a missed call left no trace where a person looks.
- The app says when it has nobody to talk to. A strip under the title tells
  four silences apart: a node still starting, a node that is not running, a way
  into the network that was switched off, and simply having found nobody yet.
- Help, in the menu. Ten topics for somebody who is not in IT, including the
  two that are worth reading BEFORE they are needed: that a lost password and a
  lost device cannot be recovered by anyone, and what preparation protects.
- A stop during an Android camera start left the camera on with no owner — the
  OS indicator lit after a hangup, and the next call could not open the camera.
- Two devices of a non-active identity hosting one shared folder registered as
  the same provider, and the folder became unreachable from one of them.
- The control log was ordered by a clock each entry's own author sets. An
  author could date a row forward and keep the last word over every concurrent
  honest change until that date. Rows now carry what their author had already
  seen, and the fold honours that instead of a timestamp.
- The rollback anchor recorded a number both branches of a fork can say. It
  records the era — the commit and what that commit published — and matches
  the pair.
- Any process of this user could stop the Windows VPN tunnel by creating a
  file. The stop travels on a control pipe that tells the helper which process
  is asking, and only this one is accepted. The helper's status moved out of
  reach too, and its request is bound to the launch that was approved.
- A decoded video frame's size was the sender's to choose: three buffers were
  sized from a number that comes out of a peer's stream.

### Changed

- veil 0.11.21, hidden-volume 2.3.0.

## [0.13.43] — 2026-09-05

### Fixed

- The deployment PSK sat in a world-readable script for the whole deployment.
  The critical part of the provisioning script embeds the obfs4 pre-shared key
  as a literal, was created by `sudo tee` under sudo's own umask, and then set
  0755 — in a staging directory the same script makes traversable for the rest
  of the run. Every local account on the server could read it. It is created
  0700 before a byte of the body exists now, and root is the only account that
  ever runs it.
- The elevated Windows VPN helper applied whatever `request.json` said at the
  moment it read it. The request has to be staged in this user's own `%TEMP%`,
  so a process of that user could rewrite it while the UAC prompt was on screen
  and have administrator-level routes, DNS and a SOCKS endpoint applied from a
  file nobody approved. The launch now carries the SHA-256 of the bytes that
  were written, on a command line fixed when the approved process is created.
- ...and the status the helper writes back was equally forgeable, for the same
  reason and in the same directory. It moves to a location this process can
  read and cannot write.
- A stop during an Android camera start left the camera on with no owner. The
  start walks several awaits before it owns anything visible, and stop() found
  the null it had not filled in yet, cleared nothing and returned — so the
  start then published a controller to a capturer nobody was holding. The OS
  camera indicator stayed lit after a hangup, a lock or an identity switch, and
  the next call could not open the camera at all.
- A video call went active on a media start that had not answered. A video or
  screen start that had not come back in eight seconds was treated as success:
  the call slot and the background stash were held, the transport badge showed
  a route nothing was flowing on, and the late start's side effects landed on a
  call the person had already given up on. Camera and screen now get a budget
  that fits an OS consent dialog, and then the answer is believed.
- A replaced endpoint service kept sharing addresses under another identity.
  After an all-online switch the previous identity's service went on running,
  sending on the pipeline it had captured while asking the NEW identity's
  policy for permission. Sharing an endpoint hands over a real network address.
- The identity switch took its lifecycle token after it had already waited, so
  a lock landing in that window handed it the post-lock number and the switch
  believed nothing had superseded it.
- A meeting point written by a newer build stopped the identity booting. The
  list of points grows, and a name this build does not know reached the config
  composer from storage, where it threw.
- A P2P policy that could not be written still showed as chosen, and silently
  went back to the old one on the next start.
- The buffer sizes the Dart side allocates for video frames are bounded now.
  They were grown to whatever the native side reported, and on a receive path
  that number comes from a peer's decoder.
- An ARM host was told no call engine is published for it, long after
  release.yml started building one.

### Changed

- veil 0.11.21.

## [0.13.42] — 2026-09-05

### Fixed

- **A phone dialled every seed it found with its own listener's transport.**
  The app gives every phone `quic://0.0.0.0:9000` for its own inbound while
  every seed serves obfs4-tcp on 5556, and veil picked the dial scheme from
  what the node advertises about itself. So a phone found all three seeds at
  the Nostr rendezvous and timed out against each of them, forever, showing
  "Подключено — 0 узлов" with every setting correct. Fixed in veil 0.11.20 and
  verified with the phone's exact shape: it now holds three sessions.
- **A phone build could not be pointed at production.** `network_flavor.dart`
  reads `XVEIL_NETWORK` from the process environment, which a phone does not
  have — while `builder.py` did read it, so `XVEIL_NETWORK=prod builder.py
  android --debug` compiled the native half for production and left the Dart
  half on the testnet assets and PSK. Two halves of one choice disagreeing.
  The choice now travels as a `--dart-define` as well, guarded by a sweep over
  every target.

### Changed

- veil 0.11.20: the dial-scheme fix above, and on Android the node's own log
  now reaches logcat instead of a stderr nobody reads — which is what made the
  defect findable.

## [0.13.41] — 2026-09-04

### Fixed

- **Refusing the bundled seeds left the node nowhere to look.** Two questions
  shared one answer: `builtin_seed_policy` says whether the node may dial the
  compiled-in seed list, and the meeting-point checkboxes say where it may look
  for a first peer. The composition took the seed answer for both, so a refusal
  wrote `meeting_points = "off"` — no DHT, no Nostr, no LAN. That cost little
  while a seed list existed; it ships empty on every network now, so the refusal
  removed the only way left to find anyone while removing nothing that existed.
  Measured on a user's machine: the app's node up with zero peers, zero sessions
  and zero outbound connections, while a peerless node beside it met all three
  seeds through Nostr in thirty seconds. The opt-out stays and still forbids the
  compiled-in list; only the coupling goes.
- **The switch said the shared seeds were on while the node had refused them.**
  An open space that will not answer resolves to `false` for the node — fail
  closed, so an unreadable setting cannot undo a refusal — while the control's
  read returned "no answer" and left the switch on its boot default. The person
  had a control saying the seeds were in use, a node told the opposite, and no
  warning, because the re-offer card keys off that same value. Both reads answer
  the same way now.
- **Quitting crashed the app, and Error Reporting held it for 150 seconds.**
  `windowManager.destroy()` is `PostQuitMessage(0)` on Windows, so the window
  outlives the message loop, `OnDestroy` never runs, and the controller dies in
  `~FlutterWindow` — whose `DestroyWindow` dispatches messages back into a
  half-gone controller. `unique_ptr` does not clear its pointer before running
  the deleter, so the guard in `MessageHandler` passed. The access violation
  escaped a kernel callback, which Windows turns into
  `STATUS_FATAL_USER_CALLBACK_EXCEPTION`, and Error Reporting then kept the
  process alive for two and a half minutes with the window and tray icon
  already gone. Now 2 seconds, no dump, no event.
- **Close-to-tray answered with its default on the launch that mattered.**
  Riverpod builds a notifier on its first read and `build()` is synchronous, and
  the only read that decides anything — the window-close handler — is on a cold
  start also the first. A user who turned close-to-tray off had it honoured
  until they restarted.
- **A dialog opened under one identity applied its answer to another.** In
  all-online mode a switch unmounts nothing, so `mounted` stays true while
  `ref.read` already returns the new identity's services. Clearing a chat wrote
  its tombstones into the wrong identity and queued a frame for the old peer in
  the new outbox; the file policy was replaced wholesale; one Nostr toggle could
  store a meeting-point set neither identity asked for. Guarded as a rule over
  the file, not a list of known helpers.
- **An SSH secret and a picked folder crossed to the wrong identity.** The
  managed-node editor showed one identity's SSH password and private key under
  another and saved them there; a folder chosen from one identity's picker
  became a sync pair of another, whose scheduler then uploaded those files.
- **A notification for one identity was posted and attributed to another.**
  Re-subscribing is what an identity switch does in the notification binder, and
  it left the generation alone. An alert posted after the switch is now taken
  back down by its exact id.
- **A captured device or cloud service kept working for the identity it left.**
  `prepareDeviceAdoption` had no dispose fence at all and its admission lasts
  seven days across restarts; `CloudCapabilityService.close` knew nothing about
  the transient endpoints a listing or download holds, so a stale download wrote
  verified pieces and a manifest into a storage the app had stopped showing.
- **Auto-signing followed the user from one identity to the next.** The policy
  provider never watched the active identity, so an `auto` chosen by one made
  the next produce non-repudiable proof of authorship its owner never agreed to.
- **A delete during the directory restore left the share serving.** The public
  directory service set `_started` before its first await, so a delete arriving
  in that window saw an empty status, skipped the withdraw and dropped the
  folder — and the late restore republished the pointer. The bearer share lives
  seven days.
- **A captured nullable was passed where a non-nullable was wanted.** Accepted
  by the pinned Flutter, rejected by current stable.
- **A Windows or iOS stand could never have a control plane.** `builder.py` did
  not pass the debug-hook define on either, so those builds had no hook and no
  way to gain one — which reads from outside as a node that never bootstrapped.

### Changed

- veil 0.11.19.

## [0.13.40] — 2026-09-03

### Fixed

- A native build on an ARM64 Windows machine now works without being told a
  secret. BoringSSL has no assembly route for Windows on ARM64, and the crate
  that knows the answer cannot reach it on a native build; the release
  workflow has handed over the toolchain file that says so since v0.13.11, but
  nothing handed it to a person running the builder by hand. The build died
  deep inside cmake with a message naming no cause. The builder sets it itself
  on an ARM64 Windows host, and refuses loudly if the file is missing.

### Changed

- veil 0.11.18: two Windows CI test steps were running zero tests, and audio
  playout now reports whether it actually started.

## [0.13.39] — 2026-09-03

### Fixed

- Revoking a shared folder now stays revoked. The withdrawal was recorded by
  removing the share and saving the list afterwards, so a save that failed —
  a full container is enough — left the folder on disk with nothing saying it
  had been withdrawn, and the next launch served the link again for the rest
  of its seven days. The runtime state was already gone by then, so there was
  nothing left to retry. The withdrawal is now written down first, and a
  launch reads that record before it hosts anything. File shares have worked
  this way all along; folders did not.

## [0.13.38] — 2026-09-03

### Fixed

- One bad mailbox relay can no longer destroy a message's honest copies. A
  message is filed under an id that names the message, not its contents, so a
  relay could answer first with a genuine id and a substituted body. Every
  layer then treated the id as the message: the drain kept one body per id, a
  body that would not open condemned the id, and the app told every relay to
  delete it — including the ones holding the real thing, and including the
  real thing itself if it arrived later. Bodies are now told apart by their
  contents as well as their id, every one filed under an id is tried, and an
  id is given up only when nothing filed under it opened. Replies are also
  accepted only from a relay this drain asked and only when the daemon
  verified who sent it; one relay's malformed answer no longer discards what
  the others sent.

- The rollback anchor now follows the container instead of naming the moment
  it was opened. Written once at boot, it protected only the boot: the device
  ran past that commit, and restoring any later snapshot still read as a clean
  continuation while the send positions that snapshot did not carry were
  derived a second time. It advances with each durable reservation, which is
  the point where new ciphertext becomes publishable.

  Three companions to that. The record now says WHICH container it is about,
  so a fresh container after a wipe is a different container rather than one
  that went backwards — it used to burn keys and raise an alarm at every
  launch. A container whose history is not ours is no longer quietly adopted
  at the next launch, which destroyed the only evidence it was ever a
  different one. And an anchor write that does not reach the disk says so
  instead of reporting success.

### Changed

- hidden-volume 2.2.2: the Argon2 working matrix — the password's expansion,
  64 MiB and up — is wiped when the derivation returns. It was freed as it
  stood while the security notes said otherwise.

## [0.13.37] — 2026-09-03

### Changed

- veil 0.11.17: repairs a test that stopped compiling in 0.11.12 and was only
  caught by the project's own automated checks, not by anything run before the
  tag. No behaviour change for the app.

## [0.13.36] — 2026-09-03

### Changed

- veil 0.11.16: a node now limits how much route-discovery traffic it will
  relay in total, not just how much each peer may ask it to. Forwarding one
  request costs a message to every peer the node is connected to, and the old
  limit was per sender — so enough senders, each behaving, still added up to
  the node flooding its own neighbours.

## [0.13.35] — 2026-09-03

### Changed

- veil 0.11.15: a node with value persistence enabled no longer pauses
  everything else it is doing while it writes its periodic snapshot. The
  snapshot was built on the same thread that runs the rest of the node, and on
  a full store that is a large copy taken every two minutes. Affects operators
  who run a seed with that setting; the app never enables it.

## [0.13.34] — 2026-09-03

### Fixed

- Downloading a file from a shared folder no longer holds all of it in memory.
  Each piece is written out as its hash checks, so what the app holds at once
  is one piece rather than the whole file — which, on that path, is whatever
  size the sharer says it is. Tapping Download on a large or hostile entry
  could take the app out on a phone before a single byte was persisted. The
  two sibling download paths had been streaming for a while; this was the one
  left assembling.

### Changed

- veil 0.11.14: a gossiped contact can no longer move where this node dials a
  peer it was told about another way. The peer table is searched by node id to
  answer "do we know this one", and that search returned whichever row held
  the id — so a peer on the exchange path could rewrite the address of a peer
  from the operator's own configuration, and the rewrite survived a restart. A
  rumour may now refresh only the rows the exchange itself created.

## [0.13.33] — 2026-09-03

### Changed

- veil 0.11.13: two ways a stranger could aim this node's routing are closed.
  A proof-of-work challenge and its answer are relayed frames, and every fault
  they could carry was charged against whoever delivered them — five of those
  ban a peer, so a stranger could choose which of your relays your own node
  would cut off. And an announcement claiming to be one hop from a node was
  trusted over a route this device had confirmed itself, which let any peer
  with a session pull that node's traffic through itself. The payload stays
  sealed either way; what was at stake is who can see whom you talk to, and
  who can quietly drop it.

## [0.13.32] — 2026-09-03

### Fixed

- A container put back to an older copy no longer re-uses a key that has
  already been on the wire. Every conversation's send-position reservation
  lives inside the container, beside the ratchet state it guards, so restoring
  an older copy restored both: the next send re-derived a key and nonce this
  device had already published, and two plaintexts under one key is not a lost
  message. Nothing outside the container remembered where it had got to.

  The app now records the container's commit counter outside it, on the
  acknowledged space only, and judges the container against that record at
  every unlock. A container that is behind burns every send position the
  missing commits could have reserved before a single message goes out; one
  whose history is not the one this device wrote is reported as such. The
  bound is deliberately generous — burning too many positions costs a peer
  some skipped keys, burning too few cannot be taken back.

  **What this stops, and what it does not.** It stops a container that was
  restored from a backup, synced backwards, or copied back by hand, which is
  how this actually happens. It does not stop somebody who puts the whole disk
  back at once, because that returns the record too. Going further needs a
  counter that cannot be rewritten, which this device does not have.

  Decoy identities are never anchored. An anchor for a hidden space announces
  that the space exists, so only the acknowledged space keeps one, and the
  identities opened through the multi-space handle cannot answer the question
  at all rather than being trusted not to.

## [0.13.31] — 2026-09-03

### Fixed

- A connection request that nothing carried no longer looks sent. It is the
  one message in the app with nothing behind it — the retry pass covers
  accepted contacts only — and both the screen and the stored greeting threw
  the delivery verdict away, so a request that reached neither the relay nor
  the person showed a sent tick and waited forever. The greeting is kept and
  marked failed, the screen says so and offers the retry, and a retry that
  lands clears the mark.

### Changed

- veil 0.11.12: a peer's certificate stops being sealed to when its owner says
  it does. Whether a key may still be used depends on two clocks — how long ago
  this device verified it, and the window its owner signed — and the second was
  checked on two of the four caches, not on the two an ordinary send takes.
  A message could go out sealed to a certificate its owner had stopped standing
  behind, to a key a retired device may still hold. Every cache now asks both,
  and the seal itself refuses rather than trusting them to.

## [0.13.30] — 2026-09-02

### Changed

- veil 0.11.11: a hosted rendezvous registration now has an identity of its
  own. The cookie is derived per identity and period, so a service withdrawn
  and registered again inside one period came back with the same cookie, and
  everything that told registrations apart by cookie took the new one for the
  old: a publish still waiting for its circuit ACK could be satisfied by the
  successor and write an advertisement for the old relay, and a withdraw that
  landed between the check and the row left a row behind that every tick
  re-signed. Each registration carries its own number, the row is written
  under the same lock as the check, and a rebuild that re-selects the path or
  crosses a period boundary moves the row with the entry. This closes what
  0.13.29 said had only been narrowed.

## [0.13.29] — 2026-09-02

### Changed

- veil 0.11.10: a rendezvous publisher slot goes to an entry that can actually
  become an advertisement. The slots are bounded, and one the signer would
  refuse used to take a slot a working publisher could have had — silently,
  because the refusal landed later on a maintenance tick while the registration
  had already answered "registered".

  A withdraw also no longer releases its lock between deciding what to remove
  and removing it, which let a re-registration inside the same period lose the
  publisher row it had just made. That narrows the window rather than closing
  it: the release notes there say what closing it would take.

## [0.13.28] — 2026-09-02

### Changed

- veil 0.11.9: unregistering a VPN-tunnel callback now waits for the call
  already inside it, so the moment the setter returns the app may free the
  context it passed — it used to return while a thread was still on its way to
  handing that pointer back. And a finished tunnel run gives back its own run
  token rather than whatever is in the slot: a run ending while another started
  could unhook the new one's stop, leaving a tunnel nothing could turn off for
  the rest of the process.

## [0.13.27] — 2026-09-02

### Fixed

- **A cached translation is no longer hidden by a miss remembered against
  another identity's store.** The controller clears what it has looked for on
  every rebuild, for the reason written beside it: which keys have been probed
  is a fact about ONE store, and carried into another a remembered miss hides a
  translation that one does have. A read begun under the old store and
  finishing after the switch wrote its key straight into the new store's set —
  the same harm, one entry at a time — and the guard on the DISPLAY could not
  help, because the damage is the remembered miss (report21 XV18-L1).

### Changed

- hidden-volume 2.2.1: framing decrypted keys for the FFI erases the copy it
  read from. Each key existed twice and only one of the two was ever handed
  anywhere; the other stayed in the allocator.

## [0.13.26] — 2026-09-02

### Changed

- hidden-volume 2.2.0: a container create that fails and then cannot remove the
  partial file it left behind now says so, carrying both causes — the discarded
  result meant the caller was told only why the create failed while the path
  stayed occupied, and their retry answered `AlreadyExists` on a file they never
  knowingly made. A successful removal is also made durable, so a power loss
  cannot bring the stub back.

  The release also widens that project's API gate, which could not see enum
  variants: the new error variant went in and the snapshot called the surface
  unchanged.

## [0.13.25] — 2026-09-02

### Changed

- hidden-volume 2.1.2: an index node whose entries are out of order is refused
  rather than written — the encoder used to check that with a debug assertion,
  so a release build produced a chunk it could not read back and a debug build
  aborted the process. And the key-or-pair a paginated walk is holding when it
  stops at a full page is now wiped: the tail scrub only reaches what is still
  inside the iterator, and that one had already been handed out.

## [0.13.24] — 2026-09-02

### Changed

- veil 0.11.8: the VPN tunnel's traffic report never goes backwards. The
  running totals and the timestamp of the last report were separate locks, so
  two threads updating at once could each decide to report and the one holding
  the smaller total could arrive second — a counter that only grows, seen going
  down, and a negative delta for anything computing one. One critical section
  decides it now.

## [0.13.23] — 2026-09-02

### Changed

- hidden-volume 2.1.1: a fast container open no longer answers with the
  superseded one of two superblocks sharing a sequence number. Three of the
  four scan loops walk slots low to high and the shared rule was written for
  them; the reverse scan walks the other way, so keeping the "last seen"
  payload kept the EARLIER slot — in the one loop whose answer a fast open
  returns. Only reachable in a container an older build wrote, and the full
  scan still corrects it.

## [0.13.22] — 2026-09-02

### Changed

- veil 0.11.7: a conversation's exported ratchet state no longer outgrows the
  buffer it is written into. The reservation was 38 bytes short of this
  format's own worst case, so on every established conversation the buffer grew
  mid-write — and a buffer that grows copies what it holds into a new
  allocation and abandons the old one, which by then holds the DH secret, the
  root key and both chain keys. Only the buffer that comes back is zeroized.

## [0.13.21] — 2026-09-02

### Fixed

- **A call service that belongs to a departed identity answers nothing.**
  Detaching a handler stops the NEXT signal and does nothing about one already
  in flight — and the relayed lane awaits `isOwnDevice`, which reaches storage
  and can reach the network. A stranger's ring was answered on the pipeline of
  an identity the user had left, `busy` reject included. Every lane comes
  through one door now, and that door asks (report21 XV20-L2).

- **A call that has ended is not still the current one.** Ending leaves the
  same call in `current` with `status: ended` — the banner and the record of
  who was in it survive on purpose — and the "is this still my call" check
  compared only the three ids. So a start parked on its announce broadcast came
  back to a room that was over, was told it was current, and went on to arm the
  heartbeat and re-announce timers and ask for media for a room nobody is in.
  The two admin end paths reach the teardown through the same check, which
  without this ran it a second time (report21 XV20-L1).

## [0.13.20] — 2026-09-02

### Fixed

- **An answer about this device's models is not sent after the identity moved
  on.** Detaching the handler on dispose stops the NEXT request and does
  nothing about the one already running — by the time it reaches the send it is
  a preference read and two directory scans deep. So an answer begun under one
  identity was still delivered afterwards, on that identity's pipeline,
  telling the contact what the identity the user had left keeps on disk: to
  that contact, the two answered from the same place.

  Worse than a leak, as the test written for it found: the roots are resolved
  through the provider `Ref` that built the service, and a `Ref` used after its
  provider is disposed THROWS — so the parked answer raised out of a messaging
  callback with nobody to catch it (report21 XV18-L3).

### Changed

- veil 0.11.6: every rendezvous publisher registration goes through the one
  bounded admission. The runtime entry point kept its own copy of "replace or
  push" and so kept neither the slot bound nor the rule that a KEM-less
  re-registration must not erase the key the app supplied — both fixes from
  0.11.3, both reachable around through that door. Setting a relay key now
  clears the expiry of the key it replaces.

## [0.13.19] — 2026-09-02

### Fixed

- **An export cannot hand out the plaintext of an identity the user has left.**
  The fail-closed boundary added in 0.13.16 covered the writes, and an export
  writes nothing: it READS. The native save dialog is the window — it belongs to
  the platform and stays open as long as the user wants — and a switch while it
  is up left the captured service fetching one identity's bytes and copying
  them, in clear, to a path chosen while looking at the other. Fetching content
  and reading a content range now refuse on a closed service, and the export
  asks again the moment the dialog returns (report21 X21-H2).

- **A departed identity does not hand out its recovery capability.** Exporting
  a recovery certificate produces the certificate AND the code that together
  reconstruct that identity's signer — a long-lived capability, not a session
  secret — and the sheet that displays them stays on screen across a switch. A
  user could type their secret under one identity and be shown the other one's
  pair. That export, and device linking beside it, now consult the same dispose
  flag the device-group writes already do.

## [0.13.18] — 2026-09-02

### Fixed

- **An operation cannot outlive the identity that started it.** Switching
  identity in all-online mode re-points the view and leaves every node running,
  so nothing that snapshotted the session's lifecycle noticed: a screen holding
  a service kept working against the identity the user had left. There is now
  an identity epoch, moved by the one setter every switch goes through, and an
  `IdentityLease` a screen takes before its first await and checks after it. A
  lease does not survive a switch in either direction — including a switch away
  and back, where the label is equal again but every service behind it has been
  rebuilt (report21 X21-H2).

- **A file picker that outlived its identity registers nothing.** Both Space
  media helpers awaited a file dialog — which hands control to the platform for
  as long as the user wants it — and only then read the messaging service. The
  blob was registered against whoever was active by the time the dialog closed,
  while the caller went on to sign a row in the Space it started in: a signed
  row naming content only the other identity can read. Both now take the
  service and the lease before the picker and check the lease after
  (report21 X21-M1).

- **The add-contact sheet closes rather than finishing under the wrong
  identity.** The invite on screen is one identity's, and every callback waits
  on something slow — a redeem, a name resolve, the user reading a QR code off
  another phone. A switch in any of those windows sent what followed to whoever
  was active by then: a nickname written into the other identity's store, and
  `/chat/<peer>` opening one identity's contact inside the other's view, which
  is the two of them linked on screen by us. The sheet holds one lease and
  abandons quietly when it goes stale (report21 X21-M2).

## [0.13.17] — 2026-09-02

### Changed

- veil 0.11.5 and hidden-volume 2.1.0. veil stops the disk cold tier from
  reading an I/O error as "the value is gone" — every repair it makes is a
  delete decided by a read, and one transient failure was enough to take the
  index away from a value that was perfectly alive. hidden-volume stops the
  finalizer killing a worker parked inside a native call (the container's lock
  then stayed held until the app restarted) and carries entry counts in a width
  32-bit Android cannot truncate.

## [0.13.16] — 2026-09-02

### Fixed

- **A daemon reads the meeting-point choice the app wrote.** Booting an
  identity resolved only the bundled-seeds answer from its own space; the
  meeting points and the policy arrived as nulls and veil was left at its own
  `all` / `fallback`. So an identity whose owner had turned meeting points off
  — or pinned a subset, or asked for `always` — went back to asking the public
  DHT and the relays the moment the same store was opened without a GUI. Both
  are resolved beside the seeds answer now, on the same rule and for the same
  reason (report21 X21-H1).

- **A service that belongs to a departed identity refuses changes.** Closing
  is what an identity switch does to the service it leaves, and a screen that
  captured the old one keeps working: a file picker still open, a note editor,
  a recovery sheet. Those callbacks went on writing into the store of the
  identity the user had already left, while the interface of the identity they
  were now looking at reported success. `CloudService` fails its mutations
  closed, and the two `GroupService` writes that install credentials or post
  to a device group consult the dispose flag whose stated purpose is exactly
  this (report21 X21-H2).

  The other half of that finding — closing the modals and pickers a switch
  leaves open — is not in this release. What lands now is the fail-closed
  boundary: the user sees the operation fail instead of succeeding into the
  wrong identity.

- **Closing a translation engine releases the model.** `close()` killed the
  isolate, which frees the Dart heap and nothing else: the CTranslate2 model is
  a C++ allocation owned by the process, and the one call that releases it sat
  in a port callback nothing ever triggered. Every model the app opened stayed
  in memory until the process ended, so importing and removing a large pair a
  few times walked memory up to pressure. The worker is now asked to release
  it, acknowledges, and is killed only if it does not answer within five
  seconds (report21 X21-M3).

### Changed

- veil 0.11.4 and hidden-volume 2.0.7. veil closes the meeting-point address
  filters (a v4 address written as `::ffff:…` stepped around every private and
  loopback refusal), reads local discovery on both IP families, publishes the
  port a listener actually bound, and claims a rendezvous slot on terms its
  caller can see. hidden-volume reserves the Argon2 working buffer fallibly, so
  a header naming the 512-MiB ceiling can no longer abort the process that
  read it.

## [0.13.15] — 2026-09-02

**The meeting-point controls now reach the node they claim to configure.** An
ordinary boot read the per-identity answer and then called `startDeniable`
without it, so a one-active identity ran on veil's defaults whatever was
ticked; the all-online path carried both fields to the stack and lost the
policy on the way to the composed TOML, so "keep looking once connected"
silently stayed "only while it has no peer". Found by report20, and the screen
had been offering a privacy control the ordinary path did not carry out.

Underneath, veil 0.10.4: a listener the operator marked hidden is no longer
published at a meeting point, `bootstrap = false` no longer announces on the
local network, and an address from a public index is not dialled unless it is
globally routable.

## [0.13.14] — 2026-09-01

Node side only, and both of them are things production found rather than the
test suite. A node no longer re-dials peers it is already talking to — an
inbound session reports our own listener as its address, so recognising such a
peer needs its identity, not its address — and a `veil-cli` run as the daemon
no longer dies of SIGPIPE when a relay closes a socket on it.

## [0.13.13] — 2026-09-01

**A third place to look for the network.** veil grew a Nostr meeting point, so
the network screen offers it alongside the DHT and the local network. It works
where the other two are blocked, because it is ordinary web traffic on 443, and
its line says what that costs: the relays you ask learn the address this device
connects from.

The guard that kept the app's list matching the node's already counted them; it
did not require a LABEL, and both switches fall back to the raw config key and
an empty subtitle. A point added and half-wired would have rendered as the word
`nostr` with nothing under it — a tick box labelled only with a name makes every
option look free. Now guarded.

Underneath, veil 0.10.0: a node can now join a network it finds, not only find
it.

## [0.13.12] — 2026-08-30

An audit release: nine confirmed high findings from report18, and the guards
that let them through.

Built on veil [v0.8.5](https://github.com/veilnetwork/veil/releases/tag/v0.8.5)
and hidden-volume
[v2.0.6](https://github.com/veilnetwork/hidden-volume/releases/tag/v2.0.6),
with the Windows and Linux engines at `engine-2026.08.29.9`.

**Nothing acts as an identity the app has already left.** One shape, found in
six places, all of them across the same boundary: a request or a screen or a
service starts under identity A, awaits something, and finishes after the app
has moved to B.

* The local API handler captures its token list once, so it keeps
  authenticating A after a switch — that is deliberate, and it is why every
  callback must ask whether the app has moved. Twelve did. `setWebhook` did
  not, and it pointed B's event feed — sender ids, message previews — at a URL
  A's bearer chose. Nor did the five group-call callbacks (A's bearer could
  start a call as B and read B's participants), nor five reads that answered
  with B's node id, B's invite, B's webhook URL and B's live call.
* Both chat screens capture their storage and messaging pipeline on open, with
  a comment saying why — and twenty places did not use them. Three run after a
  FILE PICKER, the longest await in the app: bytes chosen under A were sent
  through B.
* The managed-node registry published A's hosts, users and TOFU host-key
  fingerprints into B's live state, and from there into B's container.
* Folder sync published A's pairs into B's state and handed them to B's
  scheduler, which is one watcher event away from uploading A's local files
  into B's cloud.

**A call ends when the call ends.** Both call services already re-checked after
their awaits — and every one of those checks passed after teardown, because
teardown cancelled the timers, released the global call slot, and left the call
itself in place for the continuation to find. So an offer, an answer, a
heartbeat and a microphone could all start from a service whose identity was
gone and whose slot already belonged to its successor. Teardown now clears the
call and nothing publishes after it. On Android, enabling screen share stops
the camera first, and a hangup landing in that gap found nothing to stop —
capture then started on the far side of the boundary the hangup drew.

**Three guards were green while all of this was true**, and each for the same
kind of reason: they enumerated instead of deriving. The API guard listed eight
callbacks by hand, so a ninth was unbound by omission. The chat guard counted
the exact string `ref.read(...)` and never saw the twenty that `dart format`
wraps across two lines. All of them now read the source and ask a question of
every entry, and the two deliberate exceptions carry their reason rather than
just their name.

**CI runs by itself now.** Until today the first thing that looked at an xVeil
commit was the tag built from it: `analyze` and the test suite lived only in
the release workflow. The reason was an Actions-minutes budget that does not
apply to a public repository. All three projects now gate every push, and each
carries a check that its triggers name a branch that exists — veil's full CI
had been dispatch-only since May, and hidden-volume's per-push gate was aimed
at `master` on a repository whose default branch is `main`, so it had never
once run.

## [0.13.11] — 2026-08-30

Windows on ARM, natively.

Built on veil [v0.8.4](https://github.com/veilnetwork/veil/releases/tag/v0.8.4)
and hidden-volume
[v2.0.5](https://github.com/veilnetwork/hidden-volume/releases/tag/v2.0.5), with
the Windows and Linux engines at `engine-2026.08.29.9`.

**`xveil-windows-arm64.zip`.** An ARM64 Windows machine has until now run the
x64 bundle under emulation. This one is native: seventeen binaries, every one
of them ARM64, checked by reading the machine field of each rather than by
trusting the file name.

**The reason 0.13.10 gave for this being impossible was wrong.** It said
Flutter publishes no arm64 desktop SDK archive and `flutter build windows`
takes no `--target-platform`. Both are true; neither was the obstacle. A probe
on an arm64 Windows runner installed the SDK from git and built until it hit
something else entirely — the same native staging the x64 leg does for itself.
The wall was a host, exactly as it had been on Linux. Three things actually
stood in the way, and each is worth naming because none was where the reason
pointed:

* **The output directory.** `builder.py` spelled `build/windows/x64` outright.
  Flutter names that directory after the machine it built on, so on arm64 every
  check after the build looked in a directory that does not exist and reported
  "no engine in the bundle" about a bundle that was never there.

* **One dependency line.** Six crates in veil take `pqcrypto-falcon` with
  `default-features = false`; one took the defaults, and cargo unifies features
  across the graph, so that single line turned `avx2` and `neon` on for the
  whole workspace. pqclean's aarch64 sources are written for GCC/Clang and MSVC
  rejects them outright. Narrowed per target rather than switched off
  everywhere: nothing changes for x86_64 or for arm64 Linux.

* **BoringSSL has no assembly route here.** Its CMake sends Windows x64 down
  the NASM branch and Windows ARM64 down a generic one, where cl.exe is handed
  GNU-syntax `.S` files and assembles none of them. The crate that knows the
  answer — `OPENSSL_NO_ASM` — returns before reaching it on any *native* build,
  which on x64 costs nothing and here was the whole problem. Answered from
  outside with a target-scoped toolchain file. The cost, stated rather than
  hidden: AES and GCM use BoringSSL's portable C on this bundle alone. Slower
  than the x64 bundle's assembly, faster than the whole x64 bundle emulated.

**A bundle's binaries must be the machine it claims.** The first native arm64
build shipped an x64 `vcruntime140_1.dll`. That file carries exception-handling
helpers that exist only on x64, nothing in an ARM64 bundle imports it, and the
redistributable ships an x64 copy of it under the `arm64` directory anyway. The
copy step selected by directory and the check demanded all three runtime DLLs
unconditionally — "every binary here imports it", true on x64, false here — so
both agreed and an x64 binary rode along. Both halves now ask the artefact: the
copy filters by the machine field of the file itself, and the check walks the
finished bundle and fails on any PE of the wrong architecture, on a referenced
runtime DLL that is missing, and on a runtime DLL that nothing references.

**Still not native:** nothing. This completes the desktop set — x64 and ARM64
on both Windows and Linux, plus a musl bundle for Alpine.

## [0.13.10] — 2026-08-29

Sound on Windows, an output menu that is actually drawn, and two bundles
that did not exist: Alpine and Linux on ARM.

Built on veil [v0.8.4](https://github.com/veilnetwork/veil/releases/tag/v0.8.4)
and hidden-volume
[v2.0.5](https://github.com/veilnetwork/hidden-volume/releases/tag/v2.0.5), with
the Windows and Linux engines both at `engine-2026.08.29.9` — the first release
where they are built from one veil commit.

**Windows calls are heard.** The cause was not a broken device or a dead
stream. Windows keeps TWO defaults for audio output, and they are routinely
different devices:

| role | device on the machine that reported silence |
| --- | --- |
| `eConsole` / `eMultimedia` | headphones (RSQ-319) |
| `eCommunications` | speakers (2- ME6S) |

The engine asked for the communications default. On paper that is the right
answer — it is the role Windows names for calls — and in practice it is the
wrong one: almost nobody sets that role deliberately, so Windows fills it with
whatever it likes, and the call comes out of a device nobody is wearing.

Nothing looked broken from inside, which is why this took as long as it did:
the module reported playing, packets arrived and decoded with zero loss and
zero concealment, the levels were healthy. Every counter green, and silence,
because the sound was going somewhere else. The plain default is now what a
call plays into, with the communications default kept as a fallback.

**The output picker is drawn.** 0.13.9 announced this and shipped a menu that
did not contain it. The plumbing was all there — the engine listed outputs, the
overlay routed a chosen output to the engine, the row even had an icon — and
the sheet filtered cameras, microphones, screens and windows out of the list it
was handed and dropped everything else on the floor. So the audio tab offered
microphones and no way to choose an output at all, on exactly the machines that
have four of them plugged in. The section is now drawn, above the microphones,
and a test written over every device kind rather than a list of kinds fails
until each one is reachable.

**Two Windows audio fixes that were proven but never released.** Between the
engine 0.13.9 pinned and this one: the device list came back empty because it
was asked from a thread other than the one that created the audio module, and
the microphone was never selected at all. Both were measured on a live Windows
machine with a hand-installed engine. This is the release that carries them.

**xVeil runs on Alpine.** A `musl` bundle, `xveil-linux-x64-musl.tar.gz`. The
glibc bundle cannot run there — musl has no `libc.so.6` and no symbol
versioning — and the gap turned out to be small enough to close honestly rather
than argue about: two locale-aware parsers and a handful of `_FORTIFY_SOURCE`
entry points musl does not implement, answered by a small compatibility library
shipped inside the bundle. The bundle starts itself in CI on Alpine before it
is allowed out. A tray icon needs `libayatana-appindicator` and
`libdbusmenu-gtk3`; without them the app runs, just without an icon.

**Linux on ARM64.** `xveil-linux-arm64.tar.gz`, a native bundle. The previous
release said this was not possible because Flutter publishes no arm64 desktop
SDK archive. That was too wide a claim: there is no archive, but the SDK
installs from git and builds arm64 on an arm64 host, which is what this leg
does. Windows on ARM is still waiting — there `flutter build windows` has no
target-platform switch to offer, and the engine DLL sits published and unused.

## [0.13.9] — 2026-08-29

A call can finally be told where to come out of.

Built on veil [v0.8.4](https://github.com/veilnetwork/veil/releases/tag/v0.8.4)
and hidden-volume
[v2.0.5](https://github.com/veilnetwork/hidden-volume/releases/tag/v2.0.5), with
the Windows engine at `engine-2026.08.29.3` and the Linux engine at
`engine-2026.08.29.4`.

**An audio output picker.** The call sheet offered a microphone and a camera
and no way to choose where the call is heard. That was not only a missing menu:
nothing in the app ever selected an output, so on a desktop where nobody had
chosen one by hand, playout started against whatever the engine defaulted to —
and on Windows that is no device at all. The engine has been able to list and
select outputs all along; every layer between was missing. The choice is
remembered by label and restored next time, exactly as the microphone is.

On Android the output choice is earpiece/speaker and stays where it was, in the
call sheet's own routing.

**Known:** playout on Windows still needs proving. This build carries the
picker and the engine's report of what each playout call answered, which is how
the remaining cause will be named rather than guessed at.

**Not in this release, and not for want of trying:** native arm64 bundles for
Windows and Linux. Our half is ready — both engines are built and published,
and the workflow takes an architecture in three lines — but Flutter ships no
arm64 desktop SDK. Every release on every channel in Flutter's own index is
x64, for both platforms. Windows on ARM runs the x64 bundle under emulation
meanwhile.

## [0.13.8] — 2026-08-29

Calls on Windows: the app no longer dies when one is answered, a call nobody
is making no longer rings, and the microphone works. Playout is still being
chased — this release carries the instrumentation that will name it.

Built on veil [v0.8.4](https://github.com/veilnetwork/veil/releases/tag/v0.8.4)
and hidden-volume
[v2.0.5](https://github.com/veilnetwork/hidden-volume/releases/tag/v2.0.5), with
the Windows call engine at `engine-2026.08.29.3`.

**Answering a call killed the app.** WebRTC has two Windows audio device
modules and they want opposite COM apartments; the default one asks for STA and
turns a mismatch into a fatal check. The process has an MTA it cannot not have,
and a thread that touches COM without initialising joins it implicitly — so
asking the calling thread and hoping could not work. The engine now builds the
module on a thread of its own that no apartment has claimed, and drives it from
that same thread.

**A call nobody was making rang.** Offers carried no timestamp, so a callee had
no age to judge, and the freshness gate that did exist guarded the lane where
one of your own devices forwards a ring — while a durable re-drive arrives on
the direct one. A crashed or missed call left its offer in the mailbox and the
next drain delivered it intact, hours later. Offers are stamped now and one
gate serves both lanes. An offer from a peer too old to stamp is still
admitted, and said out loud, rather than refused.

**Android ships three ABIs again.** armeabi-v7a and x86_64 return alongside
arm64-v8a: both were held back because they could not carry the call engine,
and both now carry it, together with the speech-to-text wrapper that was also
arm64-only. Every library in every APK is checked against its own architecture
rather than the folder it sits in.

**Known, not fixed here:** audio playout on Windows does not start, so a call
carries your voice and not theirs. The engine in this release reports what it
was asked for and what each playout call answered, which the previous builds
discarded in silence. The call UI also has no audio-output picker — the engine
now chooses the communications default itself.

## [0.13.7] — 2026-08-28

Answering a call on Windows killed the app. This is the fix, and it is the
only thing in this release.

Built on veil [v0.8.4](https://github.com/veilnetwork/veil/releases/tag/v0.8.4)
and hidden-volume
[v2.0.5](https://github.com/veilnetwork/hidden-volume/releases/tag/v2.0.5),
with the Windows call engine rebuilt as `engine-2026.08.28.2`.

**The call engine took the apartment of whatever thread called it.** COM on
Windows is configured per thread, permanently, and the camera backend
initialised it on the first thread that ever touched a camera — an internal
call arriving on whatever thread the app happened to use. WebRTC's Windows
audio device module then asked for the opposite model on that same thread and
treated the mismatch as fatal rather than as an error to report, so the process
died before a single frame:

    Invalid COM thread model change (MTA->STA)

Whoever ran first won the apartment, which is why the caller survived and the
answering side did not — reported on Windows 11 with 0.13.4, phone to desktop.

Every apartment the engine sets up now belongs to a thread it started itself,
and the camera's reader is opened, read and released on that one thread instead
of being created on a borrowed one. If something else ever claims the caller's
apartment anyway, the engine now refuses to build the audio device and says so:
a call without a microphone beats an app that disappears.

## [0.13.6] — 2026-08-28

Mail deposited for an offline peer now arrives. The defect was in the network
library and is fixed in veil v0.8.4; the production relays were upgraded before
this was cut, and the fix was confirmed live on stand nodes against them.

Built on veil [v0.8.4](https://github.com/veilnetwork/veil/releases/tag/v0.8.4)
and hidden-volume
[v2.0.5](https://github.com/veilnetwork/hidden-volume/releases/tag/v2.0.5).

**Every mailbox answer that carried mail was dropped in transit.** A sealed
introduce crosses two cells — one on the way to the rendezvous, one down the
receiver's own circuit — and only the first was ever checked. When circuits
began choosing their own cell size on 2026-08-20, everything between about 2 KB
and 8 KB started being accepted by the sender, routed, and discarded by the
last relay. An empty answer is a couple of bytes and always arrived, so the
mailbox looked healthy from every angle except delivery.

Measured on the production network the same day: a contact request deposited
for an offline computer was answered by the relay 58 times over two hours and
not once reached it, so the blob was never acknowledged and the relay kept
re-serving it. After the upgrade that same envelope was delivered and
acknowledged within a minute.

Nothing in the app changed. If you are running 0.13.5 the mail reaches you as
soon as the relays are current — this release exists so the client carries the
same fix when it is the one answering.

## [0.13.5] — 2026-08-28

A friend request could not be sent. Two defects, both found by reproducing it
on stand nodes against the production seeds, and the fix confirmed there before
this was cut.

Built on veil [v0.8.3](https://github.com/veilnetwork/veil/releases/tag/v0.8.3)
and hidden-volume
[v2.0.5](https://github.com/veilnetwork/hidden-volume/releases/tag/v2.0.5).

**The request went nowhere and said it was sent.** Sending a contact request
starts two legs — a deposit at the recipient's relay and a live send — and both
outcomes were thrown away. So a request that reached neither still left the
contact marked as pending, which reads as "sent", while nothing was on the wire
and nothing anywhere said otherwise: in a release build the diagnostic trace is
compiled out. This is also the one send with no retry behind it, so the silence
was permanent until somebody asked again by hand. The deposit now reports
whether it landed, and the request is refused rather than quietly accepted when
it did not.

**Why it did not land** is fixed in veil v0.8.3: a recursive DHT query was
being sent to peers that had opted out of serving DHT — a phone opts out by
default, and behind one NAT it is the desktop's nearest session peer, so it and
its twin exhausted the query budget before a seed was asked. Sealing an
envelope needs the recipient's instance registry; the registry "did not
resolve" while the record sat on all three seeds the whole time.

Also in: the deniable-storage library gained a Windows ARM64 build, and its
public-API gate learned to see `unsafe fn`.

## [0.13.4] — 2026-08-28

An audit release. The report17 pass closed every numbered finding across the
three repositories, and then a second pass removed each fix and required its
own test to fail — which is how the three holes below were found, none of them
by reading the code.

Built on veil [v0.8.2](https://github.com/veilnetwork/veil/releases/tag/v0.8.2)
and hidden-volume
[v2.0.4](https://github.com/veilnetwork/hidden-volume/releases/tag/v2.0.4).

**Work started under one identity no longer finishes under another.** A
translation, a folder-sync pass, a node-registry mutation and a sticker edit
each captured the storage they were asked for and refuse to publish or write
into whoever is open now. The reading of a message under identity A could
otherwise land in B's storage, where it stayed after the lock.

**An alert is answerable only by whoever posted it**, and a lock that could
not finish no longer reports success: the legs that did not confirm are named
back to the caller rather than summarised into `ok`.

**Onboarding fails closed.** Where the native phrase generator is unavailable
the app refuses to create an identity instead of minting one from a weak
fallback that could never be recovered from.

**A rename refused for want of the permission says so.** It used to answer
"could not update the community, check the network and try again" — advice
that cannot be followed, because the network is not what refuses. The refusal
is read from the same ACL that decides whether to offer the button at all.

**Windows.** 0.13.0 did not start there: the node's config is amended line by
line and a Windows path in a TOML basic string made `C:\Users` an escape
sequence. Every amended value is now rendered rather than interpolated.

**The transport's reassembly table counts bytes, not just sets.** It bounded
how MANY payloads could be half-arrived and not how large they could be — 64
sets of 65535 fragments, held for the whole TTL, from frames anybody can
forge.

Under the release: the deniable-storage library gained a Windows ARM64 build,
its public-API gate learned to see `unsafe fn` (four entry points had left the
snapshot silently), and veil's lockfiles moved off a yanked chacha20.

## [0.13.3] — 2026-08-26

Failover, proven on the phone: the VPN left through one server, that server was
stopped, and the next request left through the other. Everything below is what
stood between those two facts.

Built on veil [v0.8.1](https://github.com/veilnetwork/veil/releases/tag/v0.8.1)
and hidden-volume `3f07ac8f`, which is v2.0.3 plus a test and a doc note: the
shipped library is v2.0.3.

veil v0.8.1 exists because of this release: the exit allowlist landed after
v0.8.0 was cut, so two servers both answering `veil-cli 0.8.0` could differ on
whether their exit checks who it carries. **Upgrading a server that runs an
exit is a compatibility step**: admission is now enforced, and an exit
configured before allowlists existed names nobody, which reads as "refuse
everyone". Give every enabled exit its `allowed_node_ids` first. Nodes that do
not enable the exit are unaffected — checked on the production seeds, which
carry no `[proxy.exit]` section at all.

### Composing the node config is idempotent again

`EmbeddedNode.withProxy` returned the config untouched whenever it already
carried a `[proxy.` table. Stale tables are now replaced instead: for the
embedded node this app is the AUTHOR of the config, so a `[proxy.…]` table it
finds is last boot's answer to a question the user has since answered
differently.

**Correction to an earlier claim.** This entry first said the guard fired on
every compose and left the routing screen inert. That was wrong, and measuring
settled it: a default config serializes to `[global] [transport]
[transport.rotation] [transport.tls_fingerprint] [Identity] [mobile]` and no
`[proxy.…]` at all, because `ProxyConfig` is skipped when default. The guard did
not fire, and routing did reach the node. The one exit candidate that prompted
the change came from the VPN's own pinned chain — the section below.

### The row that says which exit you leave through said nothing

It rendered `0 + запасных: exit-host`. The generated localization signature
sorts placeholders alphabetically — `(fallbacks, primary)` — while the sentence
reads `{primary} + запасных: {fallbacks}`, and both call sites passed them the
other way round. Two positional arguments of the same type swap without a word
from the analyzer. It is the only message in the app with more than one
placeholder, and both of its uses were wrong.

The same row was silent about a second thing: with **Автосмена oproxy** off the
plan cuts the chain to its first exit, so a two-exit chain ran on one while the
row promised a spare. It now says the spares are off.

### The VPN could not start again after being stopped

The packet engine keeps one tunnel slot. A start that finds it occupied answers
`VEIL_ERR_REENTRANT`, which the app showed as "the previous run's tunnel is
still closing, try again in a moment" — advice that assumes the slot is
draining. It was not: on a phone, every start for five minutes was refused with
that sentence, and only killing the app cleared it. `stop()` had asked the
engine to stop, kept the refusal in a local, and then returned the platform's
state bare — so a stuck engine was recorded nowhere. An occupied slot is now
cleared and the start tried once more.

### The app's own links were not links

A chat body turned only `https?://` into something tappable, so every `veil:`
URI the app itself mints — a contact invite, a share of working entry nodes, a
device link — arrived as flat text. Tapping was not offered; had it been, the
handler hands URLs to the system, and nothing installed answers `veil:`.

Now they are links, and a tap redeems them **in the app**: an invite adds the
contact and opens the chat, an entry-node share adds the nodes and says how
many actually landed. A device link is recognised and deliberately NOT applied
— it joins a device to an identity, one that arrives in a message is somebody
else's, and a tap is not consent; the dialog says so and offers the Devices
screen. `veil-cloud:` references and space-recommendation cards are untouched.

### Re-attaching a server whose records you lost

Restore an identity from a phrase with no second device to replicate from, and
the app has no record of your servers. The read-only inventory could read a
node id back but never asked whether the machine was an exit, so a re-attached
server never joined the routing catalog — the only way in was a full deployment
over a working machine, rewriting its listeners and config.

The inventory now also reports the exit and its allowlist, read from the config
file (`veil-cli config get proxy.exit.enabled` answers `unknown config key`),
and an inventoried exit joins the catalog through the deployment's own
decision. It also warns when the exit admits nobody — the shape of every server
deployed before allowlists existed, which carries traffic today and will refuse
every stream once its node is updated.

## [0.13.2] — 2026-08-26

Everything here came out of running the thing: a node installed on a second
server from the phone, a VPN pointed at it, and the failures met on the way.

Built on veil `0ce0acd2` — [v0.8.0](https://github.com/veilnetwork/veil/releases/tag/v0.8.0)
plus three commits, two of them below — and hidden-volume `3f07ac8f`, which is
v2.0.3 plus a test and a doc note: the shipped library is v2.0.3.

### An exit now knows whose traffic it carries

A node with the exit switch on served **every peer that could reach it**. There
was no allowlist and no way to add one, so anyone who turned it on was running
an open proxy under their own address without having agreed to it.

`[proxy.exit]` gains `allowed_node_ids` and `allow_all`, and **an empty list
means nobody**. An exit that is enabled and names neither stays closed and says
so at startup. **If you run an exit today, it will carry nobody after this
update until you say who** — the deployment screen now writes your device in
automatically, and the startup line tells an operator who upgrades by hand.

### Fixed

- **Deploying over SSH always failed, after installing the binaries.** The
  staging hardening left the scratch directory unreachable to the unprivileged
  account the config steps run as, and `veil-cli` cannot tell "not there" from
  "not allowed to look" — so it reported a file that was sitting right there as
  MISSING, and the run ended with the binaries installed and no node running.

- **An update could replace the node's identity, silently.** The step that
  chooses between keeping the identity and minting a new one looked for one
  spelling of the config's identity section; veil accepts and deliberately
  preserves the other. A node whose config used it read as "no identity here",
  and an update took the node's id and every relationship hanging off it.

- **Re-deploying added listeners instead of replacing them**, because the
  filter that selects them to remove was written for decimal ids and they are
  printed in hex, so the loop deleted nothing and each run appended.

- **The SSH private key was the one secret left in plain sight.** Every other
  secret on those screens is masked; a PEM cannot be, so all four SSH screens
  drew it in a monospace box on routes with no screenshot protection. It is now
  one field that carries the guard with it.

- **The VPN said "choose a valid exit node" when the local address was wrong**,
  which is a different thing to fix, and greyed the button out meanwhile.

- **A refusal from the packet engine said only that it refused.** The engine
  answers with distinct codes — including "a tunnel is still shutting down, try
  again" — and the app discarded them for one English sentence on every screen,
  in every language.

- **An exit registered in the routing catalogue followed the wrong signal**, so
  deploying one without the exit switch added an entry nothing could dial, and
  deploying an exit the ordinary way registered nothing at all.

- **The first-run wait no longer promises a minute.** Measured on a mid-range
  phone: about ten, with every core busy.

- A generated root-privileged script now refuses a configuration its own
  validator rejects, rather than trusting the screen in front of it to have
  asked.

## [0.13.1] — 2026-08-26

Found by installing a node on a real server from the phone and pointing the
phone's VPN at it. Everything here is a defect that run-through hit; each is
fixed and re-proven on the same server.

Built on veil `b6e49906` — [v0.8.0](https://github.com/veilnetwork/veil/releases/tag/v0.8.0)
plus one fix (an IPC config the daemon cannot read is reported as such instead
of as "no reflector") — and hidden-volume `3f07ac8f`, which is v2.0.3 plus a
test and a doc note: the shipped library is v2.0.3.

### Fixed

- **Deploying a node over SSH always failed, after installing the binaries.**
  The staging hardening left the scratch directory 0700 root:root, and the
  config steps below it run as the unprivileged `veil` account, which then
  could not enter the directory at all. `veil-cli` cannot tell "not there" from
  "not allowed to look", so it reported the staged config as MISSING — a
  message that sends you looking for a file that is sitting right there. The
  run aborted with the binaries installed and no node running. The directory
  is now opened to the `veil` group and to nothing else: the obfs4 PSK and the
  TLS key staged beside it stay unreadable to `veil` and to every other account
  on the machine.

- **Re-deploying a server added listeners instead of replacing them.** The step
  that exists to reconcile them selected listener ids with a decimal pattern,
  and `listen list` prints them in hex — so it matched nothing and deleted
  nothing. A second deployment left two obfs4 listeners on the same port, and a
  `tcp://0.0.0.0:9000` inherited from an older install survived every run since.

- **The node id the inventory reports is kept.** "Проверить установку и
  состояние" prints it and the app already had the parser; the screen showed it
  and dropped it, leaving the record at `—` and the operator to hand-copy 64 hex
  characters into the field that decides what their traffic routes through. It
  fills a blank only — a host that was rebuilt or re-pointed cannot take over an
  entry you chose.

- **"Работать в фоне" could lose the switch you just set.** The setting was
  written after the call that starts the foreground service and outside its
  error handling, so a platform refusal — from Android 12 the ordinary answer
  for an app the system does not consider eligible — skipped the write. The
  switch read ON from memory and reverted to OFF later, silently, with the node
  no longer surviving the screen going off.

## [0.13.0] — 2026-08-25

A report audit, and then the first runs of the test suites on Windows and on
aarch64 Linux. Those runs are why the last few entries exist at all.

### Fixed

- **The node's private key sat in a leaked buffer.** `restoreIdentityFromPhrase`
  copies the config into native memory and then neither wiped nor freed it. The
  cleanup block listed the phrase, the directory and the label; `tomlC` was
  added later and never joined them. That config carries
  `[identity] private_key`, and veil's contract for the entry point says in as
  many words that it does NOT zeroize those bytes because the caller owns them.
  The Dart string is collected; the native copy was not.

- **Inline images were read whole and decoded on top.** The guard for this
  asserted each watched file CONTAINS a call carrying `maxBytes`, which one good
  call satisfies — so it stayed green while the same content id was read a
  second time, in the tap-to-open path, with no ceiling. Four more of the same
  in the chat widgets: the gallery, the resolved image and the thumbnail. Every
  one already handled a null result, so the ceiling degrades into the behaviour
  that was there.

- **Every storage RPC retained its own answer.** `Future.any([reply, death])`
  attaches a listener to both futures and cancels neither, so each answered call
  left a listener on the never-completed death future holding the completer that
  carries the reply — a KV value, i.e. plaintext. This was found and fixed in
  the hidden_volume plugin; `WorkerDeath` is a second copy of the same design
  behind `async_kv_log_store` and `worker_multi_space`, and it was not swept
  with the first.

- **The mailbox drain could stall behind one blob.** A record the client has set
  aside occupied the head of an oldest-first queue and the reply budget with it.
  A FETCH may now name what it cannot use yet, and the relay skips those at
  selection rather than after it. Additive in both directions: an empty list is
  byte-for-byte the request that was sent before.

- **A received bundle is copied out a megabyte at a time**, against a receiving
  ceiling that describes this device rather than what the format allows.

- **A received filename is a label, never a path**, and a stalled API response
  loses its connection rather than only its slot.

## [0.12.0] — 2026-08-24

Built on [veil v0.7.0](https://github.com/veilnetwork/veil/releases/tag/v0.7.0),
cut for this release, and
[hidden-volume v2.0.2](https://github.com/veilnetwork/hidden-volume/releases/tag/v2.0.2),
unchanged since 0.11.0 — no public surface moved and `PARAMS_VERSION` stays at
3, so a container written by 0.11.0 opens here with no conversion.

**There IS a wire flag day this time**, and it is the reason for the minor
digit. veil v0.7.0 breaks the wire in three places: a circuit's cells carry a
size negotiated at setup (and that size dropped from 16384 to 2048 bytes), the
hole-punch token is derived from the deployment's PSK instead of being sent,
and the LAN beacon moved to a port of its own. A 0.12.0 client and a 0.11.0
node still speak OVL1, but they cannot share a circuit, cannot punch each
other, and cannot hear each other's beacons. Update the network and the clients
together; a client left behind degrades to relayed paths and loses LAN
discovery.

The release is otherwise about one thing: what an idle phone pays. Every item
below was found by measuring a real device rather than by reading code, and
each names what it was measured against.

### Changed

- **The 6–12 h transport rotation had never applied.** Its guard returned early
  whenever the config already contained `[transport.rotation]`, and the config
  renderer always emits that section — carrying veil's own 1800/3600 defaults,
  the very numbers the helper exists to replace. Measured on the phone:
  sessions to one seed reopened at 37, 27 and 32 minutes, squarely the default
  band. Its three tests had stayed green throughout because all three fed it a
  config WITHOUT the section, the one input production never produces. This
  costs more than bytes: a rotation gracefully closes the recipient's session
  to its rendezvous relay, and a sender's live introduce inside the
  re-registration gap black-holes into the slower mailbox path — which had been
  happening every 30–60 minutes.
- **A 200 ms outbound coalescing window was written, measured, and NOT taken.**
  Framing is the largest remaining per-frame cost now that a circuit cell is
  2048: on one seed link over 599 s, 521 frames carrying 190 B/s of bodies cost
  413 B/s on the wire, about 260 bytes each. A window looked like the answer and
  is not one. veil's window DEFERS a drain rather than accumulating toward one,
  so at an idle rate near 0.5 outbound frames per second the next frame arrives
  after the window has already lapsed and the deferral never fires. The 260
  bytes are the TLS bucket floor, and that is already amortised — 478 B of wire
  against 218 B of body averages about 2.7 frames per bucket, packed by the
  unconditional back-to-back path, which needs no window at all. The helper is
  kept, correct and tested, for traffic dense enough to collect something; it is
  deliberately not wired into the production config chain, and nothing in this
  release changes coalescing behaviour.
- **A device that is provably gone stops costing a burst every half hour.** The
  unresolved-peer backoff ceiling was thirty minutes and turned out to be the
  largest single line in an idle phone's bill: three sibling devices away 25 h,
  26 h and 4.8 days had 274 frames queued for them, and every expiry drove all
  of them — bursts of ~120 sends inside six seconds, about 93% of the phone's
  send events, each a DHT lookup for a device that cannot be sealed for at all.
  The ceiling moves to six hours, which is also how long the frames themselves
  live, so a frame now gets at most one blind re-check inside its own lifetime.
  The ramp is untouched and it is the ramp the ordinary case rides; a returning
  peer is served immediately, because the first authenticated delivery clears
  the backoff outright.
- **The resend ladder now bounds how many retry at once, not only how often.**
  Per-frame exponential backoff saturates, so frames queued together come due
  together: measured against three offline contacts over 38 minutes, 55 bursts
  of which four carried 1100–1600 sends inside 6–7 seconds — about 175 sends
  per second — while the ticks between them ran at three sends per minute. The
  bursts were ~95% of all attempts, and on the seed side the same thing reads
  as 47–52 recursive queries per second against a single key. Each frame's
  delay now carries a deterministic offset derived from its id. The offset
  subtracts rather than adds, so a frame can only retry earlier than the ladder
  promises, never later.
- **A conversation with nothing to reconcile asks less often.** The gap-fill
  beacon had one reason to slow down — nobody answered — and none for nothing
  happened. Since a peer answering an empty beacon sends one back, two idle
  conversations pinned each other at a beacon every 20 s in each direction for
  as long as both stayed online, to say that nothing had changed: 0.1 frames/s
  per idle contact against a whole-node floor of ~2.4 frames/s, so the 5–6
  contacts this is sized for would have been a quarter of everything the node
  sends. A second streak now counts beacons that would restate the last one
  verbatim, and the longer streak sets the cadence. A conversation awaiting a
  hole is never quiet, however unchanged its beacon looks.

### Added

- **The headless daemon can see its own diagnostics.** Its whole purpose is
  unattended bots and server integrations, and it had no way to answer "why did
  that not send" in any build: `devLog` writes where a captured stdout cannot
  see it, the ring buffer behind it is exposed only through a debug hook the
  daemon does not have, and the documented escape hatch could not be built for
  this target at all. `XVEIL_LOG_STDOUT=1` now echoes each line, read inside
  the existing compile-time gate — so in a release build the branch is
  eliminated, the variable is never consulted, and no node-id-bearing string is
  ever constructed. It is deliberately not a runtime switch on the gate itself,
  which is the obvious change and the wrong one.

### Fixed

- A dialog's controller must outlive the dialog rather than the caller; the
  last eight dialog controllers were given owners, and two that were sleeping
  were woken.
- The stdout echo carried no timestamp.
- Release notes must match the tag rather than the first attempt.

## [0.11.0] — 2026-08-19

Built on [veil v0.6.0](https://github.com/veilnetwork/veil/releases/tag/v0.6.0)
and [hidden-volume v2.0.2](https://github.com/veilnetwork/hidden-volume/releases/tag/v2.0.2),
both cut for this release.

veil's minor digit moves because its wire gained a capability bit and its FFI
gained entry points; hidden-volume's is a patch, and deliberately so — no
public surface moved and `PARAMS_VERSION` stays at 3, so a container written by
the version 0.10.0 shipped opens here with no conversion. Its patch digit is
at .2 rather than .1 because v2.0.1 shipped one accidental `pub` and a stale
API-surface snapshot; v2.0.2 narrows the item back and changes nothing a
container or this app can observe.

There is no wire flag day this time. A 0.11.0 node and a 0.10.0 node exchange
frames normally; the new capability bit is expressed as a REFUSAL
(`NO_DHT_SERVICE`), so a peer that predates it advertises nothing and is read
as willing, and a mixed network keeps behaving exactly as it did.

**This is the release in which an identity stops being one device.** One
recovery phrase now stands for a person, not for an installation: a second
device links to the first, gets a key of its own under the same master, and
from then on both are the same correspondent to everyone else. That took most
of the work here — and most of the defects, because the same mistake kept
reappearing in different clothes. Ten times, a question about a DEVICE was
asked of an IDENTITY: the group fanout resolved a member to one device, the
mailbox addressed the person and delivered to whoever answered first, the
content server checked a device's key against the identity's name, the sender
paired the wrong instance. Each looked like its own bug. They were one.

### Added

- **A second device, linked from a phrase.** Linking amends a signed identity
  document that names every device key; a device that holds nothing can be
  named into a family and adopt the document that names it. A linked device
  receives the FULL history that predates it — proven end to end on three
  devices, 25 of 25 messages identical — and both directions converge, not
  just the new one.
- **Revocation, with tombstones.** Removing a device retires its key from the
  document and leaves a marker that survives a merge, so an older copy of the
  document cannot quietly resurrect it. Verified against a live revoked
  device rather than against a fixture.
- **Calls ring every device.** The call signal is relayed to all of them and
  the caller follows the call to whichever one answers.
- **Disappearing messages, by two different clocks.** They are not the same
  promise and the interface does not pretend they are.

  The first is by POST TIME: a window (1, 5, 30, 60 minutes, or your own)
  after which the message is deleted on every device that has it. Every peer
  computes the same deadline from the same signed setting, so it is a
  guarantee. It works in one-to-one chats, in groups and in channels.

  The second is by READ TIME: a window that starts when a device first SHOWS
  the message. It HIDES rather than deletes — in a channel the log keeps the
  post, the interface stops offering it — and it is decided by the receiving
  device, which may simply not do it. It is a courtesy, and it is described as
  one. Groups and channels get both: a policy the owner signs, and a personal
  ceiling any member can set for themselves; the shorter of the two wins.
- **A choice about serving the DHT for other people.** An idle client was
  measured receiving 13.6 KB/s, of which 85% was work done for strangers —
  storing their records, answering their lookups, being a hop of their walks —
  while its own application traffic was three bytes per second. On a phone
  that is 5 GB a day.

  Phones now advertise that they are not candidates for that work; desktops
  still are; there is a switch in the network screen either way, and the
  answer is per identity. Declining does NOT hide the device or make it
  unreachable: it stays in everyone's routing table, still publishes its own
  records, still resolves others, still receives mail. What stops is unpaid
  work. Refusing the work locally had already been tried and measured to
  change the traffic by nothing at all — the bytes cross the network before
  any local decision happens — so the only lever is to stop being CHOSEN.
- **Android offers the battery exemption at start-up, once, and takes no for
  an answer.** Without that exemption the node loses every session as soon as
  the screen goes off — measured, and it is not Doze: it happens well before
  deep idle, so it is the background network restriction attached to the
  battery whitelist. Someone who declines gets a working app that receives
  nothing while it is in a pocket, which is a legitimate choice as long as it
  is an informed one.
- **A testnet, and one rule for which network a build talks to.** Debug builds
  reach the testnet, release builds reach production, and `XVEIL_NETWORK`
  overrides both. Development traffic used to land in production silently:
  veil hands `debug_assertions` the production seed list, and no build path
  passed a seed feature in debug.
- **Mailbox slices.** A blob too large for one FETCH is announced by the relay
  and collected in windows by the client, which is what a multi-device envelope
  needs — one envelope per device stopped fitting at three devices, and the
  answer was to cut the reply, not the payload.

### Security

- **h2 past RUSTSEC-2026-0258.** "Unbounded empty DATA frames", published two
  days before this release and fixed in 0.4.16. It reaches the app through the
  DNS resolver in the node's own bootstrap, so it is linked into the native
  library on every platform here, not only into the update check. Caught by
  `cargo audit`, which is a step of a gate that had been failing at its first
  step since 14 August and therefore had not run in five days.
- **The production obfs4 pre-shared key was in the source of a public
  repository.** It was generated on 2026-06-18 and pasted into
  `test/node_provisioner_test.dart` the next day as a fixture, where nothing
  needed it to be real — the tests assert that a valid base64 string survives
  validation and reaches the generated provisioning script, and any 44
  characters would have done. It is replaced by base64 of a sentence that says
  what it is, and a guard now refuses any source file that contains the bytes
  of the bundled key.

  **It is not being rotated, and that deserves stating plainly.** The same key
  ships INSIDE every release artifact — the release job asserts that it does,
  because without it the app reaches no bootstrap peer at all — so anyone who
  downloads xVeil already holds it. A network PSK distributed with the client
  is not a secret against anyone willing to install the app; it is a secret
  against someone who has not bothered. Rotating restores only that second
  property, and costs every installed client its network until it updates.
  What it really says is that this PSK is a poor place to put the
  unrecognisability of the transport, and that belongs to the secret-channel
  work rather than to a key change.

### Fixed

- **The Windows bundle now carries the Visual C++ runtime it needs.**
  `MSVCP140.dll`, `VCRUNTIME140.dll` and `VCRUNTIME140_1.dll` were absent from
  the zip and every binary in it imports them, `xveil.exe` included — Flutter's
  Windows template copies none of them, so a Windows without the Visual C++
  Redistributable could not start the app at all. This was prepared as 0.10.1,
  which was never published; the fix reaches a release here for the first time.
  The gate asserts the three files are IN THE BUNDLE rather than asking whether
  the machine can resolve them, because every machine that built or tested this
  app had the redistributable installed, the CI runner included.
- **One stuck deposit no longer freezes every other one.** The deposit slot was
  a single lock held across an `await` with no deadline, so one mailbox PUT
  that never returned wedged all outgoing mail indefinitely.
- **A cleared history no longer silences a correspondent forever.** Clearing
  set a per-author ceiling on the message number with no expiry, so once that
  peer's counter reset, everything they sent afterwards was dropped in silence.
- **Compaction no longer waits on a lock it holds itself.** The shutdown chain
  was protected against exceptions but not against hangs.
- **A device that has been offline too long can still be deposited to**, and an
  unresolvable sender is retried rather than destroyed.
- **A relayed call offer survives ordinary clock skew.**
- **The APK freshness gate asks only about the ABIs that actually ship**, so a
  correct build stops being blocked by a leftover it does not use.

### Changed

- The disappearing-window presets are expressed in minutes, and a custom value
  is accepted.
- The owner actions of a group moved into a menu.
- Content served to your own devices no longer requires a contact grant — a
  device of yours is not a stranger asking for a file.

## [0.10.1] — 2026-08-13 (prepared, never published)

This version was cut as a Windows-only fix and no artifacts were ever
released under it. The fix it describes ships in 0.11.0.


Built on the same [veil v0.5.2](https://github.com/veilnetwork/veil/releases/tag/v0.5.2)
and [hidden-volume v2.0.0](https://github.com/veilnetwork/hidden-volume/releases/tag/v2.0.0)
as 0.10.0. Windows only — the Android and Linux artifacts are unchanged in
behaviour, and there is no reason to reinstall those.

### Fixed

- **The Windows bundle now carries the Visual C++ runtime it needs.**
  `MSVCP140.dll`, `VCRUNTIME140.dll` and `VCRUNTIME140_1.dll` were absent from
  the zip, and all fourteen binaries in it import them, `xveil.exe` included —
  Flutter's Windows template copies none of them. A Windows without the Visual
  C++ Redistributable therefore could not start the app at all.

  It went unnoticed because every machine that had built or tested this app had
  the redistributable installed, the CI runner included. That is also why the
  new gate asserts the three files are **in the bundle** rather than asking
  whether the machine can resolve them: a check that consults the runner passes
  here and ships the same broken zip.

  Anyone holding the 0.10.0 zip can either take this one or install the
  Microsoft Visual C++ Redistributable (x64); both fix it.

  **This was found while investigating a startup report, and it is not what
  that report was.** The dialog there named `hidden_volume_plugin.dll`, and the
  import table of `xveil.exe` rules the runtime out as the cause: the loader
  walks that table in order, `connectivity_plus_plugin.dll` sits ahead of
  `hidden_volume_plugin.dll`, and both need the runtime equally — so a missing
  runtime, or a launch with no sibling DLLs present at all, would have named
  the earlier file. Three DLLs resolving and the fourth not means that one file
  specifically was not there, which points at extraction or at antivirus
  quarantine of an unsigned binary, not at the bundle's contents. That report
  is still open.

## [0.10.0] — 2026-08-13

Built on [veil v0.5.2](https://github.com/veilnetwork/veil/releases/tag/v0.5.2)
and [hidden-volume v2.0.0](https://github.com/veilnetwork/hidden-volume/releases/tag/v2.0.0).

hidden-volume's major bump is about ITS public API, not about the container
on disk: `PARAMS_VERSION` stays at 3 and a container written by the version
v0.9.1 shipped opens here with no conversion and no tool. What a 2.0 costs is
the other direction — a container this app writes can be refused by an older
build — so a downgrade to v0.9.1 is not a supported move. See that release's
own entry for the two changes that cause it.

**veil v0.5.1 is a flag day for the NETWORK, and that is the sharper one.** A
node built from it cannot exchange a single frame with one built from the
v0.4.2 the previous release named — the wire header's version byte moved and
the check is exact equality, so an older peer is refused before it can identify
itself. Every node has to be rolled together: clients, relays and the seed
fleet. Auto-update is deliberately not opened to the 0.4.x line, so nothing
upgrades itself into a partition while the roll is half done.

It is also the release in which **Windows stops being hollow**. The v0.9.1
bundle shipped a `veilclient_ffi.dll` that exported nothing at all, so the app
on Windows had no way to reach the network; it now exports 131 entry points,
measured on the built artifact rather than inferred from a green build.

All three call engines are now built and pinned to a GitHub Release
(`ENGINE_RELEASE: engine-2026.08.13`), whose assets never expire and download
with no credential — the run-artifact route they used before needed a token
and would have gone dead in October. What remains before publishing is in the
release checklist at the bottom of this entry.

### Security

- **Declining the shared seed nodes now holds from the first packet.** Someone
  who turns that off at onboarding was still contacting all four production
  seed hosts once per start, on every launch, on the app and on the headless
  daemon alike.

  The setting was correct everywhere it could be seen. It reaches the node
  config the app composes, which carries `builtin_seed_policy = "never"` — but
  that is the SECOND config the node reads. The deniable boot starts the node
  from a stub built inside the veil library, and `veil_node_start_deferred`
  takes no config at all, so nothing on this side could reach it. That stub
  carried veil's default policy, whose condition is "no peers configured" —
  exactly what a stub is — so the node spliced in its compiled-in seed list and
  opened connectors to it, seconds before the answer arrived.

  Fixed in veil: the stub now boots refusing the compiled-in seeds, so a
  deferred boot reaches nothing and the network arrives with the config that
  was asked about. Nothing changes for someone who KEEPS the seeds — applying
  the real config is a full reload, and veil re-runs its bootstrap against it.
  This app cannot observe the stub at runtime, so the guard against it coming
  back with a submodule bump reads the veil source directly
  (`test/bundled_seeds_match_builtin_test.dart`).

- **A shipped build no longer runs on the in-memory fake store.** When the
  hidden-volume library failed to load, the app carried on: every non-empty
  password opened the SAME unencrypted space and nothing survived the process.
  The FATAL banner announcing it goes through `devLog`, which is compiled out
  of a product build — so the degradation was silent exactly where it mattered,
  and a user would have written down a recovery phrase for a container that did
  not exist. Release and profile builds now refuse to start.
- **Folder sync can no longer write outside the folder you chose.** Mirror
  paths are built from cloud item names, any linked device can create an item,
  and the path was plain string concatenation — so a name like
  `../../.ssh/authorized_keys` landed atomically on whatever it hit.
- **The local API is exclusive and bounded.** `shared: true` is SO_REUSEPORT:
  another process of the same user could bind the port and receive a share of
  the requests, bearer token included. The token is also checked before the
  body is read, and the body is capped.
- **SSH host keys are confirmed before credentials are sent.** Trust-on-first-
  use was decided inside the connection that then authenticated and ran the
  provisioning script, so a man-in-the-middle on first contact collected the
  password, the script and the obfs4 PSK — and had its key saved as trusted.
- **Provisioning stages secrets privately.** The PSK, the systemd unit and a
  TLS private key were written to fixed `/tmp` names under the login umask and
  then handed to `sudo install`; cleanup ran only on success.
- **A corrupt roster is never silently rewritten.** `loadRoster` answered null
  both for "no roster" and "a roster I could not parse", so adding one identity
  to a damaged master dropped the SpaceKeys of every other identity — keys that
  exist nowhere else.
- **Content manifests are checked for geometry, not just self-consistency.** A
  manifest hashes to its own id, which its author computed; nothing verified
  that the numbers agreed. One declaring 2 MiB in 256 KiB pieces with a single
  hash was accepted and reported complete after 256 KiB.
- **BLAKE3 hashes past one chunk.** It was single-chunk behind a debug assert,
  so a release build returned a wrong digest for longer inputs — reachable,
  because a peer's node id is derived from their public key and the hybrid
  post-quantum key is 1825 bytes.
- **A store password can no longer reach the debug log.** The loopback stand
  hook writes each request line to a ring buffer it then serves back, and it
  wrote that line before any handler ran — so a password passed as a query
  parameter was recorded whatever the endpoint did about it afterwards. The
  test covering this had the defect written in as intent: it asserted the
  password stayed readable, as though only the hook's own key were secret.
  Secrets are now redacted by parameter name at the log, and the compaction
  endpoint refuses a password on the request line outright. Debug builds only —
  the hook is not present in a release build.
- **The error report stops naming people.** It carried IP addresses, hostnames,
  URLs, e-mail addresses, paths and short tokens — and the active profile's
  name, when the existence of a second profile is the fact worth hiding.

### Added

- **Messages translate on the device, by button.** No text leaves the machine
  and nothing is sent to a service: the engine is CTranslate2 running an
  OPUS-MT model, and the result is kept in the ENCRYPTED store so a second look
  costs nothing and the translation never lands in plaintext. Translation
  appears only when a model for that direction is actually installed — an
  affordance that cannot work is not shown.
- **Language models install from a file, and can be passed on.** A direction
  travels as one `.veiltranslate`; the speech model travels as one
  `.veilaudio`. Either can be picked from disk or received in a chat, where it
  becomes an install card rather than an anonymous download. Settings can write
  an installed direction back out as a file, so a person whose connection
  cannot fetch 79 MB — or who has none — can get one from someone who has it.
- **A model is installed whole or not at all, and is verified before it is.**
  A language pair is five files; four of them plus a missing tokeniser is not
  a partial model but one that would translate into nonsense the moment the
  fifth arrived from a different pair. Every file's size and SHA-256 are
  checked against the manifest before anything becomes visible, the container
  carries no paths, and nothing is compressed — so a file from a stranger
  cannot write outside where it belongs or expand into anything.

  For the SPEECH model the check is stronger, because the right hash is known:
  a bundle is compared against what this build expects, not merely against its
  own claim about itself. For a translation model there is no such pin, so
  every install card says plainly that a model decides what the app claims
  another person wrote, and that its hashes prove integrity and not
  provenance.

- **Link a new device without minting a phrase it will never own.** A second
  device joining an existing device group no longer walks the create-identity
  wizard first.
- **Attach a file to a note** by reference, with a dangling attachment shown as
  visibly unavailable rather than as raw text.
- **A community's action log**, rendered to what each member may see; anything
  they may not is an explicit unavailable row rather than a gap.

### Fixed

- **The released APK carries the call engine.** v0.9.1 shipped without
  `libveil_media.so`: voice messages, video notes, calls and speech-to-text all
  threw at first use. The build now refuses to start without it and reads the
  finished APK to confirm it arrived.
- Android ships **arm64-v8a only**. armeabi-v7a and x86_64 were published
  through v0.9.1 and can never carry the call engine.
- Onboarding no longer dead-ends on a failed container creation; folder sync no
  longer wedges a pair as busy forever; API-token ids no longer throw about one
  creation in 585.
- **Being removed from a group, or banned from a community, now reaches the
  person it happened to.** The owner's side was right throughout — nothing
  leaked, and every message from a removed member was refused. The removed
  member saw none of it: minutes later they still held the old epoch, still
  read as a member, and their posts still came back accepted while reaching
  nobody.

  The delivery list is built by folding the control log and taking the current
  members, and that fold runs AFTER the removal is recorded — so the one person
  the entry is about was the one person excluded from carrying it. They are now
  sent that entry, and only that entry: no keys, no messages, no posts, no
  receipt. A removed member must learn they were removed without learning
  anything that happened after.
- **A file or image you received is reachable over the local API.** The message
  showed a paperclip and a name with no way to obtain the bytes, and the
  download endpoint answered "not found" for every id the caller could see. A
  large file arrives as an OFFER first, and that is the state the API forgot to
  describe: it published a handle only once the blob was already local, which
  for a received file is never, because nothing rewrites the row after the
  download. There is now a handle for an offered file and a step that fetches
  it, mirroring what group files already had.
- **Community channels keep the order they were given.** Every channel created
  by anything other than the management screen landed on the same position as
  the default one, after which their order was decided by a hash of their ids —
  arbitrary, and shown to the person as an arrangement they had chosen. A
  channel created without an explicit position now goes after its siblings.
- **The headless daemon no longer publishes an API it cannot serve.** Its
  OpenAPI document described the cloud endpoints, the post comments, the
  account lock and the call operations; asked for any of them, the running
  daemon refused. Each host now describes itself, and the daemon will not start
  if its wiring and its document disagree. The post comments, which it turned
  out could work and simply had not been connected, now work.

### Release checklist

1. ~~Tag veil and hidden-volume, and repoint the pins at those tags.~~ Done:
   **veil v0.5.2** and **hidden-volume v2.0.0**, both published with their
   assets and both opened before publishing rather than after — the mac
   `veil-cli` runs and reports `0.5.2`, and its published checksum matches the
   binary downloaded back from the release.

   This item said v0.4.2 and v1.2.3 for a while after it stopped being true.
   Both pins had drifted off their tags — hidden-volume by one commit, veil by
   164 — so the line naming what this release was built on was wrong, which is
   the one thing the header of this file promises it is not.
2. ~~Run the `webrtc-linux` workflow (job `engine-android`), pin its run id in
   `release.yml`.~~ Done: run 31609030118, artifact
   `libveil_media-android-arm64`, 87/87 symbols. The same run repins linux,
   which was pointing at a run whose overall conclusion was `failure`.
3. ~~Run `webrtc-windows`, fix what the never-compiled port gets wrong, pin its
   run id.~~ Done: run 30665287484, artifact `libveil_media-win-x64`.
4. ~~Publish the first engine release and fill `ENGINE_RELEASE` in
   `release.yml`.~~ Done: **`engine-2026.08.13`**, carrying all three engines
   with a provenance record each. Every one was checked by downloading it back
   with no credential and comparing its sha256 against its own record — android
   4 462 721 B, linux 5 519 456 B, windows 5 755 392 B, and 87 of 87 symbols on
   each. Release assets do not expire; the run artifacts these replace would
   have died on 2026-10-29 (windows) and 2026-11-10 (android and linux — the
   date this item quoted for all of them, which was only ever the android one).

   Windows was filled last and separately, because its engine took an hour and
   five minutes to build from source. Moving both engine workflows onto a
   prebuilt WebRTC SDK cut that to one minute fifty-four, and linux and android
   from forty-five minutes to one — after which publishing the missing engine
   was a two-minute errand rather than something to schedule.

   Verifying it the way the release job does is what caught the last defect
   before this tag: the windows record was written with CRLF line endings, so
   the hash parsed out of it carried a carriage return and compared unequal to
   a byte-identical DLL. A tag pushed an hour earlier would have failed on
   Windows, accusing a correct engine of being the wrong binary.
5. Tag xVeil; then DOWNLOAD the published artifacts and open them before
   announcing anything — that is what v0.9.1 skipped.

   A dry run (`workflow_dispatch`, which cannot reach `publish`) already builds
   all three bundles green, so the build half is proven. What a tag exercises
   for the first time is the half after it: the draft release and the artifact
   scan. Note veil's own workflow drafts rather than publishes, and three
   releases sat finished-but-invisible until someone looked — expect the same
   shape here and check for a draft rather than assuming silence means failure.

## [0.9.1] — 2026-07-28

Built on [veil v0.4.1](https://github.com/veilnetwork/veil/releases/tag/v0.4.1)
and [hidden-volume v1.2.2](https://github.com/veilnetwork/hidden-volume/releases/tag/v1.2.2).

### Fixed

- **A deployed server is added to the peer list.** Deployment over SSH ended
  with a saved node id and a snackbar; the node was installed, running and
  reachable while staying invisible to the app. A node id cannot be dialled —
  reaching a peer needs transport, public key and nonce — so the script now
  asks the node for its own bootstrap entry and the app adds it.
- **A node deployed without an advertise host is reachable.** `listen add`
  binds `0.0.0.0` and only advertises when the operator filled in a public
  host, so such a node handed out an invite telling peers to dial `0.0.0.0`: a
  peer entry that saves and can never connect. The address the deployment
  reached the machine on is substituted; a host the node advertised for itself
  is left alone.
- **An oproxy exit deployed with the node joins the proxy catalog** instead of
  being installed and never offered.
- **The deploy button is reachable on a phone with gesture navigation.** The
  screen used a flat bottom padding and put its own primary control under the
  system bar.
- **The cloud folder name is visible again.** Seven icon-only actions plus a
  back button left the title about one character wide.
- Errors shown after a deployment or a manual peer add are redacted before they
  reach the screen. They previously carried the raw exception, which quotes
  hostnames, key paths and node ids — into a snackbar, which is the thing
  people photograph when asking for help.

### Added

- **Add a peer by hand**: Network → Peers → *Add peer*. Paste a
  `veil:bootstrap?…` link; the sheet prefills from the clipboard and shows what
  the link resolved to before acting on it. An identity-only link is refused
  with the reason, because it parses cleanly and would add nothing.
- **Plain `ws://` listeners** in the deploy screen. veil's websocket transport
  always served both `ws` and `wss`; only `wss` was offered.
- **INSTALL.md** — which artifact to take per platform, what each platform will
  complain about, and why nothing is published for macOS and iOS.
- **BUILDING.md now starts from a clean machine**: Xcode (the IDE, not just the
  command-line tools), Flutter, Rust, CocoaPods, the Android and Windows
  toolchains, the Debian package list, and the disk budget to expect.

### Changed

- **The cloud root has one named menu** instead of seven unlabelled icons.
  Every entry carries its name; sorting shares the menu and states its current
  value with a checkmark.
- **"Keep on this device" moved into cloud settings.** It is a choice made
  once and it was standing above the file list on every visit.
- **The space setting "P2P availability" is now "Copy redistribution".** It
  never controlled peer-to-peer connections: it sets how many members
  redistribute the space's content so it stays reachable while the owner is
  offline, and the recipients are members the ACL already allows to distribute
  content. The old name invited the conclusion that a channel could see your
  address.
- `libayatana-appindicator3-dev` is in the Linux package list. Without it the
  build stops with a message naming a pkg-config module and no package.

### Removed

- **Lua extensions** from the network screen. The row was a chevron leading to
  a "coming later" notice, which reads as a feature that exists and is switched
  off. The strings stay in the translation files.

## [0.9.0] — 2026-07-28

First release. Built on veil v0.4.1 and hidden-volume v1.2.2.

Android, Windows and Linux artifacts, all produced by CI from the tagged commit
on a clean checkout. macOS and iOS are absent: without an Apple Developer
account the result is something nobody can install — see
[INSTALL.md](INSTALL.md).

Android ships one APK, `arm64-v8a`, signed with the project release key. Speech
recognition downloads its model on first use, which keeps the download near
30 MB.
