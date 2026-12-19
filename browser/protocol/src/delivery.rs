//! Per-device xVeil inbox. Only route frames for the currently verified peer.
use crate::contacts::Contact;
use std::sync::Arc;
use veil_e2e::ratchet::{self, PeerDeviceKeys, PeerRatchetKeys, RatchetIdentity, RatchetStore};
use veil_proto::{
    delivery::{
        CHUNKED_ENVELOPE_MARKER, ChunkContentCommitment, ChunkedEnvelopePayload, DeliveryEnvelope,
        ForwardPayload,
    },
    identity_proof::IdentityProof,
    recipient::Recipient,
};

fn inbox(node: &[u8; 32]) -> [u8; 32] {
    let mut h = blake3::Hasher::new_derive_key("veil.app_id.v1");
    h.update(node).update(b"\0\0\0\x05xveil\0\0\0\x05inbox");
    *h.finalize().as_bytes()
}

// These frames have passed hop authentication only. Never trust a claimed
// sender or advance their ratchet until the user has looked up the keys.
pub struct Pending {
    pub sender: [u8; 32],
    pub expires: web_time::Instant,
    pub body: Vec<u8>,
}

pub struct Direct {
    pub(crate) store: RatchetStore,
    me: RatchetIdentity,
    device: [u8; 32],
    start: u64,
    end: u64,
    /// Envelopes sent with `require_ack`, awaiting a receipt only the real
    /// recipient can produce. Bounded: a receipt that never comes must not keep
    /// growing this, and an old entry must not be confirmable forever.
    unconfirmed: Vec<Unconfirmed>,
}

/// One send whose delivery is not yet proven.
///
/// The ack key comes from `ratchet::seal` and is derived from the E2E ML-KEM
/// shared secret, so an on-path relay cannot forge a DELIVERED receipt: it never
/// learns that secret. Keeping it is what makes "delivered" mean something.
pub struct Unconfirmed {
    pub content_id: [u8; 32],
    ack_key: [u8; 32],
    /// When the send was made, so the caller can retransmit and give up.
    pub sent_at: u64,
    pub attempts: u32,
    expires: web_time::Instant,
}

/// How long a receipt is still accepted, and how many sends may await one.
const RECEIPT_WINDOW_SECS: u64 = 120;
const MAX_UNCONFIRMED: usize = 256;

/// The MAC a genuine recipient puts on a DELIVERED receipt
/// (`veil-dispatcher/src/relay_delivery_ack.rs` `receipt_mac`, non-relayed arm).
pub(crate) fn delivered_mac(ack_key: &[u8; 32], content_id: &[u8; 32]) -> [u8; 32] {
    *blake3::keyed_hash(ack_key, content_id).as_bytes()
}

/// The separate domain used for a receipt that came back over the reverse path.
pub(crate) fn relayed_mac(ack_key: &[u8; 32], content_id: &[u8; 32]) -> [u8; 32] {
    let mut mac = blake3::Hasher::new_keyed(ack_key);
    mac.update(b"veil/pnet/relayed-delivered/v1");
    mac.update(content_id);
    *mac.finalize().as_bytes()
}

fn ct_eq(a: &[u8; 32], b: &[u8; 32]) -> bool {
    let mut diff = 0u8;
    for (x, y) in a.iter().zip(b.iter()) {
        diff |= x ^ y;
    }
    diff == 0
}

impl Direct {
    #[cfg(test)]
    pub(crate) fn for_test(ack_key: [u8; 32]) -> Direct {
        // The same derivation production uses, so the ring is a real one rather
        // than a shape that merely type-checks.
        let signer = ed25519_dalek::SigningKey::from_bytes(&[7u8; 32]);
        let seed = veil_crypto::identity::derive_mlkem_dk_seed_epoch(signer.as_bytes(), 0);
        let ek = veil_e2e::keypair_from_dk_seed(&seed).expect("ek").0;
        Direct {
            store: RatchetStore::new(),
            me: RatchetIdentity {
                local_node_id: [0; 32],
                local_instance_id: [0; 16],
                seed_ring: std::sync::Arc::new(veil_e2e::seed_ring::MlKemSeedRing::new(
                    0, *seed, ek,
                )),
            },
            device: [0; 32],
            start: 0,
            end: u64::MAX,
            unconfirmed: vec![Unconfirmed {
                content_id: [0; 32],
                ack_key,
                sent_at: 0,
                attempts: 1,
                expires: web_time::Instant::now() + std::time::Duration::from_secs(3600),
            }],
        }
    }

