# Implementing decentralized P2P groups

[Русский](GROUPS-DECENTRAL-RESEARCH.md)

## Scope and implementation status

This is a historical comparison of architectural choices. Its qualitative ratings are design judgments, not benchmarks or commitments for xVeil. The original source references were internal identifiers without a recoverable bibliography. They have been removed. The following comparison reflects the original survey and does not establish support in current versions of external products.

For implemented behavior see [GroupService](../lib/state/group_service.dart), [directed snapshot delivery](../lib/state/group_service_providers.dart), [XOR synchronization](GROUP-XOR-SYNC.md) and [group media](GROUPS-CONTENT-PATH.md). xVeil folds a signed control log, selects recipients and synchronizes records. The survey's MLS, federation and ledger examples are alternatives.

## Executive summary

The choice of architecture for **decentralized P2P groups** depends on which aspect defines a group for the application. Membership, delivery, shared state, history, access control and cryptographic protection place different demands on the system. Large deployments typically combine DHT or peer sampling for discovery and membership, gossip or pub/sub for distribution, CRDTs or append-only logs for state and a dedicated authorization layer, federated servers or ledger and consensus for policy.

For **very large membership**, each node should only need a small view of the network. Examples include logarithmic DHT routing, gossip with partial views, pub/sub topic meshes and federated clients without a global network view. Global total order and strong consistency on one frequently updated object generally require a limited set of validators or servers, or offloading work via rollups, sharding, document partitioning or topic partitioning. This trade-off applies across protocols.

**Chats and event streams** favor pub/sub, gossip and end-to-end encrypted messaging. **Collaborative editing** favors CRDTs and sometimes operational transformation (OT). **Distributed storage** uses DHTs, append-only logs and P2P databases. **Strict control over roles, rights, audits and who may post once per N seconds or minutes** usually requires a permissioned ledger, federated servers or a hybrid P2P deployment with a centralized or partially centralized policy service.

**Scaling beyond a single group mechanism generally requires composition.** A possible stack is `libp2p/WebRTC/Tor/Bluetooth → DHT or peer sampling → gossip/pubsub → CRDT or signed append-only log → E2EE/MLS → separate policy layer`. In a federation servers hide some of these components.

## Evaluation framework

Consider a decentralized P2P group as a set of functions. DHTs and peer sampling address discovery and membership. Gossip and pub/sub distribute updates. CRDTs, append-only logs and distributed databases store and replicate state. Consensus and ledgers resolve conflicts through ordering. MLS, OMEMO, Olm/Megolm and application ACLs contribute to access control and content privacy, with additional measures needed for metadata privacy. One product may combine several architectural models.

Evaluation criteria include participant scaling, synchronization of data and membership, native or application support for roles, read-only modes, write ACLs, rate limits and schedules, conflict handling, threats, privacy, network requirements, discovery, NAT traversal, CPU, memory and storage. Low-level overlays rarely provide access control out of the box. Higher-level permission schemes generally depend on trusted servers, cryptographic capabilities or consensus.

Most original sources were in English. A notable exception was the Russian README available from cjdns. The original survey prioritized official specifications, RFCs, white papers and original publications, noting Russian availability where supported by the source.

## Architecture patterns and data flows

The diagram compares overlay-first P2P, federation and ledger coordination, drawing on Kademlia/libp2p/IPFS, gossip and pub/sub overlays, Matrix/XMPP/ActivityPub and blockchain or consensus systems.

```mermaid
graph TD
  subgraph Overlay-first P2P
    A[Peer] --> B[Transport<br/>libp2p / WebRTC / Tor / Bluetooth]
    B --> C[Discovery / Membership<br/>DHT / Peer Sampling]
    C --> D[Dissemination<br/>Gossip / PubSub]
    D --> E[State Layer<br/>CRDT / Append-only log / KV]
    E --> F[Policy & Crypto<br/>ACL / Capabilities / MLS / Signatures]
  end

  subgraph Federated Servers
    U1[Client] --> HS1[Homeserver A]
    U2[Client] --> HS2[Homeserver B]
    HS1 <--> HS2
    HS1 --> RS[Room/Event State<br/>Roles / Power levels / Moderation]
    HS2 --> RS
  end

  subgraph Ledger-based Coordination
    P1[Client/Peer] --> MP[Mempool / Gossip]
    P2[Client/Peer] --> MP
    MP --> V[Validator or Orderer Set]
    V --> L[Shared Ledger / Ordered Log]
    L --> APP[Application State / ACL / Audit]
  end
```

