# xVeil headless daemon

The daemon runs the hidden store, embedded Veil node, messaging engine
and `/v1` automation API in a standalone Dart AOT executable without Flutter.
Build on the target operating system from the xVeil checkout. Supply
`assets/prod/obfs4_psk.b64` for the default production build. To build for
testnet, set `XVEIL_NETWORK=testnet` and supply the corresponding file under
`assets/testnet/`.

```sh
scripts/build-headless.sh
```

The bundle under `build/headless/bundle/` contains the executable in `bin/`
and native libraries in `lib/`. Development overrides are `VEIL_FFI_DYLIB`
and `XVEIL_HV_DYLIB`. The examples assume the contents of the bundle are
installed under `/opt/xveil/` and `/opt/xveil/bin` is on PATH.

One replica holder can grant a storage lease. As in the app, legacy build
pins in `XVEIL_PUBLICATION_TIME` do not enable a shared verifier.
See [time and storage leases](PUBLICATION-TIME-OPERATIONS.md).

## Provisioning

Prepare a dedicated service account and private directories for configuration,
state and runtime files. Run the following as that account, with write access to
the new configuration directory. Generate a token only once per new setup.

```sh
umask 077
xveil init-config /etc/xveil/headless.json
xveil generate-token > /etc/xveil/api-token
```

Check the JSON paths and ports. Set `obfs4_psk_file` to the bundled file
described below. Prepare a private `store-password` file for unattended
startup or omit `--password-file` to enter the password at the terminal.
The following example creates a **new** store.

```sh
xveil run --config /etc/xveil/headless.json --create \
  --password-file /etc/xveil/store-password \
  --api-token-file /etc/xveil/api-token
```

First startup can take several minutes while the node generates its identity.
For later starts omit `--create` and any identity provisioning options.
The daemon loads saved API tokens from the store. A bot should use its own
store. Never open the same container from two processes at once.

Public settings support `XVEIL_CONFIG`, `XVEIL_STORE`, `XVEIL_RUNTIME_DIR`,
`XVEIL_BLOB_DIR`, `XVEIL_LISTEN_PORT`, `XVEIL_API_PORT`, `XVEIL_ANONYMOUS`,
`XVEIL_OBFS4_PSK_FILE`, `XVEIL_USE_BUNDLED_SEEDS` and `XVEIL_MEETING_POINTS`.
Supply paths to secret files through `XVEIL_PASSWORD_FILE`,
`XVEIL_IDENTITY_PHRASE_FILE`, `XVEIL_IDENTITY_CREDENTIAL_FILE` or
`XVEIL_API_TOKEN_FILE`. Keep secret values out of JSON, environment variables
and command-line arguments.

### Shared entry nodes with `use_bundled_seeds`

An explicit `true` or `false` overrides the identity’s saved choice.
The generated example sets `true`. Remove the field to inherit the choice
saved in the identity store, which defaults to allowing shared entry nodes.
The daemon does not read the app’s profile preferences. Permission to use
shared entry nodes does not imply the build contains a fixed list of addresses.

### Peer discovery with `meeting_points`

When omitted or `null`, discovery is off if shared entry nodes are disabled.
Otherwise it follows the identity’s setting or the default for a new identity.
An explicit list selects discovery methods independently. Supported names
are `dht_bit_torrent`, `local_network` and `nostr`. An empty list turns
discovery off. `XVEIL_MEETING_POINTS` takes comma-separated names or `off`.

For an isolated test use `"use_bundled_seeds": false`, `"meeting_points": []`
and the test nodes in `bootstrap_peers`.

### Joining an existing identity

A phrase alone can create a **different address** even if reused.
In a test with two daemons using the same phrase without a certificate,
the addresses differed even though the device identifier `instance_id` matched.

| Daemon | Address (`node_id`) | `instance_id` |
|---|---|---|
| A | `97acf899…` | `36244f90…` |
| B | `236e2085…` | `36244f90…` |

To add a device to a certificate-based identity, supply the exported recovery
certificate to `--identity-credential-file` when creating a separate store.
For a protected certificate, `--identity-phrase-file` contains its recovery
code or password, including any significant spaces in a password.