    #[cfg(test)]
    pub(crate) fn track_for_test(&mut self, content_id: [u8; 32], sent_at: u64) {
        let ack_key = self.unconfirmed[0].ack_key;
        self.unconfirmed.clear();
        self.unconfirmed.push(Unconfirmed {
            content_id,
            ack_key,
            sent_at,
            attempts: 1,
            expires: web_time::Instant::now() + std::time::Duration::from_secs(3600),
        });
    }

    /// The ML-KEM-768 encapsulation key a peer may seal to. Advertising it in the
    /// session identity is what lets the native side cache it: peer_handshake.rs
    /// reads `remote_identity.mlkem_pubkey` and inserts it into `peer_mlkem_keys`
    /// as an UNATTESTED attach key. Without this the browser sent None and a peer
    /// had no post-quantum key for it at all.
    pub fn mlkem_ek(&self) -> Vec<u8> {
        self.me.seed_ring.current_ek().to_vec()
    }

    pub fn new(proof: &IdentityProof, signer: &ed25519_dalek::SigningKey) -> Option<Self> {
        Self::new_at_epoch(proof, signer, 0)
    }

    /// Build with the mailbox key of [epoch] rather than epoch 0.
    ///
    /// The epoch comes from the device-local checkpoint (`epoch_clock`), which
    /// advances only on observed monotonic elapsed time. Passing 0 keeps the
    /// historical behaviour, so an existing profile is not re-keyed by this change.
    pub fn new_at_epoch(
        proof: &IdentityProof,
        signer: &ed25519_dalek::SigningKey,
        epoch: u64,
    ) -> Option<Self> {
        let seed = veil_crypto::identity::derive_mlkem_dk_seed_epoch(signer.as_bytes(), epoch);
        let ek = veil_e2e::keypair_from_dk_seed(&seed).ok()?.0;
        Some(Self {
            store: RatchetStore::new(),
            me: RatchetIdentity {
                local_node_id: proof.node_id,
                local_instance_id: proof.device_id[..16].try_into().ok()?,
                seed_ring: Arc::new(veil_e2e::MlKemSeedRing::new(epoch, *seed, ek)),
            },
            device: proof.device_id,
            start: proof.key_valid_from_unix,
            end: proof.key_valid_until_unix,
            unconfirmed: Vec::new(),
        })
    }

    /// Rotate the mailbox key to [epoch], keeping the outgoing one decrypt-capable
    /// for [overlap_secs].
    ///
    /// The ring enforces the rules, not this wrapper: an epoch that does not advance
    /// is rejected, and an overlap under the native floor is rejected rather than
    /// clamped. Keeping the predecessor is what lets a blob sealed to the old key
    /// still open across the boundary — dropping it would lose mail in flight.
    pub fn rotate_mailbox(
        &self,
        signer: &ed25519_dalek::SigningKey,
        epoch: u64,
        overlap_secs: u64,
    ) -> bool {
        let seed = veil_crypto::identity::derive_mlkem_dk_seed_epoch(signer.as_bytes(), epoch);
        let Ok((ek, _)) = veil_e2e::keypair_from_dk_seed(&seed) else {
            return false;
        };
        self.me
            .seed_ring
            .rotate(epoch, *seed, ek, overlap_secs)
            .is_ok()
    }

    pub(crate) fn ring(&self) -> &veil_e2e::MlKemSeedRing {
        &self.me.seed_ring
    }

