# Architecture decisions and protocols

Start with the [architecture overview](ARCHITECTURE.md). These notes include
design decisions, proposals and test results. Read the implementation notes at
the start of each document before relying on an earlier design. Dated results
apply to the builds and test conditions described there.

## Identities and devices

- [Multiple identities and storage isolation](MULTI-IDENTITY-DESIGN.md)
- [Device linking, keys and revocation](MULTIDEVICE-DESIGN.md)
- [Preference versions across devices](DEVICE-PREFERENCE-LOGICAL-VERSIONS.md)
- [Nickname ownership and record verification](NICKNAMES-DESIGN.md)
- [Clock skew and time checks](CLOCK-SKEW-VERIFICATION-2026-12-09.md)

## Delivery and synchronization

- [What the offline mailbox accepts](OFFLINE-DELIVERY-DESIGN.md)
- [Conversation synchronization using an event log](EVENT-LOG-SYNC-DESIGN.md)
- [Event log implementation stages](EVENT-LOG-IMPL-PLAN.md)
- [Message edits and deletion](MESSAGE-EDIT-DELETE-DESIGN.md)
- [Multi-device and reconnection tests](MULTIDEVICE-VERIFICATION-2026-09-30-EN.md)

## Groups and communities

- [Communities, channels and subscriptions](SPACES-OVER-VEIL-DESIGN-EN.md)
- [Restricted channel access](SECRET-CHANNEL-DESIGN.md)
- [Ring and XOR neighbours in group sync](GROUP-XOR-SYNC.md)
- [Group state log compaction](GROUP-LOG-COMPACTION-DESIGN.md)
- [Decentralized group research](GROUPS-DECENTRAL-RESEARCH-EN.md)
- [Groups and the distributed hash table](GROUPS-OVER-DHT-QA-EN.md)

## Files, cloud and calls

- [Fetching and storing content](CONTENT-LAYER-DESIGN.md)
- [Large file transfers](ANYSIZE-FILE-TRANSFER-PLAN.md)
- [Group media delivery](GROUPS-CONTENT-PATH.md)
- [Cloud links and permissions](CLOUD-CAPABILITY-DESIGN.md)
- [Shared document collaboration](CLOUD-DOCUMENT-DESIGN.md)
- [Audio and video calls](CALLS-MEDIA-HANDOFF.md)
- [Group call tests in separate processes](GROUP-PROCESS-PREFLIGHT.md)