A typical **hybrid P2P group** authorizes and signs an operation before distributing the event. Readers use DHT or content routing to fetch missing data. Local replicas merge with a CRDT or apply a consensus order. This division lets large groups separate directory, broadcasting, storage and policy responsibilities.

```mermaid
sequenceDiagram
  participant W as Writer
  participant A as Auth/Policy
  participant G as Gossip/PubSub
  participant D as DHT/Discovery
  participant S as State/Storage
  participant R as Reader

  W->>A: Check role / capability / operation signature
  A-->>W: Allow or reject
  W->>S: Local write\nCRDT-op / append / tx
  W->>G: Announce update hash / topic message
  G-->>R: Receive new update notification
  R->>D: Find peer/provider/relay
  D-->>R: Addresses / providers / route hints
  R->>S: Fetch missing ops/blocks
  S-->>R: History / blobs / changes
  R->>R: Merge\nCRDT / causal apply / ordered apply
```

## Approaches and implementations

**DHT overlays.** DHTs support *key-based discovery, routing and sharded storage*. Room semantics require additional logic. Chord targets scalable lookup with logarithmic lookup cost in network size, distributed control and automatic routing table maintenance under churn. Kademlia variants in libp2p and IPFS route peers and content using XOR distance, `k` replicas and nearest-node searches. IPFS uses the DHT for provider records, peer records and IPNS entries. Mutable replication often adds versions, vector clocks and application merging as in Dynamo. Read-only policy, role-restricted posting and one post per N seconds typically require more than the available record signature checks and application update acceptance rules. DHTs often expose routing metadata. Practical reachability across NAT can require bootstrap peers, relays or hole punching. Examples include Kademlia/libp2p Kad-DHT, IPFS DHT, Chord and Dynamo.

**Gossip and epidemic membership.** Gossip maintains membership and broadcasts updates at low cost. SWIM separates failure detection from membership change distribution to achieve constant expected per-node cost compared with quadratic all-to-all heartbeats. HyParView makes partial views explicit. Plumtree combines trees with gossip to reduce steady-state overhead and recover quickly from failures. GossipSub uses topic meshes, gossip about recent messages, explicit peering and attack resistance measures. Participants can scale without tracking every group member. The usual guarantee is **eventual dissemination**. Global order, permissions, quorum checks, causal stability and defenses against spam or selectively helpful Byzantine peers require additional mechanisms such as peer scoring, signatures, validators or external policy. Gossip suits fanout and fault masking. Authoritative ordering requires another mechanism.

**CRDTs and local-first replication.** These help groups edit shared state *without a central coordinator or stopping on conflicts*. Shapiro and colleagues formalized types whose merge or operation properties ensure eventual convergence without consensus on the critical path. They handle offline operation and network partitions well, although garbage collection and some rare operations may require weak synchronization. Automerge exchanges missing changes and merges concurrent edits automatically. Yjs works across transports, accepts updates in any order and merges shared types. CRDTs compete with OT in collaborative editing. Google Wave used OT, while local-first software increasingly adopted CRDTs. **Permissions are external to the CRDT model.** Read-only access, roles, periodic write rules, revocation and quotas generally require signatures, capability documents, server authorization or group key management. CRDTs therefore fit collaborative editing and offline operation as part of a larger system.

**Blockchain and ledgers.** A ledger obtains agreement on one ordered log. Bitcoin uses a P2P timestamp server and proof-of-work chain. Permissioned systems can use Raft, PBFT or BFT variants such as Tendermint. Ordered history, deterministic execution, auditable decisions and clear permissions favor governance, quotas, escrow, rate limits and other policy-heavy tasks. Hyperledger Fabric builds on identities, membership service providers, policies and ACLs. Cosmos SDK `x/authz` delegates specific privileges. Throughput is limited and coordination costs increase with the validator set. Scaling often combines a *smaller consensus core and external layers* such as rollups, moving computation and state storage off-chain and publishing proofs or summaries to L1. Public ledgers provide little privacy by default. Permissioned chains, zero-knowledge techniques and L2 can improve this under different economic and operational assumptions from pure P2P collaboration.

**Federated servers.** Federation distributes control across servers or domains, between pure P2P and centralized SaaS. ActivityPub defines client-to-server and server-to-server APIs for content and notifications. XMPP Core and MUC support interserver exchange and room controls. Matrix replicates a signed room event graph among participating servers with state resolution and power levels. Roles and moderation are first-class concerns. Matrix supplies power levels and room state rules. XMPP MUC supports moderators, administrators, kicks, bans, membership and passwords. Olm/Megolm or OMEMO can add E2EE. Server event exchange relieves clients of global overlay maintenance. The trade-offs include homeserver operation, reliance on server availability and dedicated spam controls. ActivityPub left details of authentication and authorization to its ecosystem.