    pub(crate) fn restore_overlap(&self, signer: &ed25519_dalek::SigningKey, elapsed: u64) {
        let epoch = self.mailbox_epoch();
        let Some(previous) = epoch.checked_sub(1) else { return };
        let remaining = crate::epoch_clock::MIN_PERIOD_SECS.saturating_sub(elapsed);
        if remaining > 0 {
            let seed = veil_crypto::identity::derive_mlkem_dk_seed_epoch(signer.as_bytes(), previous);
            self.ring().restore_predecessor(epoch, &seed, std::time::Duration::from_secs(remaining));
        }
    }

    /// The epoch the mailbox key currently belongs to.
    pub fn mailbox_epoch(&self) -> u64 {
        self.me.seed_ring.epoch()
    }

    pub fn send(
        &mut self,
        contact: &Contact,
        target: [u8; 32],
        data: &[u8],
        now: u64,
        hop: [u8; 32],
    ) -> Option<Vec<Vec<u8>>> {
        if !(self.start..self.end).contains(&now) || !(1..=6144).contains(&data.len()) {
            return None;
        }
        let (node, _) = contact.devices(now)?;
        if target != node || node == self.me.local_node_id {
            return None;
        }
        self.seal_frames(contact, data, now, hop, None)
    }

    pub(crate) fn send_sibling(
        &mut self, contact: &Contact, device: [u8; 32], data: &[u8], now: u64, hop: [u8; 32],
    ) -> Option<Vec<Vec<u8>>> {
        let (node, keys) = contact.devices(now)?;
        if node != self.me.local_node_id || device == self.device
            || !(self.start..self.end).contains(&now) || !(1..=6144).contains(&data.len())
            || !keys.iter().any(|key| key.device_id == Some(device)) {
            return None;
        }
        self.seal_frames(contact, data, now, hop, Some(device))
    }

    fn seal_frames(
        &mut self,
        contact: &Contact,
        data: &[u8],
        now: u64,
        hop: [u8; 32],
        only: Option<[u8; 32]>,
    ) -> Option<Vec<Vec<u8>>> {
        let (node, keys) = contact.devices(now)?;
        keys.iter()
            .filter(|key| only.is_none() || key.device_id == only)
            .map(|key| {
                // Use the certified device for routing, as in native ordinary delivery.
                // The ratchet and app addresses still belong to the sovereign identity.
                let recipient = Recipient::specific(key.device_id?, key.instance_id);
                let mut content_id = [0; 32];
                getrandom::getrandom(&mut content_id).ok()?;
                let peer = PeerRatchetKeys {
                    node_id: &node,
                    instance_id: &key.instance_id,
                    mlkem_ek: &key.mlkem_pubkey,
                    ratchet_pk: &key.ratchet_x25519_pubkey,
                    authorized_until_unix: key.valid_until_unix,
                };
                let (payload, ack_key) =
                    ratchet::seal(&self.store, &self.me, peer, data, now).ok()?;
                // Ask for a receipt, and remember the key that can prove one.
                // Without this the sender could only ever say "sent".
                if ack_key != [0; 32] {
                    let instant = web_time::Instant::now();
                    self.unconfirmed
                        .retain(|u| u.expires > instant && u.content_id != content_id);
                    if self.unconfirmed.len() >= MAX_UNCONFIRMED {
                        self.unconfirmed.remove(0);
                    }
                    self.unconfirmed.push(Unconfirmed {
                        content_id,
                        ack_key,
                        sent_at: now,
                        attempts: 1,
                        expires: instant
                            + std::time::Duration::from_secs(RECEIPT_WINDOW_SECS),
                    });
                }
                Some(
                    ForwardPayload {
                        next_hop_node_id: hop,
                        envelope: DeliveryEnvelope {
                            recipient,
                            sender_node_id: self.me.local_node_id,
                            src_app_id: inbox(&self.me.local_node_id),
                            app_id: inbox(&node),
                            endpoint_id: 0,
                            content_id,
                            created_at: now,
                            ttl_secs: 30,
                            payload,
                            trace_id: 0,
                            require_ack: ack_key != [0; 32],
                        },
                        relay_hops: 0,
                        delivery_attempt: None,
                        traffic_class: None,
                    }
                    .encode(),
                )
            })
            .collect()
    }

