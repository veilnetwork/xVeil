# Certificate validity and replica leases

## xVeil app and headless daemon

An authenticated session with a selected replica holder carries a challenge
for that holder, publisher and document digest. Each holder receives its own
signed storage grant. One live holder is sufficient. The protocol limits each
grant to one hour.

For a signed holder sample H taken between local send S and receipt R,
a certificate bound to that holder with dates [A, B) has a conservative
local window [R + (A − H), S + (B − H)). With S = R = 1000 and H = 4000,
[3500, 4500) becomes [500, 1500). This example illustrates the conversion
with a shorter interval than a production grant. A delayed response can
only narrow the window. A reversed or empty window is rejected.

Keep one acknowledged grant per current holder in memory. Measure its age
with the suspend-inclusive monotonic clock. A later authenticated sample
must match the holder, publisher, document digest and session, and the old
grant must still be valid under both projections. Only a fresh signed grant
and matching acknowledgment can replace it. The holder's calendar never
sets the client clock or another holder's validity window.

On a cold start, a client with a skewed clock may have an older signed
document that names no holder. In the ordinary app and daemon, Veil checks
the document, its signer and the publishing device against the selected
holder's interval for this placement alone. Their validity must cover the
four-second exchange budget. A monotonic clock counts time asleep against
that budget. The holder checks its single-use challenge and independently
verifies the credentials on its own clock.

If the client's calendar also falls inside the signed window, the earlier
expiry wins. A matching prior receipt further caps the remaining lifetime
even after a reconnect. This lets a client place a document with one holder
without treating that holder as an authority for UTC, another placement or
device renewal. A holder with an incorrect clock can still reject its own
placement.

## Explicit standalone verifier and older builds

The following operations apply to standalone installations configured with
a shared verifier and older clients. The [release workflow](../.github/workflows/release.yml) still validates
legacy pins using [the builder](../builder.py). Supplying them at build time no longer enables witness queries
during ordinary app or daemon startup.

An issuer queries three pinned witnesses with a fresh challenge. At least
two signed intervals must agree. A verifier obtains its own evidence for
the same scope. The node holding a DHT replica may be one witness if its
key was pinned independently. Moving the replica does not change the pins.

## Before deployment

Choose three independently administered Linux hosts and independent UTC
sources. Inspect the active upstream on each host. Three keys managed by
one operator still have a common point of compromise. A shared upstream
can make all three witnesses wrong together. A signed answer authenticates
the source, not the accuracy of its clock.

Use a separate TCP endpoint per witness. Clients making direct queries
expose their source address to the witness. Keep private routing policies
in effect. Make a separate deployment plan for clients that prohibit
direct connections.

Generate one public scope for the deployment with `openssl rand -hex 32`.
Keep it stable across updates. It is separate from network access keys.

## On each host

Use a verified Linux Veil CLI build with the publication-time subcommands.
Keep the network daemon and its keys separate. As root, from the checkout
with the [service template](../scripts/systemd/veil-publication-time.service), set `CLI` to the verified executable path,
`SCOPE` to the shared hex value and `LISTEN` to this host's literal bind
address and unused TCP port above 1024. Run the following on first install.

```sh
set -eu
umask 077
dir=/etc/veil-publication-time
install -d -m 0700 "$dir"
test ! -e "$dir/witness.key"
install -D -m 0755 "$CLI" /usr/local/libexec/veil-publication-time
"$CLI" publication-time check-clock
"$CLI" publication-time init --key "$dir/witness.key"
printf 'SCOPE=%s\nLISTEN=%s\n' "${SCOPE:?}" "${LISTEN:?}" > "$dir/service.env"
install -m 0644 scripts/systemd/veil-publication-time.service /etc/systemd/system/
systemd-analyze verify /etc/systemd/system/veil-publication-time.service
systemctl daemon-reload
systemctl enable --now veil-publication-time.service
systemctl is-active veil-publication-time.service
```

Record only the public key printed by init. Verify its provenance with
the operator. Preserve the private key on upgrades. The service uses a
temporary copy under its private runtime directory. A running process
may still decline to sign if the Linux clock exceeds the error budget.
Check the service journal and run `publication-time check-clock` again
if that happens.

## Before releasing clients

Create a JSON object with a 64-digit hex `scope` and a `witnesses` array
of three objects. Each has a public `address` (IPv4:port or [IPv6]:port)
and its 64-digit hex `public_key`. Use reachable endpoints instead of
wildcard bind addresses. Never put signing keys in the build environment.

From a Linux host outside the deployment, run [the probe](../scripts/check_publication_time.py) with the
same verified CLI and public configuration intended for the release.

```sh
export XVEIL_PUBLICATION_TIME="$(cat public-pins.json)"
python3 scripts/check_publication_time.py --cli "$CLI"
```

Require a verified interval for the full set and each of the three
pairs. The probe substitutes a local unused port for one address at a
time. It leaves the services running. Check each failure before setting
the GitHub Actions variable `XVEIL_PUBLICATION_TIME` to that exact JSON.
Stable tag checks reject missing or malformed pins. Local builds without
the variable omit the pins. The syntax check cannot establish reachability
or agreement between witnesses. Verify a fresh
client can issue a certificate and another can verify it.

## Maintenance and rollback

Service one host at a time. Check the other pair first. If an upgrade
fails, restore the previous verified executable with the same key, scope
and endpoint, restart that service and repeat the four probes. A fresh
client cannot obtain authenticated time with fewer than two agreeing
witnesses. Removing the build variable does not change installed clients.
Keep the old quorum available during any planned key or endpoint migration.