**Hybrid P2P.** Combining specialized mechanisms can make deployment easier. libp2p provides transport infrastructure, Kad-DHT supports discovery and routing, and hole punching reduces reliance on centralized STUN/TURN. IPFS combines DHT content routing, Bitswap block exchange and delegated routing for weaker nodes. Hypercore/Hyperswarm combines signed append-only logs, peer replication and DHT-addressed connections including hole punching. Automerge Repo keeps CRDT state local while adapters can use WebSocket, WebRTC or other transports. Large groups with mobile and browser clients benefit from separating discovery, relaying, storage and sync so participants can assume different duties. Permissions still need explicit handling via a sync server, authorization webhook, capabilities or encrypted envelopes.

**Pub/sub overlays.** Topic-based pub/sub provides efficient group fanout. GossipSub describes a general-purpose baseline pub/sub protocol with randomized topic meshes and favorable scaling properties. Scribe implemented decentralized application-level multicast over Pastry for many groups and many members per group. Topic partitioning and forwarding over a mesh or multicast tree avoid all-to-all broadcasting. Replayable history and conflicting mutable state require append-only logs, CRDT documents or a database above the topic layer. Native policy usually covers admission, peering and validators. Detailed ACLs, read-only access and quotas belong at application level. This makes pub/sub useful for chats, live updates and event buses but insufficient alone for collaborative databases.

**Mesh and delay-tolerant networks.** Mesh and DTN architectures prioritize survival under poor connectivity. Briar synchronizes directly between devices over Bluetooth, Wi-Fi, memory cards and Tor, retaining content with subscribers and avoiding central servers. Its one-hop social mesh gained Mailbox for contacts online at different times. cjdns creates an encrypted IPv6 network with public-key addressing and DHT routing. Ditto combines Bluetooth, P2P Wi-Fi and LAN to synchronize edge changes automatically without internet access. These approaches suit crisis communication, field groups and edge deployments. Global interactive mutable state is harder because bandwidth, topology and latency depend on locality and connectivity. Invitation and social trust policies are more common than globally enforceable rules.

**P2P databases.** These combine discovery, replication and data models. OrbitDB is a serverless P2P database using IPFS and pub/sub with eventual consistency, CRDT merges, access controllers and write ACLs by identity ID. AntidoteDB uses masterless geo-replication, consistent hashing, masterless sharding, asynchronous replication through Cure, causal consistency and highly available transactions. Ditto describes a cross-platform P2P database with authentication, permissions and collection-specific sync scopes (`AllPeers`, `BigPeerOnly`, `SmallPeersOnly`, `LocalPeerOnly`). A database can substantially simplify collections with distinct sync and access rules. The cost is dependence on a particular engine and conflict model. Adversarial governance often still needs a separate identity and policy layer or ledger.

**P2P messaging and group messaging protocols.** These focus on protected group communication. Secure Scuttlebutt uses Ed25519 identities, replicates append-only feeds and supports private feed messages concealing content and some recipient metadata. EBT, loosely inspired by Plumtree, improves sync efficiency. Briar focuses on private messages, forums and blogs under a demanding threat model. MLS standardizes asynchronous group key establishment with forward secrecy and post-compromise security in RFC 9420. Key updates can follow a logarithmic path through a balanced tree. Architecture RFC 9750 explains how to embed MLS in single-provider, federated or peer-to-peer messaging services. Transport metadata privacy remains external. Rich shared state usually adds CRDTs, logs or databases.

## Comparison