    /// Accept a receipt already parsed from a `DeliveryStatus` frame.
    ///
    /// Split from the frame handling so the MAC rule can be tested without a
    /// live session: what makes a receipt trustworthy is this check, not the
    /// plumbing around it.
    pub fn confirm_status(&mut self, status: &veil_proto::delivery::DeliveryStatusPayload) -> Option<[u8; 32]> {
        use veil_proto::delivery::delivery_status as code;
        let relayed = match status.status {
            code::DELIVERED => false,
            code::RELAYED_DELIVERED => true,
            _ => return None,
        };
        let instant = web_time::Instant::now();
        self.unconfirmed.retain(|u| u.expires > instant);
        let index = self
            .unconfirmed
            .iter()
            .position(|u| u.content_id == status.content_id)?;
        let expected = if relayed {
            relayed_mac(&self.unconfirmed[index].ack_key, &status.content_id)
        } else {
            delivered_mac(&self.unconfirmed[index].ack_key, &status.content_id)
        };
        if !ct_eq(&expected, &status.mac) {
            return None;
        }
        Some(self.unconfirmed.remove(index).content_id)
    }

    /// Accept a DELIVERED receipt only if its MAC proves the real recipient saw
    /// this content id. Returns the confirmed content id, or None.
    ///
    /// A relay cannot produce this MAC: the ack key derives from the E2E ML-KEM
    /// shared secret it never learns. Anything else — a wrong MAC, an unknown
    /// content id, a status that is not a delivery — confirms nothing.
    pub fn confirm(&mut self, body: &[u8]) -> Option<[u8; 32]> {
        let status = veil_proto::delivery::DeliveryStatusPayload::decode(body).ok()?;
        self.confirm_status(&status)
    }

    /// Sends still unproven after `wait_secs`, oldest first, for retransmission.
    /// Bounded by the receipt window: past it the caller should give up rather
    /// than retry forever.
    ///
    /// These are TRANSPORT envelopes, identified by a fresh random content id
    /// per send (`send` draws it from getrandom). They are not application
    /// message ids: the chat's own delivery flag comes from its `t:5` receipt.
    /// So this reports which envelopes went unacknowledged — a signal that the
    /// path is not carrying traffic — and does not by itself resend an
    /// application message, which would need the app to re-emit it.
    pub fn overdue(&mut self, now: u64, wait_secs: u64) -> Vec<[u8; 32]> {
        let instant = web_time::Instant::now();
        self.unconfirmed.retain(|u| u.expires > instant);
        self.unconfirmed
            .iter()
            .filter(|u| now.saturating_sub(u.sent_at) >= wait_secs)
            .map(|u| u.content_id)
            .collect()
    }

    /// Note that a retransmission went out, so the caller can stop after a limit.
    pub fn retried(&mut self, content_id: &[u8; 32]) -> Option<u32> {
        let entry = self
            .unconfirmed
            .iter_mut()
            .find(|u| &u.content_id == content_id)?;
        entry.attempts = entry.attempts.saturating_add(1);
        Some(entry.attempts)
    }

    /// Stop awaiting a receipt for this send (given up, or cancelled).
    pub fn abandon(&mut self, content_id: &[u8; 32]) -> bool {
        let before = self.unconfirmed.len();
        self.unconfirmed.retain(|u| &u.content_id != content_id);
        self.unconfirmed.len() != before
    }

    pub fn unconfirmed_len(&self) -> usize {
        self.unconfirmed.len()
    }

    #[cfg(test)]
    pub fn pending(&self, body: &[u8], now: u64, fragments: &mut Fragments) -> Option<Pending> {
        self.pending_for(body, now, fragments, false)
    }

