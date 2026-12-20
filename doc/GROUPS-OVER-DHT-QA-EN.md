# Group chats over a Kademlia DHT

[Русский](GROUPS-OVER-DHT-QA.md)

## Implementation status in xVeil

This note compares alternatives. The pseudocode, role names and group sizes below describe hypotheses and rough estimates. They do not specify xVeil's wire format or measured capacity. [GroupService](../lib/state/group_service.dart) folds a signed control log. The [provider wiring](../lib/state/group_service_providers.dart) passes snapshots to [MessagingService](../lib/state/messaging_core.dart) for individual peers. See [group synchronization](GROUP-XOR-SYNC.md) and [media delivery](GROUPS-CONTENT-PATH.md). The GossipSub, MLS and validator proposals below are alternatives to evaluate.

**Question.** Suppose a decentralized Kademlia network assigns each participant a unique address. How could group chats work? What are the trade-offs, restrictions and maximum numbers of participants?

## Short answer

For a group chat over Kademlia, reserve the DHT for discovery and pointers.

* **Discovery** finds members, providers and relays.
* **Routing hints** indicate where history is stored.
* **Published pointers** map `group_id -> current metadata head`.
* **Provider records** identify peers serving group history.

The chat itself can use several layers.

```text
Identity / node address
    ↓
Kademlia DHT: discovery, provider records, bootstrap
    ↓
PubSub / gossip / tree multicast: live messages
    ↓
append-only log / CRDT / event DAG: history and state
    ↓
ACL / capabilities / MLS / consensus: permissions, roles, policy
```

For example, the libp2p Kademlia DHT defines peer routing, value storage and retrieval and content provider discovery. These operations serve lookup and pointers well. Mass distribution to every group member needs additional mechanisms. ([GitHub][1])

## The central problem

Two tasks differ.

1. Deliver a message to many participants.
2. Ensure participants consistently apply group rules.

Gossip, pub/sub and tree multicast address delivery. Policy is harder. Local signature and ACL checks can enforce rules such as these.

* Only moderators can post.
* This user can only read.
* This key is banned.

Other policies are approximate in pure P2P without global ordering, trusted time or consensus.

* Post at most once every N seconds.
* No message can appear anywhere after a ban.
* Everyone sees events in the same order.

## Implementation choices

| Approach | How it works | Benefits | Trade-offs | Policy and permissions | Indicative participant counts |
| --- | --- | --- | --- | --- | --- |
| **1. Direct fanout** | Sender discovers members via DHT and sends individually | Simple, easy E2EE for small groups | Sender knows everyone, O(N) sends, NAT and offline peers complicate delivery | Check author signature against ACL | Roughly 10–100 comfortably, hundreds can strain senders |
| **2. DHT mailbox** | Store messages under group keys and poll | Simple pull model on Kademlia | Hot keys, polling load, DHT growth, latency and weak ordering | Check signatures, weak rate limits | Tens to hundreds active, thousands read-only at low rates |
| **3. DHT + PubSub/GossipSub** | DHT discovers peers or providers, gossip carries a topic | Larger chats without full peer lists | Eventual delivery, no total order, separate spam controls and history | Signed messages with ACL, separate complex rules | Thousands to tens of thousands per tuned topic |
| **4. DHT + multicast tree** | Group builds a distribution tree | Less duplication for broadcasts | Churn breaks branches, costly maintenance, vulnerable roots and branches | Separate ACL | Thousands to hundreds of thousands of readers in stable networks |
| **5. Append-only logs** | Each participant maintains a signed log replicated by others | Offline use, verifiable history and authorship | No global order, difficult moderation, many logs | Ignore unauthorized writers' logs | Many participants with limits on active writers |
| **6. CRDT / P2P database** | Messages, reactions, threads and membership form a CRDT | Merges across partitions without a central server | Fair moderation needs extra mechanisms, complex garbage collection | Write ACL possible, strict rate limits difficult | Small and medium active groups, shard large ones |
| **7. MLS over P2P** | MLS manages keys, DHT and gossip support delivery | Strong E2EE model, member addition and removal | Delivery and history need separate layers | Membership and read access, separate write policy | RFC scope from two to thousands, subgroups or shards beyond that ([IETF Datatracker][2]) |
| **8. Federated room servers** | Users connect to servers that synchronize rooms | Practical rights, moderation, UX and offline support | Server dependency and metadata visibility, less decentralization | Roles, power levels, bans and moderation | Thousands to millions system-wide, room size implementation-dependent |
| **9. Ledger / consensus control plane** | Consensus orders policy events or messages | Strict policy, audit, ordering, double-write prevention | Expensive, slow per message without L2 or off-chain processing | Strongest strict-rule option | Many participants, usually few validators |
| **10. Sharded mega-group** | Divide by language, region, time or channel | Very large potential audience | Complex navigation, aggregation required for a unified feed | Policy by shard, role and epoch | Large aggregate membership without a single ordered chat |

## A starting point for a DHT network

A candidate design separates the DHT from message delivery.

```text
group_id = hash(group_genesis_public_key + nonce + initial_policy)

DHT:
    /group/<group_id>/head        -> group metadata pointer
    /group/<group_id>/providers   -> history providers
    /topic/<group_id>/<epoch>     -> live pubsub peers

Live messages:
    GossipSub / pubsub topic

History:
    content-addressed blocks / append-only logs / event DAG

Policy:
    signed control log:
        - add_member
        - remove_member
        - set_role
        - mute_user
        - set_rate_limit
        - rotate_epoch
```

