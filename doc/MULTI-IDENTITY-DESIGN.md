# Multi-identity & deniability — design

[Русский](MULTI-IDENTITY-DESIGN-RU.md)

**Implementation check · 2026-12-20**

This document preserves the original hidden-space threat model and staged
implementation history. The checklist is a set of goals, not a guarantee.
New identities default to visible encrypted storage. Hidden and unencrypted
storage are separate choices. An unencrypted master exposes all linked keys.
See [security notes](SECURITY-NOTES.md) and [storage modes](STORAGE-MODES.md).
[KeepAllOnlineController](../lib/state/keep_all_online_controller.dart) defaults
to true, respecting explicit settings. [AppController](../lib/state/app_controller.dart)
manages unlock and session transitions. [MultiIdentitySession](../lib/state/multi_identity_session.dart)
coordinates nodes. Onion routing cannot guarantee unlinkability.

---

Original status: **draft for review** (before implementation). Supersedes the interim crash-fix
in `_createOrOpen` (commit 93a4430), which only prevents a crash and is *not*
the target behaviour.

## 1. Goal

One container **file** holds N **identities**, each keyed by its own password,
and an adversary who seizes the device **cannot tell how many identities exist**
(or that more than one does). This is the whole point of hidden-volume: spaces
are indistinguishable from garbage padding. xVeil must not undo that at any
other layer.

Concretely, "create a new identity" must add a *new parallel deniable space* to
the existing container — not fail, not adopt the old one, not create a second
file.

## 2. Threat model (what the adversary must NOT learn)

Adversary = has the device at rest, full disk image, one coerced password
(duress). They must not be able to prove, from anything on disk, that:

- more than one identity exists;
- a *specific* identity (node_id, username, contacts) exists;
- which spaces are "real" vs decoy.

A coerced password reveals **only the one space it opens**. Everything else stays
indistinguishable from padding.

**Duress decoy (master level).** The user pre-configures a *decoy master* space
with plausible identities and "correct"-looking chats. Under coercion they give
the **duress password**, which opens the decoy master. Its roster lists only
identities that are **safe to reveal** — pure decoys and/or *shared innocuous*
identities (e.g. a real "relatives" identity also kept in the real master, §3b);
**never** the real master or any sensitive identity. So coercion yields a
believable, complete-looking setup — including some genuine harmless chats —
while revealing nothing sensitive. The decoy master and the real master are
separate spaces; a sensitive identity is never referenced from the decoy.

## 3. Core principle: identity ≡ space

An **identity** is exactly one hidden-volume space. Everything that identifies
the user lives **inside** that space:

- storage: messages, contacts, settings, files (already there);
- **the veil node keypair** (Ed25519 private/public, node_id, PoW nonce);
- node parameters needed to boot (listener, ipc, mining params);
- username + its PoW claim.

Selecting an identity = unlocking its space with its password. There is **no
enumerable list of identities on disk or outside a master space** — that would
break deniability. Unlock is password-only; a non-matching password is
`AuthFailed`, indistinguishable from "no such space" (invariant already honoured
by the lock screen).

## 3b. Two unlock modes: single identity and master

A password can open either kind of space (indistinguishable from outside):

- **Identity password → one identity.** Opens that identity's space directly.
  The simple, single-identity user never needs a master.
- **Master password → a roster of identities.** A **master space** is an
  app-layer space whose contents are a roster: a list of
  `{label, child SpaceKeys}` entries pointing at identity spaces it manages. The
  master opens any child via `open_space_with_keys(child_keys)` — no per-child
  password prompt. From a master session the user can see, switch between, and
  act as any identity in the roster.

