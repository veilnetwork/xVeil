# Running two xVeil clients on macOS

A packaged xVeil client normally starts Veil **in process** after you unlock
an identity. You can use that same path for a manual chat test. No external
`veil-cli` or node configuration file is required. For automated tests using
a local relay, see [the multi-device harness](../test/e2e/README.md).

## Start two test profiles

Follow the [macOS build instructions](../BUILDING.md#macos) to prepare the native
dependencies. From the repository root, build a debug app.

```sh
export TMPDIR=/private/tmp/
python3 builder.py macos --debug
```

Use a clean shell without node, library or storage overrides. Run each command
in a **separate terminal** from the repository root. Choose unused profile
names and ports. The examples reuse the same test data on subsequent launches.

```sh
TMPDIR=/private/tmp/ XVEIL_LISTEN_PORT=19101 XVEIL_METRICS_PORT=19201 \
  build/macos/Build/Products/Debug/xveil.app/Contents/MacOS/xveil --profile demo-a
```

```sh
TMPDIR=/private/tmp/ XVEIL_LISTEN_PORT=19102 XVEIL_METRICS_PORT=19202 \
  build/macos/Build/Products/Debug/xveil.app/Contents/MacOS/xveil --profile demo-b
```

Profiles separate preferences and storage. **They do not isolate the network.**
Each client can contact peers according to its build and discovery settings.
Use test identities and avoid personal data. For a private test, choose the
local harness above.

1. Complete onboarding in each window and check that both nodes can reach
   the same network. Debug builds use [testnet by default](../lib/data/node/network_flavor.dart).
2. In the first window, open **Add contact** and copy your invite from the
   sharing tab.
3. In the second window, paste the invite into the add tab and send a request.
   Accept it in the first window.
4. Send a different message in each direction and check it appears in the
   other window. The peer count alone does not establish delivery.
5. Quit both test clients when finished. Closing a window may leave a desktop
   client running in the tray.

## Desktop development overrides

On macOS, Linux and Windows, setting **both** `XVEIL_VEIL_CLI` and
`XVEIL_VEIL_CONFIG` selects the config-file startup path in
[`main.dart`](../lib/main.dart). It starts a node at launch. Give each
instance its own config, listener and IPC endpoint. Leave the node stopped
before launching the client so it can own the listener and socket.

| Variable | Effect |
|---|---|
| `XVEIL_VEIL_CLI` | Path to the matching `veil-cli` executable. The config-file path normally starts it as a subprocess. |
| `XVEIL_VEIL_CONFIG` | Path to the node configuration. Enable IPC and configure the app socket as `app.sock` beside the config on macOS. |
| `XVEIL_NODE_MODE=embedded` | Run this config in process. The two variables above still select config-file startup. |
| `XVEIL_PROFILE` | Choose a profile for this launch. A valid desktop `--profile` argument takes precedence. |
| `XVEIL_STORE_PATH` | Override the container path. Managed stores live under `visible-storage` in its parent directory. Different filenames in one directory can still share this location. Use separate profiles and directories. |
| `VEIL_FFI_DYLIB`, `XVEIL_HV_DYLIB` | Absolute paths to trusted Veil and hidden-volume libraries for development. |

**Legacy helper warning.** `scripts/dev-real-pair.sh` runs a broad
`pkill -f "veil-cli.*node run"` before starting its two nodes. It can stop
unrelated local nodes. The two-profile procedure above does not use this script.