GossipSub uses randomized topic meshes and gossip, so the sender can avoid broadcasting directly to all members. ([GitHub][3])

## Message structure

An illustrative record follows.

```json
{
  "group_id": "g_123",
  "epoch": 42,
  "type": "message",
  "author": "peer_pubkey",
  "author_seq": 918,
  "timestamp": 1783620000,
  "prev": ["hash1", "hash2"],
  "policy_version": "hash_policy_42",
  "payload": "encrypted_blob",
  "signature": "sig(author, canonical_message)"
}
```

The receiving node asks seven questions.

```text
1. Is the author's signature valid?
2. Is the author a member in epoch 42?
3. Can the author post?
4. Is the author free of a ban?
5. Does the message match policy_version?
6. Does it comply with locally verifiable rate limits?
7. Can the current group key decrypt the payload?
```

A failed check prevents forwarding and display.

## Policy options

### 1. Read-only

```text
role[user] = reader
```

A reader can receive decryption keys. Their messages fail ACL verification. This works well in P2P.

### 2. Only role X may write

```text
allow message.write if role(author) in ["admin", "moderator", "member"]
```

The author signs each message. Every node can independently check write permission in the stated policy epoch.

### 3. Banning a user

A P2P ban combines two actions.

```text
1. ignore future messages from user
2. rotate group encryption epoch
```

**Previously delivered messages cannot be taken back.** Peers can reject future messages and withhold new keys.

MLS supports changes to group cryptographic state. RFC 9420 describes asynchronous group key establishment with forward secrecy and post-compromise security. In a balanced key tree the path length grows logarithmically with membership. ([IETF Datatracker][2])

### 4. At most one post every N seconds

This rule is particularly difficult.

| Method | Strictness | Mechanism | Difficulty |
| --- | --- | --- | --- |
| Local timestamp | Weak | Ignore messages less than N seconds apart | No trusted clock |
| Per-author sequence and time window | Moderate | Require seq=N+1 to follow seq=N | Forks and clock disputes |
| Quorum token bucket | Strong | Signed write token for each window | Quorum or validators |
| Per-message PoW | Moderate | Require Hashcash | Spam control favors faster CPUs and cannot grant rights |
| Stake and slashing | Strong but costly | Penalize violations against collateral | Requires an economy and ledger |
| Consensus log | Strictest | Order every write | High latency and cost |

Cryptography can establish writing rights. A frequency rule needs approximation or a separate policy or consensus layer.

## What policy compliance means

No P2P network can force a third-party client to behave well. A different guarantee is possible.

> Conforming clients refuse to accept, forward or display events failing deterministic policy checks.

An attacker can still generate junk messages. Other nodes discard those failing the ACL.

## Why one room cannot grow indefinitely

Delivering a message to all N participants imposes an aggregate traffic lower bound.

```text
Ω(N * message_size)
```

Even when the sender reaches only 6–12 neighbors in a gossip mesh, the whole network must deliver a copy to every recipient.

Scaling relies on architectural choices.

```text
* Many more passive readers than active writers
* Topic sharding
* Gossip or tree fanout
* Content-addressed history
* Local or regional relays
* Limits on active writers
* A separate policy plane
```

## Candidate architecture

For decentralized group chats over Kademlia, consider six layers.

```text
1. DHT for peer lookup, provider records and group metadata pointers.
2. Pub/sub or gossip for live message delivery.
3. Append-only event log for history, policy events and causal links or previous hashes.
4. MLS or another group-key layer for E2EE and epoch changes on joins, departures and bans.
5. ACL or capabilities for roles, read-only status and write permissions.
6. Quorum write tokens, a small consensus group or a ledger for strict rate limits.
```

```text
DHT only:
    find group peers
    find history providers
    find current policy head

PubSub:
    send live encrypted messages

History:
    fetch missing event blocks from providers

Policy:
    verify every event before accepting it
```

## Choosing by goal

| Goal | Candidate |
| --- | --- |
| Small private groups | Direct fanout + MLS |
| Large groups without strict ordering | DHT + GossipSub + append-only logs |
| Large public channels | PubSub + sharded topics + signed author feeds |
| Offline-first groups | Append-only logs or CRDT |
| Collaborative editing | CRDT for concurrent changes |
| Strict roles and moderation | Federation or consensus control plane |
| Strict rate limits | Tokens, quorum or ledger |
| High censorship resistance | Gossip + DHT + store-and-forward + optional relays |
| Very large groups | Sharding across rooms |

## Practical design proposal

```text
Kademlia DHT
    discovery and provider records only

GossipSub topic:
    /chat/<group_id>/<epoch>/<shard>

Group control log:
    genesis
    add_member
    remove_member
    set_role
    mute
    ban
    rotate_epoch
    set_policy

Message log:
    per-author append-only feed
    message references current policy hash
    message signed by author

Encryption:
    MLS for group epochs
    ban = remove + epoch rotation

Rate limit:
    basic: local author_seq/time_window check
    strict: write tokens from a group quorum
```

This balances DHT load, scalable gossip delivery, independent history replication, deterministic policy checks and transport-independent E2EE. A small consensus group or quorum can enforce the strict rules.

[1]: https://github.com/libp2p/specs/blob/master/kad-dht/README.md
[2]: https://datatracker.ietf.org/doc/rfc9420/
[3]: https://github.com/libp2p/specs/blob/master/pubsub/gossipsub/README.md