The roster lives **inside** the master space (encrypted, deniable), never on
disk. Identity spaces remain openable *directly* by their own password too (so
the same identity works in single mode and as a master's child).

**A child may belong to several rosters.** The same identity's `SpaceKeys` can
be recorded in more than one master — e.g. an innocuous "relatives" identity
that lives in *both* the real master and the decoy master. Under duress the
decoy then shows genuine, believable chats (real conversations with real people),
which makes the decoy far more convincing, while the sensitive identities stay
hidden. This is safe because of one invariant:

> **References are one-directional: master → child. A child never references its
> master(s).** Identity spaces are reference-free leaves, so opening one reveals
> nothing about which masters point at it or whether other masters exist.

Caveat for the user: a shared child's **full content is exposed** whenever any
master that lists it is opened — including under duress. So only share genuinely
innocuous identities into a decoy; never one whose chats could implicate you or
hint at the hidden set.

## 3c. Acting as an identity (send-as)

Every **conversation is owned by exactly one local identity** — the node it is
conducted under — and is stored in that identity's space. Starting a chat
prompts "as which identity?" (in master mode; trivial in single mode). Messages
to that conversation always send via the owning identity's veil node, so a
contact only ever sees the node_id you chose for them. A reply arrives on the
identity it was addressed to and lands in that identity's space.

Resolved (§7b): BOTH are shipped. The initial default was **one active node** that you switch
(simpler, smaller network surface). The opt-in `keepAllOnline` setting runs **all
roster identities' nodes simultaneously** (you receive on every identity at once,
instant switch) — heavier and more correlatable, so it was initially OFF by default and
sensitive identities can be marked anonymous (onion) to stay uncorrelated.

## 4. On-disk artifact audit — what leaks today

| Artifact | Identity-bearing? | Target |
|---|---|---|
| hidden-volume container (one file) | No — deniable by design | **keep** |
| `config.toml` `[Identity].private_key` / `public_key` / `node_id` / `nonce` | **YES — plaintext private key + node_id on disk** | **must move INTO the space**; node boots from in-memory config |
| `config.toml` listener / ipc / bootstrap / transport | Partly (ports, bootstrap peers) | derive at boot from in-space params + ephemeral runtime values |
| veil node runtime state (DHT) | Potentially | already in-memory (rocksdb made opt-in); **audit** for any disk writes |
| veil logs / `admin_socket` / `ipc.socket_uri` paths | Path names can hint | ephemeral per-session paths, no identity in the name; no secrets in logs |
| `shared_preferences` "onboarded" bool | No (only "app was set up") | keep (per SECURITY-NOTES) |

The headline leak is `[Identity].private_key` sitting in a plaintext file. Even
with multi-space storage, that file alone proves an identity exists. So the
storage change (§6.1) is **necessary but not sufficient** — the node-boot change
(§6.2) is what actually closes the leak. Build them together or deniability is
only half-real (this is why "design the whole thing first").

## 5. Lifecycle flows

**First run / first identity**
1. Pick password P1.
2. `HvSpace.create(path, P1)` → fresh container + first space.
3. Mine the veil node identity **in-process** (PoW; see §6.2 `veil_config_init`).
4. Write the node keypair + params into the space (a `node:identity` KV blob).
5. Boot the embedded node from that in-memory keypair (no file).

**Create an additional identity (the case that crashes today)**
1. Pick a *new* password P2 (must differ from P1; the model can't dedupe
   deniably — see §7).
2. `add_space(path, P2)` → new parallel space in the same file (§6.1).
3. Mine + store node identity in the new space (as above).

