//! Single-device xVeil inbox. Only route frames for the currently verified peer.
use crate::contacts::Contact;
use std::sync::Arc;
use veil_e2e::ratchet::{self, PeerDeviceKeys, PeerRatchetKeys, RatchetIdentity, RatchetStore};
use veil_proto::{
    delivery::{DeliveryEnvelope, ForwardPayload},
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
}

impl Direct {
    pub fn new(proof: &IdentityProof, signer: &ed25519_dalek::SigningKey) -> Option<Self> {
        let seed = veil_crypto::identity::derive_mlkem_dk_seed_epoch(signer.as_bytes(), 0);
        let ek = veil_e2e::keypair_from_dk_seed(&seed).ok()?.0;
        Some(Self {
            store: RatchetStore::new(),
            me: RatchetIdentity {
                local_node_id: proof.node_id,
                local_instance_id: proof.device_id[..16].try_into().ok()?,
                seed_ring: Arc::new(veil_e2e::MlKemSeedRing::new(0, *seed, ek)),
            },
            device: proof.device_id,
            start: proof.key_valid_from_unix,
            end: proof.key_valid_until_unix,
        })
    }

    pub fn send(
        &self,
        contact: &Contact,
        target: [u8; 32],
        data: &[u8],
        now: u64,
        hop: [u8; 32],
    ) -> Option<Vec<u8>> {
        if !(self.start..self.end).contains(&now) || !(1..=4096).contains(&data.len()) {
            return None;
        }
        let (node, key) = contact.single(now)?;
        if target != node || node == self.me.local_node_id {
            return None;
        }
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
        let (payload, _) = ratchet::seal(&self.store, &self.me, peer, data, now).ok()?;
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
                    require_ack: false,
                },
                relay_hops: 0,
                delivery_attempt: None,
                traffic_class: None,
            }
            .encode(),
        )
    }

    pub fn pending(&self, body: &[u8], now: u64) -> Option<Pending> {
        if !(self.start..self.end).contains(&now) || body.len() > 16384 {
            return None;
        }
        let env = ForwardPayload::decode(body).ok()?.envelope;
        let node = env.sender_node_id;

        if node == self.me.local_node_id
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
        Some(Pending {
            sender: node,
            expires: web_time::Instant::now().checked_add(ttl)?,
            body: body.to_vec(),
        })
    }

    pub fn receive(&self, contact: &Contact, pending: Pending, now: u64) -> Option<Vec<u8>> {
        let (node, key) = contact.single(now)?;
        if pending.sender != node
            || !(self.start..self.end).contains(&now)
            || pending.expires <= web_time::Instant::now()
        {
            return None;
        }
        let env = ForwardPayload::decode(&pending.body).ok()?.envelope;
        let mut devices = PeerDeviceKeys::default();
        devices.remember_verified_device(
            key.instance_id,
            key.ratchet_x25519_pubkey,
            key.valid_from_unix..=key.valid_until_unix,
            key.device_id,
        );
        let opened = ratchet::open(
            &self.store,
            &self.me,
            &node,
            &env.payload,
            Some(&devices),
            now,
        )
        .ok()?;
        (opened.authenticated
            && opened.sender_device_id == key.device_id
            && (1..=4096).contains(&opened.plaintext.len()))
        .then_some(opened.plaintext)
    }
}
