# Run a Veil node from installation to verification

This guide is for Linux server owners running Debian or Ubuntu with systemd.
For setup from a phone without SSH, see [QR management](NODE-CONNECT-QR.md).
For a WebSocket entry point behind nginx without Docker, follow the
[Debian and nginx guide](NODE-DEBIAN-NGINX.md). The commands here follow
the Veil CLI interface. For macOS and Windows see the general
[CLI installation guide](https://github.com/veilnetwork/veil/blob/main/docs/en/install.md).
The final section covers Windows separately. Replace `203.0.113.10` in
every example with your public IP address or DNS name.

## 1. What runs where

| Question | Answer |
| --- | --- |
| Who creates an identity? | Your device generates keys and performs proof of work locally. No server assigns identities. |
| What is mining? | A search for a number satisfying a hash condition limits bulk address creation. No coins are generated. Public key material determines the address. |
| What does the server do? | A `core` node helps route encrypted traffic and can serve as an entry point. It does not host your chat history. |
| What does the messenger do? | xVeil runs its own `leaf` client node. The server cannot replace the app or read its conversations. |
| Do I need TURN? | Veil transport needs no separate WebRTC TURN server. Acting as a bootstrap node does not imply TURN is installed. |
| Are Nostr and BitTorrent required? | They can help discover initial peers. Known working node addresses and keys allow connections without those services. An isolated segment can reach only its own reachable peers. |

One node cannot guarantee a path to every contact. The two network segments
must be able to reach each other. Independent entry points reduce the impact
of a single machine failing.

## 2. Prerequisites

For manual setup, you need an inbound port, SSH or console access and
permission to run a service. Behind NAT, forward the ports even if DNS is
already configured. Allow inbound TCP/9000 and UDP/8443 in both the host
firewall and the cloud provider's rules. Keep SSH available.

QUIC over UDP can avoid stalling all streams when a TCP packet is lost,
though some providers block UDP. Keep TCP as a fallback. Both transports
can reveal use of a custom protocol. If you need traffic obfuscation, use
the [transport reference](https://github.com/veilnetwork/veil/blob/main/docs/en/config-reference.md)
to set up obfs4 and distribute the corresponding invitation. Plain TCP
provides no obfuscation.

## 3. Install the executable

Download the official installer as a regular user and read it before
running it. The installer fetches the release and checks its digests.

```sh
workdir=$(mktemp -d) || exit 1
curl --proto '=https' --tlsv1.2 -sSfL \
  https://raw.githubusercontent.com/veilnetwork/veil/main/scripts/install.sh \
  -o "$workdir/veil-install.sh"
less "$workdir/veil-install.sh"
sudo sh "$workdir/veil-install.sh" --prefix /usr/local --no-modify-path --no-quickstart --yes
/usr/local/bin/veil-cli --version
```

To pin a specific release, add `--version X.Y.Z` using the number from
[official releases](https://github.com/veilnetwork/veil/releases). Avoid
copying old version numbers from discussions. Verify the published SHA-256
digest if installing an archive manually. No Rust toolchain is required.

## 4. Create the node data and key

```sh
sudo useradd --system --home-dir /var/lib/veil --no-create-home \
  --shell /usr/sbin/nologin veil
sudo install -d -m 0700 -o veil -g veil /var/lib/veil
sudo -u veil /usr/local/bin/veil-cli \
  config init /var/lib/veil/node.toml --difficulty 24
sudo chmod 0600 /var/lib/veil/node.toml
sudo -u veil /usr/local/bin/veil-cli -c /var/lib/veil/node.toml \
  config set identity.role core
sudo -u veil /usr/local/bin/veil-cli -c /var/lib/veil/node.toml \
  config set global.admin_socket unix:///var/lib/veil/admin.sock
sudo -u veil /usr/local/bin/veil-cli -c /var/lib/veil/node.toml \
  config set global.bootstrap true
```

Skip `useradd` if the account already exists. Back up and inspect existing
configuration first. **Never use `config init --force` to upgrade.** It
can replace the keys and change the address. Give `config init` the new
file path as a positional argument. The global `-c` flag does not select
the creation path. Difficulty applies to initial proof of work. Generation
time varies with the processor.

`global.bootstrap=true` allows the node to announce itself as an entry point
through configured discovery channels. Firewall rules remain unchanged.

## 5. Open public listeners

Inspect the existing listeners before adding any.

```sh
sudo -u veil /usr/local/bin/veil-cli -c /var/lib/veil/node.toml listen list
sudo -u veil /usr/local/bin/veil-cli -c /var/lib/veil/node.toml \
  listen add tcp://0.0.0.0:9000 --advertise tcp://203.0.113.10:9000
sudo -u veil /usr/local/bin/veil-cli -c /var/lib/veil/node.toml \
  listen add quic://0.0.0.0:8443 --advertise quic://203.0.113.10:8443
sudo -u veil /usr/local/bin/veil-cli -c /var/lib/veil/node.toml config validate
```

Avoid duplicate listeners on the same port. Use `0.0.0.0` only as a bind
address. Clients need the external address specified by `--advertise`.
For UFW, use these rules.

```sh
sudo ufw allow 9000/tcp
sudo ufw allow 8443/udp
```

Check SSH rules before enabling UFW. Keep the administration socket local
and avoid exposing a TCP administration port.

## 6. Run a persistent service

Create `/etc/systemd/system/veil.service` with these settings.

```ini
[Unit]
Description=Veil core node
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=veil
Group=veil
WorkingDirectory=/var/lib/veil
ExecStart=/usr/local/bin/veil-cli -c /var/lib/veil/node.toml node run --foreground
Restart=on-failure
RestartSec=5
UMask=0077
NoNewPrivileges=yes
PrivateTmp=yes
ProtectHome=yes
ProtectSystem=strict
ReadWritePaths=/var/lib/veil
LimitCORE=0
LimitNOFILE=65536
LimitMEMLOCK=268435456

[Install]
WantedBy=multi-user.target
```

```sh
sudo systemctl daemon-reload
sudo systemctl enable --now veil.service
sudo systemctl status veil.service --no-pager
sudo journalctl -u veil.service -n 60 --no-pager
sudo -u veil /usr/local/bin/veil-cli -c /var/lib/veil/node.toml node show
sudo -u veil /usr/local/bin/veil-cli -c /var/lib/veil/node.toml node health
sudo -u veil /usr/local/bin/veil-cli -c /var/lib/veil/node.toml node listens
```

Keep state paths inside `/var/lib/veil` so the service has write access.
For persistence and configuration signing see
[Operations](https://github.com/veilnetwork/veil/blob/main/docs/en/OPERATIONS.md).
Run the service as the account that owns its data.

## 7. Connect xVeil and other nodes

Generate a public invitation.

```sh
sudo -u veil /usr/local/bin/veil-cli -c /var/lib/veil/node.toml bootstrap invite --qr
```

The invitation uses the **first** listener's `advertise` address, falling
back to the bind address. Check it with `bootstrap decode --uri 'veil:bootstrap?...'`.
It must contain a reachable external address. Neither `0.0.0.0` nor loopback
works. In xVeil, open the network settings and add the entry point using
the link or QR code. Keep the separate management QR code secret.
For a second CLI node, run the following.

```sh
veil-cli -c /path/to/second-node.toml bootstrap join --uri 'veil:bootstrap?...'
# Reload configuration if the second node is already running.
veil-cli -c /path/to/second-node.toml node reload
```

Share the public `veil:bootstrap?...` invitation with users. It contains
connection data and omits the private key. Never send the full `node.toml`.
Repeat `bootstrap join` for each additional invitation. The entries form
a list of entry points and retain separate server identities.

For a private segment, add addresses manually and disable outside bootstrap
and announcement sources separately. `global.bootstrap=false` turns off
the node's own publication. Other discovery mechanisms can remain active.
See the [configuration reference](https://github.com/veilnetwork/veil/blob/main/docs/en/config-reference.md)
for all sources and policies.

## 8. Verify operation

```sh
sudo -u veil /usr/local/bin/veil-cli -c /var/lib/veil/node.toml sessions list
sudo -u veil /usr/local/bin/veil-cli -c /var/lib/veil/node.toml node bootstrap-status
sudo -u veil /usr/local/bin/veil-cli -c /var/lib/veil/node.toml node dht routing
sudo -u veil /usr/local/bin/veil-cli -c /var/lib/veil/node.toml node bandwidth
```

Use an external network such as mobile data to check connectivity, exchange
messages in both directions, transfer a file to completion and make a call.
A peer count cannot confirm delivery to a contact. An empty DHT can be
normal on a new node.

| Symptom | Checks |
| --- | --- |
| No connections | Check the service, listeners, advertised address, firewall, cloud rules and provider. Use a QUIC connection to verify UDP. A TCP test alone is insufficient. |
| `Broken pipe` in an admin command | Check daemon status, logs, matching CLI and daemon versions and socket ownership. Run the command as `veil`. This error alone does not imply a contact lost a file. |
| Traffic only works one way | Check device authorisation after restart, routes at both ends and client versions. Collect redacted diagnostic reports on both devices just after the failure. |
| Transfer stalls | Check whether the source is online, still has the file and resumes after reconnecting. Relays cannot guarantee persistent attachment storage. |
| Android stops receiving | Check the background node in **xVeil**, its ongoing notification and manufacturer settings for background execution and autostart. Force stop terminates the app regardless of these permissions. |

## 9. Back up and upgrade

The CLI server stores its private key in `node.toml`. Back up configuration
and state on encrypted media. Never publish or commit them. For a consistent
backup, stop the service, copy the data with permissions and ownership intact,
then restart. Give each server a unique key. Avoid running two clones of the
same node.

For an **xVeil identity**, keep the exported recovery certificate and its
code in safe places, preferably separately. The app password unlocks the
local container. Recovery requires the certificate. Exporting it does not
back up your full chat history.

Verify release checksums and keep the previous executable for rollback.
Stop the service before replacement, preserve configuration and data, then
restart and check `node show`, `node health` and an external client. Reuse
the existing identity. If startup fails, restore the previous executable
and inspect logs before considering any data removal.

## 10. Run a node on Windows 10

This standalone server node runs independently of the xVeil container.
You need administrator privileges. On a work computer, clear service
installation and inbound connectivity with your administrator first.

Open **PowerShell as administrator**. Download and inspect the installer.

```powershell
Invoke-WebRequest https://raw.githubusercontent.com/veilnetwork/veil/main/scripts/install.ps1 `
  -OutFile "$env:TEMP\veil-install.ps1"
notepad "$env:TEMP\veil-install.ps1"
& "$env:TEMP\veil-install.ps1" -BinDir "$env:ProgramFiles\Veil" -NoModifyPath
```

If execution policy blocks scripts, use an approved installation method
for the release archive. Keep corporate protections enabled. Place the
service executable in a protected directory such as `Program Files` where
ordinary users cannot modify it.

Create a data directory and grant access only to SYSTEM and administrators.
The SIDs work across Windows languages.

```powershell
$exe = "$env:ProgramFiles\Veil\veil-cli.exe"
$data = "$env:ProgramData\Veil"
$cfg = "$data\node.toml"
New-Item -ItemType Directory -Force $data
icacls $data /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F'
& $exe --version
& $exe config init $cfg --difficulty 24
& $exe -c $cfg config set identity.role core
& $exe -c $cfg config set global.bootstrap true
& $exe -c $cfg config set global.admin_socket 'tcp://127.0.0.1:0?runtime_dir=C:/ProgramData/Veil/admin'
& $exe -c $cfg listen list
& $exe -c $cfg listen add tcp://0.0.0.0:9000 --advertise tcp://203.0.113.10:9000
& $exe -c $cfg listen add quic://0.0.0.0:8443 --advertise quic://203.0.113.10:8443
& $exe -c $cfg config validate
```

As on Linux, replace the public address and avoid duplicate listeners.
If `node.toml` exists, skip `config init` and inspect the existing file
first. Adjust `C:/ProgramData/Veil/admin` if your system drive differs.
Use absolute state paths under the data directory because the service
and PowerShell have different working directories.

Allow these ports through Windows Firewall and your router or provider.

```powershell
New-NetFirewallRule -DisplayName 'Veil TCP 9000' -Direction Inbound -Action Allow -Protocol TCP -LocalPort 9000
New-NetFirewallRule -DisplayName 'Veil QUIC 8443' -Direction Inbound -Action Allow -Protocol UDP -LocalPort 8443
```

First test a foreground launch.

```powershell
& $exe -c $cfg node run --foreground
# In a second elevated PowerShell with the same $exe and $cfg
& $exe -c $cfg node show
& $exe -c $cfg bootstrap invite --qr
```

Stop the foreground node with Ctrl+C and install the service.

```powershell
& $exe service install --config $cfg
Start-Service VeilNode
Get-Service VeilNode
& $exe -c $cfg node health
& $exe -c $cfg sessions list
```

The service name is `VeilNode`. For startup failures, check
`C:\ProgramData\Veil\veil-service.log`, the executable and configuration paths,
SYSTEM permissions and absolute state paths. Keep TCP administration local
and token files in `admin` private. To upgrade, stop `VeilNode`, save the
binary, configuration and data, replace the binary, then restart and repeat
the checks. These commands follow the CLI interface. The Windows 10 service
has not been tested in this review.