    pub(crate) fn pending_for(
        &self, body: &[u8], now: u64, fragments: &mut Fragments, linked: bool,
    ) -> Option<Pending> {
        if !(self.start..self.end).contains(&now) || body.len() > 16384 {
            return None;
        }
        let env = ForwardPayload::decode(body).ok()?.envelope;
        let node = env.sender_node_id;

        if (!linked && node == self.me.local_node_id)
            || node == [0; 32]
            || !(env.recipient
                == Recipient::specific(self.me.local_node_id, self.me.local_instance_id)
                || env.recipient == Recipient::specific(self.device, self.me.local_instance_id)
                || env.recipient == Recipient::any(self.device))
            || (env.app_id != inbox(&self.me.local_node_id) && env.app_id != inbox(&self.device))
            || env.src_app_id != inbox(&node)
            || env.endpoint_id != 0
            || env.ttl_secs == 0
        {
            return None;
        }
        let limit = std::time::Duration::from_secs(env.ttl_secs.min(30) as u64);
        let ttl = ForwardPayload::wire_lifetime(body)
            .ok()?
            .remaining
            .unwrap_or(limit)
            .min(limit);
        if ttl.is_zero() {
            return None;
        }
        let expires = web_time::Instant::now().checked_add(ttl)?;
        if env.payload.first() == Some(&CHUNKED_ENVELOPE_MARKER) {
            return fragments.push(env, expires);
        }
        Some(Pending {
            sender: node,
            expires,
            body: env.payload,
        })
    }

    pub fn receive(&self, contact: &Contact, pending: Pending, now: u64) -> Option<Vec<u8>> {
        if pending.sender == self.me.local_node_id {
            return None;
        }
        self.open_authenticated(contact, pending, now).map(|(_, data)| data)
    }

    pub(crate) fn receive_sibling(
        &self, contact: &Contact, pending: Pending, now: u64,
    ) -> Option<([u8; 32], Vec<u8>)> {
        if pending.sender != self.me.local_node_id {
            return None;
        }
        self.open_authenticated(contact, pending, now)
    }

    fn open_authenticated(
        &self, contact: &Contact, pending: Pending, now: u64,
    ) -> Option<([u8; 32], Vec<u8>)> {
        let (node, keys) = contact.devices(now)?;
        if pending.sender != node
            || !(self.start..self.end).contains(&now)
            || pending.expires <= web_time::Instant::now()
        {
            return None;
        }

        let mut devices = PeerDeviceKeys::default();
        for key in keys {
            if node == self.me.local_node_id && key.device_id == Some(self.device) {
                continue;
            }
            devices.remember_verified_device(
                key.instance_id,
                key.ratchet_x25519_pubkey,
                key.valid_from_unix..=key.valid_until_unix,
                key.device_id,
            );
        }
        let opened = ratchet::open(
            &self.store,
            &self.me,
            &node,
            &pending.body,
            Some(&devices),
            now,
        )
        .ok()?;
        let sender = opened.sender_device_id?;
        (opened.authenticated
            && (node != self.me.local_node_id || sender != self.device)
            && keys
                .iter()
                .any(|key| opened.sender_device_id == key.device_id)
            && (1..=6144).contains(&opened.plaintext.len()))
        .then_some((sender, opened.plaintext))
    }
}

