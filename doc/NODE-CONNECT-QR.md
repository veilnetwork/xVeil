# Install and connect a server node by QR code

A temporary HTTPS session lets you manage the server without SSH. The
`veil-connect` helper runs separately from the Veil executable. The app
uses the same installation and configuration scripts as it does over SSH.

Download `veil-connect` and `veil-connect.sha256` from the same
[stable xVeil release](https://github.com/veilnetwork/xVeil/releases/latest).
On the server, run this check in the directory containing both files
before starting the helper.

```bash
sha256sum -c veil-connect.sha256
```

Continue only if the result is `veil-connect: OK`.

## New server

Use Debian or Ubuntu with systemd. You need a root console at your hosting
provider and an inbound TCP port reachable from the phone. Docker is optional.
The helper uses port 8443 by default for management, separate from the node
transport. Allow the port in both the server firewall and the provider's
control panel. The script leaves firewall rules alone and cannot take over
a port already used by nginx.

To build the helper yourself, run this command in the xVeil repository.

```bash
python3 scripts/build_veil_connect.py veil-connect
```

On the server, run the verified download or your own build **from a root console**.

```bash
bash ./veil-connect --host node.example.org --port 8443
```

Replace `node.example.org` with your server address. Without `--host` the helper
tries to find a public address on a local interface. Behind NAT, specify your
external address and forward the port. If the external port differs from the
internal one, add `--advertise-port EXTERNAL_PORT`. By default the helper listens
on all interfaces of the selected IP family. Use `--listen-host` to bind a
specific local address.

1. The helper checks for Python 3.8+, openssl, qrencode, sudo, iproute2,
   curl, trusted HTTPS certificates and util-linux for the installation
   lock. On Debian and Ubuntu it uses apt to install missing dependencies.
   The Veil service is installed in a later step.
2. When the QR code appears in the terminal, open **My nodes → Add →
   Connect by QR** in xVeil. Scan the code and select **Connect**. You
   can also paste the code into the field below the scan button.
3. For a new server, the app opens its installation screen. Select the
   architecture, release, transport and components you need from Veil,
   ogate, oproxy-client and oproxy-server. Review the settings and install.
4. Keep the terminal open until the operation completes. The installer
   verifies download checksums and reports the new node ID. The app saves
   it with the current identity and adds the entry point.

The helper installs itself as `/usr/local/bin/veil-connect` without creating
a persistent management service. It refuses to overwrite an unrelated file
or symbolic link at that path.

## Existing node

After the first run, start the helper directly.

```bash
veil-connect --host node.example.org
```

If the helper is missing, use the bootstrap command in the previous section
first. Pairing reads the installed components, current ID and node settings.
You can add the record without reinstalling the node. Network connections
use the public node invitation. Keep the QR management secret private.

The helper recognises the standard xVeil installer paths.

| Component | Configuration |
| --- | --- |
| Veil | `/var/lib/veil/node.toml` |
| ogate | `/etc/ogate/ogate.toml` |
| oproxy-client | `/etc/oproxy/client.toml` |
| oproxy-server | `/etc/oproxy/server.toml` |

Automatic detection requires the standard configuration paths and systemd
service names. See the [Debian and nginx guide](NODE-DEBIAN-NGINX.md) to
configure nginx separately.

## Close or renew access

The QR code grants the privileges of the account running the helper.
Keep it private. Never distribute it as a contact or public node invitation.
The app checks the HTTPS certificate against the QR fingerprint **before
sending the secret**. The first pairing binds the session to that client.
Retrying an identical request after a lost reply runs the command only once.

New commands are accepted for ten minutes by default (`--ttl`, 60 to 900
seconds). Each accepted command has its own timeout of up to six minutes
and a short period for retrieving the result. **Ctrl+C closes access and
interrupts the running command.** Keep the helper open throughout installation.

To manage the node later, run `veil-connect` again, open the node in xVeil
and select **Renew QR access**. The node stays in the identity. Restarting
the helper invalidates the old session key. The app [stores the key](../lib/state/node_connect.dart)
separately from the node catalog in identity storage. With [unencrypted
storage](STORAGE-MODES.md), anyone able to read the files can read the local data.

The phone must be able to reach the address and port in the QR code. HTTPS
provides a management channel in place of SSH. It cannot guarantee access
through a network allowlist or connectivity to Veil.
