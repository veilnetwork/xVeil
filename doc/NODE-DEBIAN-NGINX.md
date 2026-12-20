# Run a Veil node on Debian with nginx and no Docker

Traffic follows this path through the proxy.

`xVeil → wss://node.example.org:9443/veil → nginx → ws://127.0.0.1:9080/veil → Veil`

Use Debian with systemd and a dedicated domain. Replace `node.example.org`
with your own domain **in every command and file**. You need SSH with sudo,
DNS A or AAAA records pointing to the server and public TCP ports 80 and 9443.
Publish AAAA only if IPv6 works. Forward these ports if the server is behind NAT.

The node generates its own keys locally, routes encrypted traffic and can
serve as a network entry point. It neither manages user accounts nor stores
plaintext conversations. xVeil creates its identity locally and independently
of the server. See the [node overview](NODE-SETUP.md#1-what-runs-where).

nginx terminates HTTPS and proxies WebSocket connections. The HTTP
`proxy_pass` directive requires a WebSocket listener here. Raw TCP, obfs4
and QUIC ports are incompatible with that directive. Direct QUIC can run
separately outside this HTTP block. WSS runs over TCP, so a lost packet
can delay subsequent data. Call quality still depends on the network.

The example uses public TCP port **9443**. Veil 0.12.13 also supports the
standard WSS port **443**. To use it, replace 9443 consistently in nginx,
firewall rules, port forwarding and the `--advertise` address.

## 1. Install dependencies and the CLI

```sh
sudo apt update
sudo apt install ca-certificates curl nginx certbot less nano openssl
workdir=$(mktemp -d) || exit 1
curl --proto '=https' --tlsv1.2 -fsSL \
  https://raw.githubusercontent.com/veilnetwork/veil/main/scripts/install.sh \
  -o "$workdir/veil-install.sh"
less "$workdir/veil-install.sh"
sudo sh "$workdir/veil-install.sh" --prefix /usr/local --no-modify-path --no-quickstart --yes
/usr/local/bin/veil-cli --version
```

The installer downloads a prebuilt release and verifies checksums. No Rust
compiler is needed. To pin a version, use `--version X.Y.Z` with the number from
[Veil releases](https://github.com/veilnetwork/veil/releases).
If nginx already hosts sites, back up its configuration and choose an unused
domain. Leave existing `server` blocks intact.

## 2. Prepare keys and configuration

For a fresh installation, run the following.

```sh
sudo useradd --system --home-dir /var/lib/veil --no-create-home --shell /usr/sbin/nologin veil
sudo install -d -m 0700 -o veil -g veil /var/lib/veil
sudo -u veil /usr/local/bin/veil-cli config init /var/lib/veil/node.toml --difficulty 24
sudo chmod 0600 /var/lib/veil/node.toml
sudo -u veil /usr/local/bin/veil-cli -c /var/lib/veil/node.toml config set identity.role core
sudo -u veil /usr/local/bin/veil-cli -c /var/lib/veil/node.toml config set global.admin_socket unix:///var/lib/veil/admin.sock
sudo -u veil /usr/local/bin/veil-cli -c /var/lib/veil/node.toml config set global.bootstrap true
sudo -u veil /usr/local/bin/veil-cli -c /var/lib/veil/node.toml listen list
sudo -u veil /usr/local/bin/veil-cli -c /var/lib/veil/node.toml \
  listen add ws://127.0.0.1:9080/veil --advertise wss://node.example.org:9443/veil
sudo -u veil /usr/local/bin/veil-cli -c /var/lib/veil/node.toml config validate
```

Initial proof of work can take some time. If the `veil` account or configuration
already exists, back it up and skip the corresponding creation step.
Avoid `config init --force` when upgrading because it can replace the node identity.

Inspect `listen list` for the local WS listener above. Add it only once.
Review whether you still need any other listeners. Public invitations use
the first one by default. Keep the administration socket and port 9080
private. The internal `ws://127.0.0.1` endpoint needs no Veil TLS keys.
nginx holds the HTTPS certificate.

## 3. Configure HTTP for certificate issuance

```sh
sudo install -d -m 0755 /var/www/veil-acme/.well-known/acme-challenge
sudo nano /etc/nginx/sites-available/veil
```

In nano, press Ctrl+O and Enter to save, then Ctrl+X to exit.

At this stage, use the following contents for `/etc/nginx/sites-available/veil`.

```nginx
server {
    listen 80;
    server_name node.example.org;
    location /.well-known/acme-challenge/ {
        root /var/www/veil-acme;
    }
    location / { return 404; }
}
```

```sh
sudo ln -s /etc/nginx/sites-available/veil /etc/nginx/sites-enabled/veil
sudo nginx -t
sudo systemctl enable --now nginx
sudo systemctl reload nginx
sudo certbot certonly --webroot -w /var/www/veil-acme -d node.example.org
```

Skip `ln -s` if the link already exists. Provide certbot with your email address
for certificate notices. Domain validation requires DNS pointing to this server
and port 80 reachable from the Internet. Check the cloud firewall separately
from the operating system firewall. With UFW, preserve SSH access before
allowing `80/tcp` and `9443/tcp`. Review the rules before enabling UFW.

## 4. Add HTTPS and WebSocket

Replace the nginx file with the following. Substitute your domain in the
certificate paths too.

```nginx
server {
    listen 80;
    server_name node.example.org;
    location /.well-known/acme-challenge/ { root /var/www/veil-acme; }
    location / { return 301 https://$host:9443$request_uri; }
}

server {
    listen 9443 ssl;
    server_name node.example.org;
    ssl_certificate /etc/letsencrypt/live/node.example.org/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/node.example.org/privkey.pem;
    ssl_protocols TLSv1.2 TLSv1.3;

    location = /veil {
        proxy_pass http://127.0.0.1:9080;
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host $host;
        proxy_buffering off;
        proxy_read_timeout 3600s;
        proxy_send_timeout 3600s;
        access_log off;
    }
    location / { return 404; }
}
```

Leaving the trailing slash off `proxy_pass` preserves `/veil` upstream.
WebSocket requires the Upgrade and Connection headers. The longer read
timeout keeps quiet connections open beyond nginx's default 60 seconds.
Avoid HTTP Basic Auth and browser challenges on this route. The Veil
client cannot complete an interactive login. Veil authenticates the nodes.
nginx sees the source address and TLS metadata. The HTTPS certificate
and Veil identity serve separate purposes.

```sh
sudo nginx -t
sudo systemctl reload nginx
sudo install -d /etc/letsencrypt/renewal-hooks/deploy
sudo nano /etc/letsencrypt/renewal-hooks/deploy/reload-nginx.sh
```

Use this renewal hook.

```sh
#!/bin/sh
set -eu
/usr/sbin/nginx -t
/bin/systemctl reload nginx
```

```sh
sudo chmod 0755 /etc/letsencrypt/renewal-hooks/deploy/reload-nginx.sh
sudo systemctl enable --now certbot.timer
sudo certbot renew --dry-run
```

## 5. Start Veil as a service

Open `sudo nano /etc/systemd/system/veil.service` and save the following service settings.

```ini
[Unit]
Description=Veil core node behind nginx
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
sudo systemctl enable --now veil
sudo systemctl status veil --no-pager
sudo journalctl -u veil -n 60 --no-pager
sudo -u veil /usr/local/bin/veil-cli -c /var/lib/veil/node.toml node health
sudo -u veil /usr/local/bin/veil-cli -c /var/lib/veil/node.toml node listens
sudo ss -lntp
```

For this entry point, `ss` should show nginx listening on ports 80 and 9443
and Veil only on **127.0.0.1:9080**. Keep persistent state paths under
`/var/lib/veil`, the directory writable by this service. For configuration
signing and backups see [Operations](https://github.com/veilnetwork/veil/blob/main/docs/en/OPERATIONS.md).

## 6. Verify the entry point and connect the app

From another machine with the CLI installed, test the transport.

```sh
veil-cli debug transport connect wss://node.example.org:9443/veil
```

A successful connection alone cannot establish message delivery or call quality.
Generate a public invitation on the server.

```sh
sudo -u veil /usr/local/bin/veil-cli -c /var/lib/veil/node.toml bootstrap invite --qr
```

Use `veil-cli bootstrap decode --uri 'veil:bootstrap?…'` to verify that the
invitation contains **wss://node.example.org:9443/veil**. A loopback address
will fail from outside. If the wrong listener appears, correct the listener
list or order. In xVeil, open network settings, add an entry point and
paste the invitation or scan the QR code. Check messages and calls both ways.

Share only the public invitation. Keep `node.toml`, private keys and backups
private. Other clients can use different entry points as long as a route
to the contact exists. For a private segment without public discovery,
see [the node guide](NODE-SETUP.md#7-connect-xveil-and-other-nodes).

## Troubleshooting

- **Certificate issuance failed.** Check DNS, AAAA and external access to port 80.
- **nginx 502.** Check whether Veil is running on the expected address and
  port using `node listens`, `ss`, `journalctl -u veil` and `/var/log/nginx/error.log`.
- **404 or Upgrade error.** Check the exact `/veil` path, WebSocket headers and WS backend.
- **Certificate error.** Check the domain, expiry and full chain. Leave certificate verification enabled.
- **Connected but contact unavailable.** Inspect the node's peers, routes and
  contact addresses. Successful TLS and an nginx page cannot establish peer reachability.

Before upgrading, back up the keys and configuration. Install the new CLI,
run `sudo systemctl restart veil` and repeat the checks. Veil updates do not
require replacing nginx.

These settings follow the CLI and transport code. Verify DNS and certificate
issuance on your server. See the [nginx WebSocket proxy documentation](https://nginx.org/en/docs/http/websocket.html).