// Native Veil can segment a single ratchet packet before forwarding it.
// Bound this unauthenticated cache independently of the complete inbox.
#[derive(Default)]
pub struct Fragments(std::collections::BTreeMap<([u8; 32], [u8; 16]), Partial>);
struct Partial {
    expires: web_time::Instant,
    address: (Recipient, [u8; 32]),
    content: [u8; 32],
    committed: bool,
    size: usize,
    buffered: usize,
    pieces: Vec<Option<Vec<u8>>>,
}
impl Fragments {
    fn push(&mut self, env: DeliveryEnvelope, expires: web_time::Instant) -> Option<Pending> {
        let part = ChunkedEnvelopePayload::decode(&env.payload).ok()?;
        let committed = ChunkedEnvelopePayload::commits_content(&env.payload);
        let count = part.chunk_count as usize;
        let size = part.total_size as usize;
        let sender = env.sender_node_id;
        if !(1..=16).contains(&count) || !(count..=16384).contains(&size) || part.data.is_empty() {
            return None;
        }
        let instant = web_time::Instant::now();
        self.0.retain(|_, p| p.expires > instant);
        let key = (sender, part.transfer_id);
        if !self.0.contains_key(&key)
            && (self.0.len() >= 32 || self.0.keys().filter(|k| k.0 == sender).count() >= 8)
        {
            return None;
        }
        let address = (env.recipient, env.app_id);
        let item = self.0.entry(key).or_insert_with(|| Partial {
            expires,
            address,
            content: part.orig_content_id,
            committed,
            size,
            buffered: 0,
            pieces: vec![None; count],
        });
        if item.address != address
            || item.content != part.orig_content_id
            || item.committed != committed
            || item.size != size
            || item.pieces.len() != count
            || item.buffered + part.data.len() > size
        {
            return None;
        }
        let slot = item.pieces.get_mut(part.chunk_index as usize)?;
        if slot.is_some() {
            return None;
        }
        item.expires = item.expires.min(expires);
        item.buffered += part.data.len();
        *slot = Some(part.data);
        if item.buffered != size {
            return None;
        }
        let item = self.0.remove(&key)?;
        let mut digest =
            ChunkContentCommitment::new(&env, part.transfer_id, part.chunk_count, part.total_size);
        let mut body = Vec::with_capacity(size);
        for bytes in item.pieces {
            let bytes = bytes?;
            if committed {
                digest.append(ChunkContentCommitment::leaf(&bytes));
            }
            body.extend(bytes);
        }
        if committed && digest.content_id() != item.content {
            return None;
        }
        Some(Pending {
            sender,
            expires: item.expires,
            body,
        })
    }
}

#[cfg(test)]
mod mailbox_rotation_tests {
    use super::*;
    use crate::epoch_clock::{Checkpoint, PERIOD_SECS};
    use veil_e2e::MLKEM_SEED_MIN_OVERLAP_SECS;

    fn signer() -> ed25519_dalek::SigningKey {
        ed25519_dalek::SigningKey::from_bytes(&[7u8; 32])
    }

    fn proof() -> IdentityProof {
        let s = signer();
        let pk = s.verifying_key().to_bytes();
        IdentityProof {
            node_id: veil_crypto::identity::compute_node_id(&pk),
            master_algo: veil_proto::identity_document::ALGO_ED25519,
            master_pubkey: pk.to_vec(),
            identity_algo: veil_proto::identity_document::ALGO_ED25519,
            identity_pubkey: pk.to_vec(),
            device_id: [3u8; 32],
            key_valid_from_unix: 0,
            key_valid_until_unix: u64::MAX,
            master_sig: vec![],
            proof_valid_until_unix: 0,
            freshness_hour: 0,
            ephemeral_x25519_pk: [0; 32],
            ephemeral_sig: vec![],
        }
    }

    /// The default path must not re-key an existing profile: it stays at epoch 0
    /// and derives the same key it always did.
    #[test]
    fn the_default_stays_at_epoch_zero() {
        let p = proof();
        let s = signer();
        let plain = Direct::new(&p, &s).expect("plain");
        let explicit = Direct::new_at_epoch(&p, &s, 0).expect("explicit");
        assert_eq!(plain.mailbox_epoch(), 0);
        assert_eq!(plain.mlkem_ek(), explicit.mlkem_ek());
    }

    /// A later epoch gives a different mailbox key, so a leaked seed no longer
    /// covers the whole history.
    #[test]
    fn a_later_epoch_derives_a_different_key() {
        let p = proof();
        let s = signer();
        let first = Direct::new_at_epoch(&p, &s, 0).unwrap();
        let later = Direct::new_at_epoch(&p, &s, 5).unwrap();
        assert_eq!(later.mailbox_epoch(), 5);
        assert_ne!(first.mlkem_ek(), later.mlkem_ek());
    }