| Approach | Scalability | Policy and roles | Conflict handling | Resilience | Privacy and encryption | Complexity | Examples and original sources |
|---|---|---|---|---|---|---|---|
| DHT | High for lookup, logarithmic routing, natural sharding | Low natively, add signatures, leases, capabilities | Versions, vector clocks, application merge or immutable values | High under churn with replication and bootstrap | Integrity possible, metadata privacy weak alone | Medium | Chord, Kademlia/libp2p, IPFS DHT, Dynamo |
| Gossip / epidemic | Very high for membership and dissemination with partial views | Low natively, add admission, signatures, peer scoring | Eventual delivery, add ordering and causality | Very high through redundancy | Payload encryption possible, transport metadata usually visible | Medium | SWIM, HyParView, Plumtree, GossipSub |
| CRDT / local-first | High for offline and multi-master, segment hot documents | Low to medium, mostly external | Automatic merge, causal context, no critical-path consensus | Very high through partitions and offline use | Compatible with E2EE, external revocation and ACL | Medium to high | Shapiro CRDTs, Automerge, Yjs, local-first, Wave OT alternative |
| Blockchain / ledger | Medium to high network-wide, limited per consensus set, committees and rollups | Very high through ACLs, roles, authz, smart contracts and audit | Consensus total order | Strong integrity, availability depends on network and quorum | Weak for public chains, permissioned or ZK can improve | High | Bitcoin, Tendermint, Hyperledger Fabric, Cosmos authz, Ethereum ZK-rollups |
| Federation | High in practice, servers and domains carry load | High for roles, bans, membership, moderation and power levels | Server-mediated eventual consistency, Matrix event DAG state resolution | High with many servers, easier behind NAT | Transport encryption and E2EE possible, some server-visible metadata | Medium | Matrix, XMPP MUC + OMEMO, ActivityPub |
| Hybrid P2P | Very high with DHT, relays, hole punching and optional servers | Medium, easy to integrate external policy | Payload-dependent CRDT, logs, application rules or external consensus | High with relay or sync server fallback | Good for content, metadata depends on relay and bootstrap | High | libp2p, IPFS, Bitswap, Hypercore/Hyperswarm, Automerge Repo |
| Pub/sub | Very high topic fanout and sharding | Low natively, add validators and admission lists | Requires database, log or CRDT | High with a suitable overlay | Payload E2EE possible, topic metadata often visible | Medium | GossipSub, Scribe |
| Mesh / delay-tolerant | Low to medium globally, strong under poor connectivity | Medium for invitation and contact models, weak global ACLs | Eventual sync, ordering by identity or log | Very high under blackouts or censorship if local or physical links remain | Surveillance resistance depends on transport | High | Briar, cjdns, Ditto edge mesh |
| P2P databases | Medium to high depending on sharding and active data size | Medium to high in mature implementations | CRDT, causal consistency, highly available transactions | High with eventual or causal replication | Engine-dependent, write ACL more common than read confidentiality | Medium to high | OrbitDB, AntidoteDB, Ditto, Hyperbee/Hypercore |
| P2P messaging | High for group exchange and history replication | Medium, native membership and application ACLs | Append-only feeds, causal or epoch order, group key updates, limited general mutable state | High especially asynchronously and offline | Can include E2EE, FS, PCS and signed identities | Medium to high | SSB, Briar, MLS |

## Recommendations

**What must scale?** Network membership, concurrent subscribers to one topic, writers editing one document and nodes agreeing on each write are four distinct targets. One mechanism rarely serves all four. Keep discovery, distribution, mutable state and policy enforcement separate unless deliberately building a ledger. This follows from the different operating assumptions of DHTs, gossip, CRDTs and consensus.

| Scenario | Approach | Rationale |
|---|---|---|
| Large group chat | `Pub/sub + messaging crypto + optional federation` | Distribution usually dominates mutable state. GossipSub handles fanout. MLS, OMEMO, Briar or Matrix address encryption and membership in different ways. Federation can simplify moderation and multi-device UX. |
| Collaborative editing | `CRDT + hybrid transport`, sometimes `OT + server coordination` | For offline and multi-master editing, combine Yjs or Automerge with WebRTC, libp2p or WebSocket sync and separate authorization. OT suits existing ordering or transform services and compatibility requirements. |
| Distributed storage and content addressing | `DHT + append-only logs / P2P DB` | DHT and content routing suit immutable or nearly immutable lookup and replication. Version and merge mutable metadata. Consider OrbitDB, AntidoteDB or Ditto for collections, causal consistency or integrated replication. |
| Policy, roles and audit | Permissioned ledger or federation, sometimes hybrid P2P with central policy | An overlay alone rarely enforces ACLs. Consider Fabric or Cosmos-style policies and Matrix or XMPP room governance for auditable rights. Hybrid P2P can carry data with separate policy handling. |

If **only role X may post once per N while others read**, a DHT, gossip or CRDT alone leaves application policy as a distributed authorization problem under adversarial conditions. Consider a permissioned ledger with identities, ACLs and smart contracts, a federated room model or a hybrid with a small consensus set making authoritative decisions.

For **offline use, responsive local editing and connection resilience**, favor CRDTs, append-only logs and mesh or hybrid P2P. Commit locally without waiting for the network, synchronize missing changes later and manage access via capabilities, encrypted substreams or per-document sharing graphs. This suits small and medium groups, document collaboration, mobile and edge clients. Formal governance and indisputable ordering remain harder.

In short, consider pub/sub and messaging encryption for chat, CRDTs with hybrid transport for editing, DHTs, logs and P2P databases for storage, and federation or permissioned ledgers for policy. Combine these layers for very large systems.