```sh
xveil run --config /etc/xveil/dev2.json --create \
  --password-file /etc/xveil/dev2-password \
  --api-token-file /etc/xveil/dev2-api-token \
  --identity-credential-file /etc/xveil/identity.xvrc \
  --identity-phrase-file /etc/xveil/recovery-secret
```

For a file-only certificate omit the secret. Anyone with that file controls
the identity. Use independent paths, ports and credentials for the second
daemon. Verify the restored address before inviting contacts.

### Identity address and transport ID

The startup line reports the local API and identifiers.

```json
{"ready":true,"api":"http://127.0.0.1:8787/v1","node":"7950d395…","identity":"2d3d8572…"}
```

The `identity` address starts with `2d3d8572…` in this example.
This is the one to hand out to contacts. `node` identifies this device for transport
diagnostics. These values can coincide for a classic identity and differ
for a hybrid one. When there is no separate identity, only `node` appears.

### Network key in `obfs4_psk_file`

The API can be ready and addresses discovered even if the node cannot connect
over obfs4. The daemon warns when the key is missing. Use the file from the
same build and network. Set this JSON field or `XVEIL_OBFS4_PSK_FILE`.

```json
{ "obfs4_psk_file": "/opt/xveil/obfs4_psk.b64" }
```

### Secret file checks

Use private regular files under restricted directories. Avoid symlinks.
On POSIX set `chmod 600` and check ownership and ACLs. The daemon checks
ownership and access on macOS, Linux and Windows. Fix permissions first
if a check fails. The following options have distinct meanings.

- `--accept-readable-secret-files` acknowledges verified read-only grants
  to other accounts. It does not permit modification by those accounts.
- `--accept-unchecked-secret-files` records an operator decision if the
  ownership or ACL probe is unavailable. It does not prove the file is private.
- `--accept-secret-directory-acl SHA256` acknowledges a specific directory
  ACL. Inspect the reported permissions before accepting one.

## Running a bot

Use a separate identity and store. The daemon combines mailbox relays from
`bootstrap_peers` with peers discovered at runtime. An empty list is valid
when discovery works. In `GET /v1/account`, `reachableOffline` reports whether
relay candidates were found. It does not confirm delivery. If false, check
discovery, network key and peer settings. Allow time for publication.

Use `GET /v1/account/invite` to obtain the bot’s invitation. Alternatively,
send the other party’s invite as `target` to `POST /v1/contacts`. Review
`GET /v1/contacts` and accept the intended request via
`POST /v1/contacts/accept` with its `peer` value. Add the bot to a group
after the contact request is accepted.

## systemd service

Create the store once as the service user before enabling this unit.
Make sure the service paths match those used for provisioning.

```ini
[Unit]
Description=xVeil headless daemon
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=xveil
Group=xveil
StateDirectory=xveil
RuntimeDirectory=xveil
UMask=0077
LoadCredential=store-password:/etc/xveil/store-password
ExecStart=/opt/xveil/bin/xveil run --config /etc/xveil/headless.json --password-file %d/store-password
Restart=on-failure
NoNewPrivileges=true
PrivateTmp=true
ProtectHome=true
ProtectSystem=strict
ReadWritePaths=/var/lib/xveil /run/xveil
LimitMEMLOCK=infinity

[Install]
WantedBy=multi-user.target
```

Keep `bin/` and `lib/` together. SIGINT and, outside Windows, SIGTERM trigger
ordered shutdown of the API, messaging, mailbox, node and encrypted store.

## API and privacy boundary

The API listens on `127.0.0.1` and requires a bearer token. Use a separately
authenticated tunnel for remote access. The daemon supports messaging, files,
groups, WebSocket events and local webhooks. Inspect `xveil print-openapi`
for the supported routes. Calls, voice sessions in spaces, personal cloud,
account lock and identity switching are unavailable.

To permit sending local files via `POST /v1/files`, specify
`--api-token-file` and repeat `--api-file-root` for each permitted folder.
Without allowed roots that operation is refused. To withdraw a grant,
restart with the same token file and omit the corresponding folder.