    /// Rotation advances the advertised key and refuses to go backwards or to
    /// stand still. The ring enforces this; the wrapper must not soften it.
    #[test]
    fn rotation_advances_and_never_goes_backwards() {
        let p = proof();
        let s = signer();
        let d = Direct::new(&p, &s).unwrap();
        let before = d.mlkem_ek();
        assert!(d.rotate_mailbox(&s, 1, MLKEM_SEED_MIN_OVERLAP_SECS));
        assert_eq!(d.mailbox_epoch(), 1);
        assert_ne!(d.mlkem_ek(), before);
        // Same epoch and a lower one are both refused.
        assert!(!d.rotate_mailbox(&s, 1, MLKEM_SEED_MIN_OVERLAP_SECS));
        assert!(!d.rotate_mailbox(&s, 0, MLKEM_SEED_MIN_OVERLAP_SECS));
        assert_eq!(d.mailbox_epoch(), 1);
    }

    /// An overlap under the native floor is refused rather than clamped: too short
    /// an overlap would lose mail sealed to the outgoing key.
    #[test]
    fn a_short_overlap_is_refused() {
        let p = proof();
        let s = signer();
        let d = Direct::new(&p, &s).unwrap();
        assert!(!d.rotate_mailbox(&s, 1, 60));
        assert_eq!(d.mailbox_epoch(), 0);
    }

    /// The checkpoint and the ring agree: the epoch a checkpoint selects is the one
    /// the mailbox key is derived for, so the two cannot drift apart.
    #[test]
    fn the_checkpoint_epoch_is_the_one_the_key_uses() {
        let p = proof();
        let s = signer();
        let c = Checkpoint::first(0, 0, PERIOD_SECS)
            .unwrap()
            .advance(PERIOD_SECS * 2 + 10, PERIOD_SECS)
            .unwrap();
        let d = Direct::new_at_epoch(&p, &s, c.epoch).unwrap();
        assert_eq!(d.mailbox_epoch(), c.epoch);
        assert_eq!(c.epoch, 2);
    }
}

#[cfg(test)]
mod advertised_ek_tests {
    use super::*;

    /// The key advertised to a peer must be the one this side can actually open:
    /// the ring's current encapsulation key, at the ML-KEM-768 size the native
    /// cache expects. Advertising anything else would hand peers a key that
    /// cannot be used.
    #[test]
    fn the_advertised_ek_is_the_rings_current_one() {
        let d = Direct::for_test([1u8; 32]);
        let ek = d.mlkem_ek();
        assert_eq!(ek.len(), veil_types::ML_KEM_768_EK_LEN);
        assert_eq!(ek.as_slice(), d.me.seed_ring.current_ek());
    }
}

#[cfg(test)]
mod receipt_tests {
    use super::*;
    use veil_proto::delivery::{delivery_status as code, DeliveryStatusPayload};

    fn status(content_id: [u8; 32], status: u8, mac: [u8; 32]) -> DeliveryStatusPayload {
        DeliveryStatusPayload { content_id, status, mac }
    }

    /// The MAC domains are the ones the native recipient uses, so a receipt it
    /// sends is accepted here rather than merely one we invent ourselves.
    #[test]
    fn the_two_domains_differ_and_match_the_native_ones() {
        let key = [9u8; 32];
        let id = [4u8; 32];
        assert_eq!(delivered_mac(&key, &id), *blake3::keyed_hash(&key, &id).as_bytes());
        let mut h = blake3::Hasher::new_keyed(&key);
        h.update(b"veil/pnet/relayed-delivered/v1");
        h.update(&id);
        assert_eq!(relayed_mac(&key, &id), *h.finalize().as_bytes());
        assert_ne!(delivered_mac(&key, &id), relayed_mac(&key, &id));
    }

