# xVeil documentation

## Getting started

- [Download and install xVeil](../INSTALL.md#english) — choose a package for Android, Windows or Linux. Build locally for macOS and iOS.
- [Keep chatting during a Veil outage](CHAT-RECOVERY.md) — prepare Yggdrasil, Nostr or a temporary relay in the native development build.
- [Try the browser preview](../browser/README-EN.md) — create a test identity, exchange invitations and send a message. The browser finds a public node automatically.

## Identity and data

- [Storage modes](STORAGE-MODES.md) — compare what each mode stores and what is visible on the device.
- [Security and recovery](SECURITY-NOTES.md) — learn what a recovery certificate restores, what to back up separately and what other participants can see.

## Running a node

You can chat without running a server. These guides are for node operators.

- [Connect a server by QR code](NODE-CONNECT-QR.md) — set up a node from the app.
- [Run your own Veil node](NODE-SETUP.md) — install the CLI, configure the service and check connectivity.
- [Debian and nginx](NODE-DEBIAN-NGINX.md) — provide a secure WebSocket endpoint on your domain.
- [Certificates and replica leases](PUBLICATION-TIME-OPERATIONS.md) — understand node clocks and configure a standalone verifier.

## Development

- [Build the app](../BUILDING.md#english) — tools, dependencies and commands for each platform.
- [Web technical reference](../browser/README-EN.md#network-settings) — node discovery, device linking, sync, calls and interoperability checks.
- [Build the browser preview](../browser/BUILDING-EN.md) — check the WebAssembly package and cache updates in Chrome.
- [Test a conversation on macOS](REAL-MODE.md) — run two separate profiles on one Mac.
- [Architecture](ARCHITECTURE.md) — find the implementation of each component.
- [Architecture decisions and protocols](DESIGN.md) — synchronization, delivery, media, communities and verification records.
- [Headless daemon](HEADLESS-DAEMON.md) — run xVeil without a graphical interface.
- [Update the documentation](WEBSITE-EN.md) — edit both languages and preview the site locally.

These guides track the main branch. For a particular release, open its
[tag in the xVeil repository](https://github.com/veilnetwork/xVeil/tags).
