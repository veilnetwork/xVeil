# Security notes

**Keep the recovery certificate and a backup of your data.** The certificate
restores the address your contacts know. It does not contain your messages
or files. Before erasing a device, check which items your transfer archive
includes and whether you have the credentials to open them.

## Browser preview

Use a separate test identity in the [Web preview](../browser/README.md).
Pages under the same origin share access to browser storage, including
IndexedDB. A different URL path on GitHub Pages does not isolate a profile.
Do not enter your recovery certificate or link your primary identity there.
Clearing site data can remove your local profile. During public discovery,
Nostr relays see your IP address. The selected node receives your device ID.

## Local storage and deniability

In the installed app, new identities default to **encrypted** storage. The choice affects what
someone with access to the device can learn. Network encryption applies in
all three [storage modes](STORAGE-MODES.md).

| Mode | What someone inspecting local storage can learn |
| --- | --- |
| Encrypted | The identity has a visible catalog entry. Its store is encrypted. |
| Hidden | A password opens one space. There is no public catalog entry for that space. |
| Unencrypted | Anyone who can read the store can read its messages, files and identity keys. |

An unencrypted master stores the keys of every linked identity in plaintext.

Hidden storage cannot conceal evidence you leave elsewhere, such as a
download, clipboard entry, screenshot or exported archive. The sign-in error does
not distinguish an unknown hidden space from an incorrect password.

The embedded node reads its real configuration from the unlocked store.
It starts with a throwaway identity in deferred mode and applies the real
configuration in memory. Keep snapshot persistence disabled in both stages
so DHT records, peer keys and routing tables stay out of the working directory.
The [native adapter](../lib/data/node/embedded_node.dart) wipes the temporary
configuration buffers after the call. A separate `veil-cli` installation
has its own configuration and permissions.

Some state lives outside the identity store. Profile preferences can include
the locale, screen capture policy and a local clock continuity record.
[Quick sign-in after restart](../lib/core/quick_unlock_vault.dart) uses
OS-protected storage. Treat a device with saved access as sensitive even
when xVeil is closed. Keep private keys, passwords and message content out
of preferences, diagnostic reports and logs.

## Recovering an identity

When you create or reissue a [recovery certificate](../lib/domain/sovereign_recovery.dart),
choose how to protect it. The certificate header includes the identity
address even when the private material is protected.

| Protection | What to keep |
| --- | --- |
| Separate random code (recommended) | Store the code separately from the certificate. |
| Your own password | Use a long, unique password of at least 12 characters and at most 256 UTF-8 bytes. Argon2id increases the cost of each offline guess. Weak passwords can still be guessed. |
| File only | Anyone with a copy can take control of the identity. Secure the file and every archive that includes it. |

**Reissuing a certificate does not revoke earlier copies.** Anyone with an
old certificate and its required secret can still recover the same identity.
Changing the local unlock password does not invalidate a leaked certificate.

Use a 24-word phrase on its own only for a legacy identity created from that
phrase. For a certificate-based identity, using the words alone can restore
a different address. Compare the address before relying on a restored device.

[Data transfer](../lib/state/data_export.dart) supports archive export and
import. An archive can omit the identity or carry only a device key. The
archive password protects the archive itself. You may still need the
separate recovery secret for the identity inside. Choose an encrypted
archive when exporting sensitive data.

## Device certificates and time

A device certificate authorizes a device to act for an identity for a limited
period. Expiry can prevent network operations while local data remains
available for export. If xVeil asks you to confirm a date before renewal,
check the displayed date first. The [calendar guard](../lib/core/delegation_calendar_guard.dart)
can detect a clock jump by comparing elapsed time with calendar time.
It cannot establish the correct date on a machine that started with a wrong
clock.

With **Trusted device** enabled, xVeil can renew a credential automatically.
It encrypts the recovery secret locally and keeps a random wrapping key in
the [system vault](../lib/data/storage/trusted_renewal_vault.dart). Someone
who controls both the device and the unlocked identity may be able to
recover it. [Trust settings](../lib/state/trusted_device_renewal.dart)
stay on that device and are excluded from settings sync and transfer archives.
Use **Forget device trust** in **My devices** to remove saved access.

### Publishing a document to the network

One reachable replica holder is enough for a storage grant. Each holder
returns a signed challenge bound to that holder, the publisher and the
document digest. Veil maps the holder's validity interval to local elapsed
time, including time spent asleep. Delays narrow the usable interval.
A holder's clock cannot set the client clock, change another holder's
grant or extend an existing receipt.

After a cold start with a skewed clock, Veil can use a holder's challenge
to establish placement for an older signed document. That permission is
limited to storage on that holder. It cannot renew a device certificate
or authorize the device elsewhere. A transport connection can therefore
appear in the peer list while identity verification still needs attention.
See [certificate validity and replica leases](PUBLICATION-TIME-OPERATIONS.md).

## Network and screen privacy

- Discovery can expose your network address to BitTorrent directory peers
  and public Nostr relays. Local discovery is visible to nearby devices on
  the same network. Check discovery settings for each identity.
- Direct connections can expose your address to the other endpoint. Onion
  routing is optional per identity. An observer may still correlate several
  identities kept online together by their timing and traffic patterns.
- [Screen protection](../lib/core/secure_screen.dart) applies to guarded
  screens where the platform supports it. Allowing screenshots and recordings
  on protected screens affects the whole app profile, including the lock
  screen. Stop screen sharing before opening recovery material.

## File transfer

Check the [download policy](../lib/domain/file_download_policy.dart) for
each identity. By default, automatic downloads are limited to 2 MiB.
Files with extensions on the exclusion list always need your approval.
For large files, the default is to ask you to choose encrypted or
unencrypted storage. An encrypted
download can still reveal that a file exists. An unencrypted download or
a copy exported to another app can expose its contents.

Large transfers use verified manifests and receiver-initiated downloads.
Direct transfer depends on the global and per-contact policy. Even when
the payload is encrypted, its size and timing can make a transfer visible
to an observer.

For maintainers, keep the following checks on the
[incoming chunk path](../lib/state/messaging_file_transfer.dart).

- Require an accepted, unblocked contact. Bind all chunks to the original
  sender so another contact cannot contribute to the same transfer.
- Reject invalid indices, duplicates and changes to the declared chunk count.
  Isolate malformed frames so other transfers continue.
- Check declared and buffered sizes against `kMaxIncomingFileBytes` and
  bound concurrent reassembly with `kMaxConcurrentIncomingFiles`. These
  limits protect local memory. Streaming downloads have a separate path.