    /// A receipt whose MAC does not prove the recipient must confirm nothing,
    /// and must not consume the pending entry either.
    #[test]
    fn a_forged_or_mismatched_receipt_confirms_nothing() {
        let id = [1u8; 32];
        let key = [2u8; 32];
        let mut direct = Direct::for_test(key);
        direct.track_for_test(id, 100);
        // Right content id, wrong MAC: an on-path relay's guess.
        assert!(direct.confirm_status(&status(id, code::DELIVERED, [0u8; 32])).is_none());
        // A status that is not a delivery is not a confirmation.
        let good = delivered_mac(&key, &id);
        assert!(direct.confirm_status(&status(id, code::QUEUED, good)).is_none());
        assert!(direct.confirm_status(&status(id, code::ACCEPTED, good)).is_none());
        // An unknown content id confirms nothing even with a valid-looking MAC.
        let other = [7u8; 32];
        assert!(direct.confirm_status(&status(other, code::DELIVERED, delivered_mac(&key, &other))).is_none());
        // Still pending: none of the refusals above ate the entry.
        assert_eq!(direct.unconfirmed_len(), 1);
        // The genuine receipt does confirm, and consumes it exactly once.
        assert_eq!(direct.confirm_status(&status(id, code::DELIVERED, good)), Some(id));
        assert_eq!(direct.unconfirmed_len(), 0);
        assert!(direct.confirm_status(&status(id, code::DELIVERED, good)).is_none());
    }

    /// A relayed receipt is accepted in its own domain and refused in the other.
    #[test]
    fn a_relayed_receipt_uses_its_own_domain() {
        let id = [3u8; 32];
        let key = [5u8; 32];
        let mut direct = Direct::for_test(key);
        direct.track_for_test(id, 100);
        assert!(direct
            .confirm_status(&status(id, code::RELAYED_DELIVERED, delivered_mac(&key, &id)))
            .is_none());
        assert_eq!(
            direct.confirm_status(&status(id, code::RELAYED_DELIVERED, relayed_mac(&key, &id))),
            Some(id)
        );
    }

    /// Retransmission is offered for what is overdue, counts attempts, and can be
    /// abandoned; nothing is offered before the wait has elapsed.
    #[test]
    fn overdue_retransmission_is_bounded_and_countable() {
        let id = [6u8; 32];
        let mut direct = Direct::for_test([8u8; 32]);
        direct.track_for_test(id, 100);
        assert!(direct.overdue(105, 10).is_empty());
        assert_eq!(direct.overdue(110, 10), vec![id]);
        assert_eq!(direct.retried(&id), Some(2));
        assert_eq!(direct.retried(&id), Some(3));
        assert!(direct.abandon(&id));
        assert!(direct.overdue(200, 10).is_empty());
        assert_eq!(direct.retried(&id), None);
    }
}

#[test]
fn sibling_packets_are_separate_from_contact_messages() {
    let now = 1_800_000_000;
    let (contact, mut family, doc) = crate::probe::tests::signed_family(11, &[12, 13]);
    let chunk = b"device snapshot";
    assert!(family[0].send(&contact, doc.node_id, chunk, now, [9; 32]).is_none());
    for address in [[0;32], doc.identity_keys[0].device_id] {
        assert!(family[0].send_sibling(&contact, address, chunk, now, [9;32]).is_none());
    }
    let frames = family[0].send_sibling(&contact, doc.identity_keys[1].device_id, chunk, now, [9; 32]).unwrap();
    assert_eq!(frames.len(), 1);
    let receiver = &family[1];
    let mut fragments = Fragments::default();
    assert!(receiver.pending(&frames[0], now, &mut fragments).is_none());
    let mut next = || receiver.pending_for(&frames[0], now, &mut fragments, true).unwrap();
    assert!(receiver.receive(&contact, next(), now).is_none());
    let (from, body) = receiver.receive_sibling(&contact, next(), now).unwrap();
    assert_eq!(from, doc.identity_keys[0].device_id);
    assert_eq!(body, chunk);
    assert!(receiver.receive_sibling(&contact, next(), now).is_none());
}