**Unlock (either mode — the app can't tell which kind a password opens)**
1. Enter password → `open_space(password)`. No match → `AuthFailed` → generic
   "wrong password". (No hint about how many spaces exist, or whether this is an
   identity or a master.)
2. Inspect the opened space: identity space → boot its node (read `node:identity`,
   boot in memory). Master space → load the roster; the user picks an identity to
   act as, the app opens that child via `open_space_with_keys` and boots its node.

**Create / configure a master**
1. Under a master session (or at master creation), `add_space(master_password)`
   creates the master space; its roster starts empty.
2. Adding an identity to the master: create the identity space (as above) and
   record its label + `SpaceKeys` in the master roster. The app has the child
   keys at creation time, so no separate password round-trip is needed.
3. **Decoy master:** same mechanism with the duress password; populate its roster
   with decoy identities and/or *shared innocuous* identities (a real child can be
   added to both rosters — §3b). The app must never write a *sensitive* child's
   keys into the decoy roster (enforced by keeping master sessions separate — you
   build the decoy while *in* the decoy master, and choose which children to add).

**Lock**
1. Stop the node(s), zeroize key material (including any cached child SpaceKeys),
   close the space(s).

## 6. Required changes, by layer

### 6.1 hidden-volume FFI — `add_space` (small, reuses audited paths)
Core already has `Container::create_space(password)` (adds a parallel space,
errors `SpaceAlreadyExists` on password collision) and the rt helper
`OwnedSpace::wrap_create` (calls `create_space`). The FFI only exposes
fresh-container `create` and existing-space `open`. Add one constructor:

```rust
// open an EXISTING container, then create a NEW space in it
let container = Box::new(Container::open(&p)?);
let inner = OwnedSpace::wrap_create(container, &password)?; // create_space
```

Then `HvSpace.addSpace(...)` in the Flutter plugin + regen bindings. xVeil
`_createOrOpen` (create=true): file absent → `create`; file present →
`add_space`; `SpaceAlreadyExists` → adopt via `open`. Per hidden-volume
conventions: CHANGELOG `[Unreleased]`, EN↔RU doc actualization, a test.

**Also required for the master model (all backed by existing core):**
- `open_with_keys(path, SpaceKeys)` — exposes `Container::open_space_with_keys`
  (mod.rs:469) so a master opens its children without their passwords.
- A way to **materialize a child's `SpaceKeys`** for the master to store —
  either export from an open handle or derive from the child password at
  creation time (`SpaceKeys` = derive.rs:48). These keys are sensitive
  (per-space decryption root); they live only inside the master space.
  `SpaceKeys` must cross the FFI as opaque bytes, never logged.

### 6.2 veil — boot the node without a disk config (the deniability-critical part)
Today `veil_node_start(config_path)` reads a **file**, and `veil-cli config init`
writes the mined `[Identity]` (Ed25519 `private_key` + `node_id` + PoW `nonce`)
into that file. Both must change so keys never touch disk.

- **`veil_config_init` (in-process identity mining)** — expose what
  `veil-cli config init` does (keypair via `crypto::generate_keypair`, ≥24-bit
  PoW nonce mining) as an FFI that **returns** the identity material in memory
  instead of writing a config file. xVeil stores it in the space's
  `node:identity` blob. Security-critical; mobile onboarding needs it anyway.
- **Boot from in-memory identity — DECIDED: variant A (the intended messenger
  flow).** `AdminCommand::ApplyConfig { toml_content, persist: false }` is
  documented verbatim for the "messenger build … stores config in a secure
  backend, not the filesystem, pushes it to the embedded daemon at startup" and
  "deferred-init: daemon boots without an identity, binds only the admin socket,
  this command provides the config that promotes it to full operation" cases. It
  validates, re-initialises the node (identity included, same path as Reload),
  and applies **in-memory** (a `apply_config_inmemory_updates_runtime_without_disk_write`
  test exists). So: `veil_node_start_deferred` → push the space-stored config via
  ApplyConfig over admin IPC → real identity adopted, nothing on disk. **No
  boot-from-bytes FFI needed.**
  - *Remaining veil glue:* xVeil must send ApplyConfig to the deferred node's
    admin socket. Cleanest is a small FFI `veil_node_apply_config(node, toml)`
    that connects to the node's admin socket in-process (so Dart doesn't speak
    the admin protocol); the deferred stub config's admin-socket path must be
    known/ephemeral.

Also audit: the embedded node must not persist identity-bearing state to disk —
admin/ipc socket **paths** must be ephemeral and identity-free, DHT is in-memory
already (rocksdb opt-in), confirm no peer cache / logs leak.

### 6.3 xVeil — wiring
- Storage: `node:identity` blob read/write in the space; `_createOrOpen` uses
  `add_space` (replacing the interim stop-gap).
- Boot: `RealVeilStack` reads node keys from the unlocked space and starts the
  embedded node via the in-memory boot FFI, instead of pointing at a config file.
- Onboarding: "create identity" mines in-process (progress UI) and stores into
  the (new) space.
- One active identity at a time (see §7).

## 7. Decisions (updated per review 2026-06-15)

1. **Both modes supported** (confirmed): single identity *and* a master space
   that manages several. Plus an explicit **send-as-identity** mechanism: each
   conversation is owned by one identity; starting a chat picks the identity
   (§3c).
2. **Master mode node activation — DECIDED: one active node + fast switch.**
   Only the active identity is online; switching identity swaps the running node.
   The data model is per-identity from the start, so running all roster nodes
   simultaneously can be enabled later (Phase 3) without a schema change.
3. **Distinct password per identity** (confirmed): the model can't deniably
   dedupe passwords (AuthFailed conflation); UX steers to distinct passwords,
   `add_space` adopts on exact `SpaceAlreadyExists` collision.
