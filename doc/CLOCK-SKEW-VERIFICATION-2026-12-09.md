# Clock dependency baseline — 2026-12-09

Scope: xVeil 61c0be2f8, Veil 117554bc. No production behavior changes,
no system clock or network configuration changes. All new tests use ordinary
calls, messages and local profile operations with controlled or previously
saved time values. The Flutter stand uses two in-process application services
and test transports, not actual Android/Windows networking or media devices.

## Reproduce

From the xVeil root:

```sh
TMPDIR=/private/tmp/ flutter test --no-pub \
  test/call_service_test.dart test/messaging_outbox_test.dart \
  test/profile_avatar_test.dart --name 'clock stand'
```

The wider time-related regression selection is:

```sh
TMPDIR=/private/tmp/ flutter test --no-pub \
  test/messaging_outbox_test.dart test/messaging_mailbox_stash_test.dart \
  test/download_auto_resume_test.dart test/profile_avatar_test.dart \
  test/profile_avatar_exchange_test.dart test/concurrent_message_edits_test.dart \
  test/device_sync_test.dart test/device_sync_brick4_test.dart \
  test/cloud_service_test.dart test/group_service_test.dart \
  test/disappearing_messages_test.dart test/space_post_test.dart \
  test/call_service_test.dart \
  --name 'clock stand|wall clock|wall-clock|clock-skew|clock skew|tolerated skew|higher edit revision|past-skewed'
```

Additional adjacent baseline:

```sh
TMPDIR=/private/tmp/ flutter test --no-pub \
  test/device_delegation_renewal_test.dart test/delegation_notice_test.dart \
  test/bootstrap_peers_test.dart test/relay_key_cache_test.dart \
  test/profile_avatar_exchange_test.dart test/call_log_convergence_test.dart \
  test/folder_sync_engine_test.dart
```

## Measured baseline

| Ordinary operation | Clock offset | Current outcome |
|---|---|---|
| Fresh audio and video offers via actual CallService.placeCall and receiving CallService | 0 | Both ring |
| Fresh audio and video offers | ±2 min, ±5 min, ±30 min, ±1 day | None ring (16 cases) |
| Ordinary text after sender wall-clock correction | ±2 min, ±5 min, ±30 min, ±1 day | Received once and delivery acknowledged (8 cases) |
| Local avatar replacement/clear after correction backwards, with an existing saved avatar revision | 2 min, 5 min, 30 min, 1 day | New revision advances (4 cases) |

30 new characterization tests pass. These are observations of the current
behavior, not desired acceptance criteria for the eventual fix: the call
expectations must change to ringing under skew after the protocol change.

42 tests passed in the wider regression selection (includes the 30 new
tests); 85 additional adjacent tests passed. A successful test of an
intentional expiry rule is not evidence that the application works with
arbitrary clock drift.

## Time-dependent areas and evidence

| Area | Current evidence | Next availability check |
|---|---|---|
| Direct call admission | Reproduced above; call_service.dart compares sender time and recipient wall clock. | Complete end-to-end call, both directions and both media modes. |
| Native routed delivery lifetime | Field report Android recorded 16 forward expirations; delivery.rs has an absolute-time lifetime check. | Controlled live transport test, including real relays. Preserve bounded lifetime and duplicate suppression. |
| In-call routing, retry, silence detection | Source inspection: call_service.dart uses local wall-clock comparisons for several deadlines. | Correction in either direction while active; verify media continues and recovery timers behave normally. |
| Group call | Source inspection: group_call_service.dart uses local wall time for invite age. | Group invite and active route tests under skew/correction. |
| Avatar ordering and request/reply throttle | Local correction test passed. messaging_profile.dart orders remote updates by timestamp and uses wall-clock cooldowns. Multi-device conflict not confirmed. | Check normal updates across devices after each clock correction, including clear and older cached profile. |
| Chat send, retry, mailbox pickup | Text matrix and existing clock rollback retry tests passed on app stand. | Native and offline delivery across unequal clocks. |
| File transfer | Existing recovery-after-clock-correction test passed. | Actual transfer checksum, rate and resume while clocks differ or change. |
| Message edit/order, device history, group/space sync | Selected existing tests passed; some paths already use revisions or bound timestamp ordering. | Full multi-device convergence and restart using actual transports. |
| Cloud and folder sync | Selected regression and adjacent folder tests passed; no end-to-end skew result. | Concurrent ordinary edits, rename, delete, and conflict handling after corrections. |
| Call history | Adjacent convergence tests passed at existing fixtures. | History agreement after clock correction and reconnect. |
| Identity delegation / encryption certificates | Certificate validity is deliberately tied to signed time windows. Prior field report had validity refusals. Delegation UI regression passed. | Certificate renewal with trustworthy clock evidence; diagnostic separation of expiry and not-yet-valid. Do not bypass authentication. |
| Signed discovery/routing records, relay keys, pairing, capabilities | Time-based validity is intentional; adjacent relay cache/bootstrap tests passed. | Verify legitimate reconnect/renewal under skew, preserving expiry and authorization. |
| Disappearing messages and retention | Existing selected test coverage; time policy has security/user semantics. | Confirm that real elapsed retention and cross-device deletion remain correct. |
| Nostr unavailable | Not established by this in-process stand. | Existing peer connectivity with Nostr disabled and normal alternative discovery. |
| UI time display, reporting, update schedules | By design use wall clock; not evidence of transport blockage. | Confirm that corrections do not prevent recovery or subsequent scheduling. |

## Boundaries

This pass located clock-use families, not every individual call site proof.
An initial lexical inventory yields 139 non-test Dart files and 128 candidate
Rust files using wall-clock/time conversions (including noncritical metadata
and diagnostics). Further call-site classification is needed before claiming
complete coverage. No native build or real stand was run: the external build
volume was mounted but had only about 2.2 GiB available. Field diagnostics
support the native delivery finding, but do not replace an independent
native regression. No production changes or RC in this cycle.