4. **Decoy / duress is in scope (master level)** (confirmed): a duress password
   opens a pre-built **decoy master** whose roster holds only decoy identities
   with plausible chats; it never references the real master/identities (§2, §5).
5. **Username/PoW + node keypair** live inside each identity's space.

## 7b. Phase 3 — simultaneous nodes (all identities online), status

User chose **path B = multispace in the hidden-volume core**. Built + tested:

- **hidden-volume core `MultiSpace`** — host N spaces of one container open at
  once under the single exclusive lock; `Space::from_state`/`into_state` seam +
  `MultiSpace::with_space` binds one space to the file per op (writes serialize
  in-core). `MultiSpaceHandle` FFI + `HvMultiSpace` Dart binding.
- **xVeil storage** — `MultiSpaceBacking` + `MultiSpaceKvLogStore` (N
  `KvLogStore` views over one backing); `HiddenVolumeStorage.fromStore`.
- **Per-identity anonymous routing (FUNCTIONAL)** — `RosterEntry.anonymous` →
  `spec.anonymous` → `startDeniable(anonymous:)` → `startDeferred(anonymous:)`,
  which arms `[anonymity]` in veil's **stub BOOT config** (`veil_node_start_deferred`
  gained a `bool anonymous`). This is the load-bearing detail: veil pins
  `[anonymity]` at node start and a reload does NOT re-apply it, so the earlier
  approach of appending `[anonymity]` to the *applied* config was a silent no-op.
  The device x25519 key is `load_or_create` (independent of identity) and the
  onion descriptor is sealed against the LIVE identity, so a deferred node armed
  anonymous becomes onion-reachable under its REAL identity once apply-config
  promotes it. Opt-in per identity — set at Add-identity AND toggleable later for
  an existing identity (`AppController.setIdentityAnonymous`, onion icon in the
  switcher); takes effect on that identity's next node boot. Verified at the
  config + runtime level (`anonymity.onion_service_hops` is `Some` on the
  anonymous stub); a true network e2e (2nd node resolving the descriptor over a
  relay) still wants a multi-node harness. NOTE: `composeConfig(anonymous:)` MUST
  match `startDeferred(anonymous:)` — the applied config's `[anonymity]` is kept
  consistent with the boot state only to avoid veil's `config.anonymity.
  reload_ignored` warning, not because it does the arming.
- **`MultiIdentitySession`** (lib/state) — boots N nodes (own port + runtime
  dir) AND wires a `MessagingService` per identity (transport + storage), so
  every identity receives + persists concurrently. `IdentityNode` abstraction
  makes it unit-testable (a message to one identity's transport lands in ITS
  storage, not another's).
- **Setting** `keepAllOnline` + container path threaded into
  `DeniableBootConfig.storePath`. Default **ON** since 2026-07-11 (user
  decision: all-online is the NORM of a master session — instant switch, no
  identity drops offline). OFF remains the strict-unlinkability opt-out: with
  every node co-located on one device, an observer can correlate the master's
  identities; one-active keeps only the active identity on the network. Either
  way, marking an identity `anonymous` routes it over onion and reduces
  linkability even when always-on. Resource note: all-online runs N nodes at
  once — acceptable on desktop, noticeable on mobile (battery/RAM); an explicit
  pref (either value) always wins over the default.

**DONE (the invasive finish — shipped + observed working live):** the session is
wired into `AppController`: on master unlock + `keepAllOnline` + storePath, it
opens `HvMultiSpaceBacking(storePath)` → `bootAll(roster)` (`_enterAllOnline`,
with a try/catch fallback to the one-active picker so a boot failure never strands
the user); the UI's data source follows the ACTIVE identity —
conversations/messages/contacts/messaging providers select the active identity's
session storage + its `MessagingService` via `activeIdentityProvider` (not the
global one), and `switchIdentity` repoints them with NO node teardown (all stay
online — instant switch); `realStackProvider` → active stack; `lock` →
`session.disposeAll()`. Per-identity listen ports are offset (`listenPortBase + 1
+ i`) so the N nodes don't collide and don't reuse a just-freed port. Live log
showed two distinct nodes/invites up concurrently. Switching in one-active mode
(keepAllOnline OFF) still reboots the node (a brief "preparing" delay); all-online
avoids that — see the slow-switch note in the embedded-node memory.

## 8. Phasing

- **Phase 1 (closes the leak — single identity, fully deniable):** `add_space`
  FFI + storage wiring + node keypair in-space + in-memory node boot + in-process
  mining. After this, §2's invariant holds for one identity. Do **not** ship
  multi-identity storage without the node-boot half, or §4's headline leak
  remains.
- **Phase 2 (master + send-as + decoy):**
  - ✅ **`open_with_keys` + `SpaceKeys` export FFI — DONE** (hidden-volume): core
    `Space::space_keys`, FFI `SpaceHandle::open_with_keys`/`space_keys` (sync +
    async), typed Dart `HvSpace.openWithKeys`/`spaceKeys`. Round-trip tested
    (export → keys-only reopen → same data; Malformed/AuthFailed paths) against
    the native dylib. `SpaceKeys` = 64 opaque bytes (`container_id ‖ aead_root`),
    sensitive — kept only inside a master space, never logged.
  - ✅ **Data + service layer — DONE** (xVeil, additive, single-identity flow
    untouched): `RosterEntry` + `Storage.saveRoster/loadRoster` (master-vs-
    identity discriminator); the keys seam (`KvLogStore.exportKeys`,
    `KeysSpaceOpener`, `Storage.exportSpaceKeys`,
    `HiddenVolumeStorage.openWithKeys`); and `MasterVault`
    (`children/addChild/linkChild/openChild/removeChild`), keys-based —
    replaces the pre-FFI password-storing interim. Fully unit-tested via a
    multi-space fake container.
  - ✅ **App integration — DONE** (2026-06-15): master detection after unlock →
    identity picker; switch identity (node swap, one space open at a time);
    **add identity / convert single→master** with the chosen password model
    (master password + per-identity passwords; clash guard so a master password
    can't corrupt an identity space); **decoy/duress master** (separate duress
    password, shares only chosen safe identities, clash guard so it can't
    overwrite the real master). Per-identity conversations are inherent (each
    identity = its own space); send-as = the active identity. Screens:
    IdentityPicker / AddIdentity / DecoyMaster. Phase 3 (all-online) also shipped
    (§7b). ~150 tests green; single-identity flow verified unchanged.
    **CRITICAL FIX (2026-06-16):** `addIdentity` rebuilt the roster from in-memory
    state and OVERWROTE the master — when that state was stale (after an
    all-online session or a relaunch) it silently dropped the other identities, a
    lockout/data-loss bug the user hit. Fixed: read the master's ON-DISK roster
    and APPEND; tear down the all-online session first (it holds the lock); reject
    a duplicate label; guard the first-conversion against orphaning the existing
    identity. Also added: irreversible "Clear all data" wipe (typed-phrase gate)
    on the lock screen. **Still needs: manual end-to-end run on a real native
    build** (create master, add identities reusing the master password, switch,
    decoy under duress; confirm all passwords open).
  - ⚠️ **Constraint found via real-container test (2026-06-15):** the native
    container takes an **exclusive per-file flock** — only ONE space per
    container is open at a time. So the master and a child cannot be open
    simultaneously; `MasterVault.addChild/openChild` (which do) work against the
    in-memory fake but raise `HvException.Busy` on a real container. The
    integration must serialize open/close (close master → open child → reopen
    master to persist) — which dovetails with the "one active identity + fast
    switch" decision. The in-memory fake should grow a lock model so unit tests
    catch this. (Backed by the passing real-container test
    `master roster + openWithKeys, one space open at a time`.)
- **Phase 3:** simultaneous per-identity nodes, multi-device sync.

## 9. Deniability invariant checklist (acceptance)

- [ ] No plaintext private key or node_id anywhere on disk.
- [ ] No file whose presence/contents proves a specific identity exists.
- [ ] Count of identities not derivable from the container or any sidecar.
- [ ] A single coerced password opens exactly one space and reveals nothing
      about the others.
- [ ] The decoy master's roster references only safe-to-reveal identities (pure
      decoys + shared innocuous ones); opening it under duress cannot reach the
      real master or any sensitive identity.
- [ ] References are one-directional (master → child); a child never references a
      master, so a shared child reveals nothing about which masters list it or
      whether others exist.
- [ ] A master and its child rosters live only inside spaces — no on-disk index,
      no cross-space reference an adversary could follow.
- [ ] Node runtime writes nothing identity-bearing to disk.
- [ ] Lock screen does not distinguish wrong-password from no-space.
