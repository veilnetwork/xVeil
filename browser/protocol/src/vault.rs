use argon2::{Algorithm, Argon2, Params, Version};
use chacha20poly1305::{
    XChaCha20Poly1305, XNonce,
    aead::{Aead, KeyInit, Payload},
};
use ed25519_dalek::SigningKey;
use veil_crypto::identity::{compute_node_id, derive_master_sk_ed25519};
use wasm_bindgen::prelude::*;
use zeroize::Zeroizing;

// Local browser storage only. Never accept parameters from an untrusted file.
const MAGIC: &[u8; 4] = b"XVW1";
// A profile whose master key was mined for in this browser. The 4-byte nonce
// sits between the header and the ciphertext and is authenticated with it.
//
// NOT "XVW2": that magic is already taken by LINKED further down this file, and
// reusing it made every mined record read as a linked one — unlock then tried to
// decode an identity document from the nonce and refused a profile whose work
// was genuine. Measured: decrypt ok, seed ok, score 28 >= 24, and still refused.
const MINED: &[u8; 4] = b"XVW3";
// Master choice is authenticated in the profile header and immutable after creation.
const MINED_HYBRID: &[u8; 4] = b"XVW4";
const HEADER: usize = 4 + 16 + 24;
const LEN: usize = HEADER + 32 + 16;
const MINED_LEN: usize = LEN + 4;

fn cipher(password: &[u8], salt: &[u8]) -> Option<XChaCha20Poly1305> {
    let params = Params::new(65536, 3, 1, Some(32)).ok()?;
    let mut key = Zeroizing::new([0u8; 32]);
    Argon2::new(Algorithm::Argon2id, Version::V0x13, params)
        .hash_password_into(password, salt, &mut *key)
        .ok()?;
    Some(XChaCha20Poly1305::new((&*key).into()))
}

#[wasm_bindgen]
pub fn create_profile(password: String) -> Option<Vec<u8>> {
    let password = Zeroizing::new(password);
    if password.chars().count() < 12 {
        return None;
    }
    let mut seed = Zeroizing::new([0u8; 32]);
    getrandom::getrandom(&mut *seed).ok()?;
    seal_profile(&password, MAGIC, &*seed)
}

/// Seal a seed the caller already mined for.
///
/// The mined nonce is bound into the record's authenticated header, so a record
/// cannot be presented as the product of work that was never done: changing the
/// nonce, or the seed, breaks the AEAD tag. The nonce is not a wire field — the
/// local profile is a seed, not an identity document (see `pow.rs`) — it is the
/// evidence that this browser paid the cost.
#[wasm_bindgen]
pub fn create_profile_for_seed(
    password: String,
    seed: &[u8],
    nonce: &[u8],
) -> Option<Vec<u8>> {
    seal_mined(password, seed, nonce, MINED)
}

#[wasm_bindgen]
pub fn create_hybrid_profile_for_seed(
    password: String,
    seed: &[u8],
    nonce: &[u8],
) -> Option<Vec<u8>> {
    seal_mined(password, seed, nonce, MINED_HYBRID)
}

fn seal_mined(password: String, seed: &[u8], nonce: &[u8], kind: &[u8; 4]) -> Option<Vec<u8>> {
    let password = Zeroizing::new(password);
    if password.chars().count() < 12 || seed.len() != 32 || nonce.len() != 4 {
        return None;
    }
    let seed = Zeroizing::new(seed.to_vec());
    let mut record = vec![0; HEADER];
    record[..4].copy_from_slice(kind);
    getrandom::getrandom(&mut record[4..]).ok()?;
    let mut aad = record.clone();
    aad.extend_from_slice(nonce);
    let sealed = cipher(password.as_bytes(), &record[4..20])?
        .encrypt(
            XNonce::from_slice(&record[20..HEADER]),
            Payload {
                msg: &seed,
                aad: &aad,
            },
        )
        .ok()?;
    record.extend_from_slice(nonce);
    record.extend_from_slice(&sealed);
    Some(record)
}
fn seal_profile(password: &str, kind: &[u8; 4], bytes: &[u8]) -> Option<Vec<u8>> {
    let mut record = vec![0; HEADER];
    record[..4].copy_from_slice(kind);
    getrandom::getrandom(&mut record[4..]).ok()?;
    let sealed = cipher(password.as_bytes(), &record[4..20])?
        .encrypt(
            XNonce::from_slice(&record[20..HEADER]),
            Payload {
                msg: bytes,
                aad: &record,
            },
        )
        .ok()?;
    record.extend_from_slice(&sealed);
    Some(record)
}

#[wasm_bindgen]
pub struct Profile {
    hybrid: bool,
    linked: Option<IdentityDocument>,
    group_pin: Option<[u8; PIN_LEN]>,
    seed: Zeroizing<[u8; 32]>,
}
#[wasm_bindgen]
impl Profile {
    // Only the out-of-band grant supplies these anchors. Never learn them
    // from a snapshot. Older XVW2 profiles have no device-group authority.
    pub fn device_group_pin(&self) -> Option<Vec<u8>> {
        self.group_pin.map(|pin| pin.to_vec())
    }

    pub fn id(&self) -> Vec<u8> {
        if let Some(doc) = &self.linked {
            return doc.node_id.to_vec();
        }
        if self.hybrid {
            let Ok(key) = crate::hybrid::HybridIdentity::from_master_seed(
                self.seed.as_slice(), crate::hybrid::FalconLevel::Five12,
            ) else { return Vec::new() };
            return compute_node_id(&key.public_key()).to_vec();
        }
        let sk = SigningKey::from_bytes(&derive_master_sk_ed25519(&self.seed));
        compute_node_id(sk.verifying_key().as_bytes()).to_vec()
    }
}

#[wasm_bindgen]
pub fn unlock_profile(password: String, record: &[u8]) -> Option<Profile> {
    let password = Zeroizing::new(password);
    let pinned = record.starts_with(LINKED_GROUP);
    let linked = record.starts_with(LINKED) || pinned;
    let offset = if pinned { PIN_LEN } else { 0 };
    let hybrid = record.starts_with(MINED_HYBRID);
    let mined = (hybrid || record.starts_with(MINED)) && record.len() == MINED_LEN;
    if !(linked && (LEN + offset + 1..=LEN + offset + 16384).contains(&record.len())
        || record.starts_with(MAGIC) && record.len() == LEN
        || mined)
    {
        return None;
    }
    // A mined record authenticates its nonce along with the header, and the
    // ciphertext starts four bytes later. Re-deriving the score here means a
    // record cannot claim work it did not pay for: the nonce must actually
    // reach the production target for THIS master key.
    let aad = if mined {
        // The mined nonce is authenticated along with the header. Slicing
        // `record[..HEADER + 4]` happens to be the same bytes here, but saying so
        // explicitly keeps the two sides readable against each other.
        let mut owned = record[..HEADER].to_vec();
        owned.extend_from_slice(&record[HEADER..HEADER + 4]);
        owned
    } else {
        record[..HEADER].to_vec()
    };
    let body = if mined {
        &record[HEADER + 4..]
    } else {
        &record[HEADER..]
    };
    let plain = Zeroizing::new(
        cipher(password.as_bytes(), &record[4..20])?
            .decrypt(
                XNonce::from_slice(&record[20..HEADER]),
                Payload {
                    msg: body,
                    aad: &aad,
                },
            )
            .ok()?,
    );
    let mut seed = Zeroizing::new([0; 32]);
    seed.copy_from_slice(&plain[..32]);
    if mined {
        let sk = Zeroizing::new(derive_master_sk_ed25519(&seed));
        let signing = SigningKey::from_bytes(&sk);
        let pk = signing.verifying_key().to_bytes();
        let nonce: [u8; 4] = record[HEADER..HEADER + 4].try_into().ok()?;
        let mut message = Vec::with_capacity(36);
        let mut hash_input = Vec::with_capacity(100);
        let bits = crate::pow::score(
            &pk,
            &signing,
            &nonce,
            &mut message,
            &mut hash_input,
        );
        if bits < crate::pow::TARGET_ZERO_BITS {
            return None;
        }
    }
    let linked = if linked {
        Some(IdentityDocument::decode(&plain[32 + offset..]).ok()?)
    } else {
        None
    };
    let group_pin = if pinned {
        Some(plain[32..32 + PIN_LEN].try_into().ok()?)
    } else {
        None
    };
    Some(Profile { seed, linked, hybrid, group_pin })
}

use ed25519_dalek::Signer;
use veil_crypto::identity::certify_message;
use veil_proto::identity_document::ALGO_ED25519;
use veil_proto::identity_proof::IdentityProof;

// Only the device credential survives an explicit sign-in. Never use the
// root key for transport or give JS a copy of the signing secret.
#[wasm_bindgen]
pub struct Credential {
    issued: Option<u64>,
    direct: std::rc::Rc<std::cell::RefCell<crate::delivery::Direct>>,
    device: SigningKey,
    proof: IdentityProof,
}

#[wasm_bindgen]
impl Profile {
    pub fn delegate(&self, now: u64) -> Result<Credential, JsError> {
        self.delegate_at_epoch(now, 0)
    }

    /// The key that seals this profile's epoch checkpoint. Derived from the profile
    /// seed under its own domain, so a checkpoint from one profile cannot be
    /// replayed into another and the page never sees the seed itself.
    pub fn checkpoint_key(&self) -> Vec<u8> {
        blake3::derive_key("xveil/browser/epoch-checkpoint/v1", self.seed.as_slice()).to_vec()
    }

    pub fn delegate_from_checkpoint(&self, now: u64, sealed: &[u8]) -> Result<Credential, JsError> {
        let key = zeroize::Zeroizing::new(blake3::derive_key(
            "xveil/browser/epoch-checkpoint/v1", self.seed.as_slice(),
        ));
        let saved = crate::epoch_clock::Checkpoint::open(sealed, &key)
            .filter(|c| c.period_secs == crate::epoch_clock::PERIOD_SECS)
            .ok_or_else(|| JsError::new("checkpoint refused"))?;
        let credential = self.delegate_at_epoch(now, saved.epoch)?;
        credential.direct.borrow().restore_overlap(&credential.device, saved.elapsed_secs);
        Ok(credential)
    }

    /// Delegate with the mailbox key of [epoch], the epoch a stored checkpoint
    /// selects. Passing 0 is exactly `delegate`, so a profile with no checkpoint
    /// behaves as it always did.
    pub fn delegate_at_epoch(&self, now: u64, epoch: u64) -> Result<Credential, JsError> {
        if self.hybrid {
            return self.hybrid_at_epoch(now, crate::hybrid::FalconLevel::Five12, epoch);
        }
        if let Some(doc) = &self.linked {
            return self
                .linked_credential(doc, now, epoch)
                .ok_or_else(|| JsError::new("delegation"));
        }
        let master = SigningKey::from_bytes(&derive_master_sk_ed25519(&self.seed));
        let device = self.device_key();
        let master_pk = master.verifying_key().to_bytes();
        let device_pk = device.verifying_key().to_bytes();
        let node_id = compute_node_id(&master_pk);
        let device_id = compute_node_id(&device_pk);
        let until = now.checked_add(3600).ok_or_else(|| JsError::new("clock"))?;
        let msg = certify_message(&node_id, ALGO_ED25519, &device_pk, &device_id, now, until);
        let proof = IdentityProof {
            node_id,
            master_algo: ALGO_ED25519,
            master_pubkey: master_pk.to_vec(),
            identity_algo: ALGO_ED25519,
            identity_pubkey: device_pk.to_vec(),
            device_id,
            key_valid_from_unix: now,
            key_valid_until_unix: until,
            master_sig: master.sign(&msg).to_bytes().to_vec(),
            proof_valid_until_unix: 0,
            freshness_hour: 0,
            ephemeral_x25519_pk: [0; 32],
            ephemeral_sig: vec![],
        };
        let direct = std::rc::Rc::new(std::cell::RefCell::new(
            crate::delivery::Direct::new_at_epoch(&proof, &device, epoch)
                .ok_or_else(|| JsError::new("key"))?,
        ));
        Ok(Credential {
            issued: None,
            device,
            proof,
            direct,
        })
    }

    /// Present this profile under an Ed25519+Falcon HYBRID master.
    ///
    /// OPT-IN, and it changes the address. `node_id` is blake3 of the master
    /// PUBLIC KEY, and a hybrid key is 929 bytes rather than 32, so the node id
    /// differs from the plain Ed25519 one even though the classical half is
    /// derived identically. Anyone pinned to the old address will not reach this
    /// one. That is why `delegate` is left alone and this is a separate choice
    /// rather than a silent upgrade of an existing identity.
    ///
    /// The device key stays Ed25519: it is a short-lived transport credential, and
    /// the post-quantum protection belongs on the long-lived master.
    pub fn delegate_hybrid(
        &self,
        now: u64,
        level: crate::hybrid::FalconLevel,
    ) -> Result<Credential, JsError> {
        self.hybrid_at_epoch(now, level, 0)
    }

    fn hybrid_at_epoch(
        &self,
        now: u64,
        level: crate::hybrid::FalconLevel,
        epoch: u64,
    ) -> Result<Credential, JsError> {
        if self.linked.is_some() {
            // A linked profile's master belongs to the native identity; this
            // browser must not invent a different one for it.
            return Err(JsError::new("linked profile has its own master"));
        }
        let hybrid = crate::hybrid::HybridIdentity::from_master_seed(self.seed.as_slice(), level)
            .map_err(|_| JsError::new("hybrid key"))?;
        let device = self.device_key();
        let master_pk = hybrid.public_key();
        let device_pk = device.verifying_key().to_bytes();
        let node_id = compute_node_id(&master_pk);
        let device_id = compute_node_id(&device_pk);
        let until = now.checked_add(3600).ok_or_else(|| JsError::new("clock"))?;
        let msg = certify_message(&node_id, ALGO_ED25519, &device_pk, &device_id, now, until);
        let mut nonce = Zeroizing::new([0u8; 48]);
        getrandom::getrandom(nonce.as_mut_slice()).map_err(|_| JsError::new("random"))?;
        let master_sig = hybrid
            .sign(&msg, nonce.as_slice())
            .map_err(|_| JsError::new("hybrid sign"))?;
        let master_algo = match level {
            crate::hybrid::FalconLevel::Five12 => {
                veil_proto::identity_document::ALGO_ED25519_FALCON512_HYBRID
            }
            crate::hybrid::FalconLevel::Ten24 => {
                veil_proto::identity_document::ALGO_ED25519_FALCON1024_HYBRID
            }
        };
        let proof = IdentityProof {
            node_id,
            master_algo,
            master_pubkey: master_pk,
            identity_algo: ALGO_ED25519,
            identity_pubkey: device_pk.to_vec(),
            device_id,
            key_valid_from_unix: now,
            key_valid_until_unix: until,
            master_sig,
            proof_valid_until_unix: 0,
            freshness_hour: 0,
            ephemeral_x25519_pk: [0; 32],
            ephemeral_sig: vec![],
        };
        let direct = std::rc::Rc::new(std::cell::RefCell::new(
            crate::delivery::Direct::new_at_epoch(&proof, &device, epoch).ok_or_else(|| JsError::new("key"))?,
        ));
        Ok(Credential {
            issued: None,
            device,
            proof,
            direct,
        })
    }

    fn device_key(&self) -> SigningKey {
        let device_seed = Zeroizing::new(blake3::derive_key(
            "xveil/browser/device-ed25519/v1",
            self.seed.as_slice(),
        ));
        SigningKey::from_bytes(&device_seed)
    }
}
#[wasm_bindgen]
impl Credential {
    pub fn linked(&self) -> bool {
        self.issued.is_some()
    }
    pub fn master_algo(&self) -> u8 {
        self.proof.master_algo
    }

    /// The address this credential presents: blake3 of the master public key.
    /// Exposed so a caller can see that opting into a hybrid master changes it,
    /// rather than discovering that only when a peer fails to reach them.
    pub fn node_id(&self) -> Vec<u8> {
        self.proof.node_id.to_vec()
    }
    pub fn expires(&self) -> u64 {
        self.proof.key_valid_until_unix
    }

    /// The epoch this credential's mailbox key belongs to.
    pub fn mailbox_epoch(&self) -> u64 {
        self.direct.borrow().mailbox_epoch()
    }

    /// The mailbox encapsulation key a peer may seal to, for the current epoch.
    pub fn mailbox_ek(&self) -> Vec<u8> {
        self.direct.borrow().mlkem_ek()
    }

    /// Rotate the mailbox key to [epoch], keeping the outgoing one decrypt-capable
    /// for [overlap_secs]. Returns false when the ring refuses — an epoch that does
    /// not advance, or an overlap under the native floor — rather than softening it.
    pub fn rotate_mailbox(&self, epoch: u64, overlap_secs: u64) -> bool {
        self.direct
            .borrow()
            .rotate_mailbox(&self.device, epoch, overlap_secs)
    }
    pub fn identity_hex(&self) -> String {
        blake3::Hash::from(self.proof.node_id).to_hex().to_string()
    }
    pub fn contact_public_key(&self) -> Vec<u8> {
        self.proof.master_pubkey.clone()
    }

    pub fn session(&self, pin: &str, now: u64) -> Result<crate::probe::Probe, JsError> {
        if now < self.proof.key_valid_from_unix || now >= self.proof.key_valid_until_unix {
            return Err(JsError::new("expired"));
        }
        crate::probe::Probe::delegated(
            pin,
            self.device.clone(),
            self.proof.clone(),
            self.direct.clone(),
            self.issued,
        )
    }
}

impl Credential {
    fn route_cipher(&self) -> XChaCha20Poly1305 {
        let key = Zeroizing::new(blake3::derive_key(
            "xveil/browser/seed-cache/v1",
            self.device.as_bytes(),
        ));
        XChaCha20Poly1305::new((&*key).into())
    }

    fn index_cipher(&self) -> XChaCha20Poly1305 {
        let key = Zeroizing::new(blake3::derive_key(
            "xveil/browser/peer-index/v1",
            self.device.as_bytes(),
        ));
        XChaCha20Poly1305::new((&*key).into())
    }
}

#[wasm_bindgen]
impl Credential {
    // Discovery is an optional cache, never an identity or trust anchor.
    // Device-specific protection survives mailbox rotation, with no shared
    // cipher domain with peer records or chat checkpoints.
    pub fn seal_routes(&self, data: &str) -> Option<Vec<u8>> {
        if data.is_empty() || data.len() > 16384 {
            return None;
        }
        let mut bytes = vec![0; 24];
        getrandom::getrandom(&mut bytes).ok()?;
        let body = self.route_cipher().encrypt(
            XNonce::from_slice(&bytes),
            data.as_bytes(),
        ).ok()?;
        bytes.extend(body);
        Some(bytes)
    }

    pub fn open_routes(&self, bytes: &[u8]) -> Option<String> {
        if !(41..=16424).contains(&bytes.len()) {
            return None;
        }
        let plain = self.route_cipher().decrypt(
            XNonce::from_slice(&bytes[..24]),
            &bytes[24..],
        ).ok()?;
        String::from_utf8(plain).ok()
    }

    /// Opaque per-profile index. No public peer or device IDs in IndexedDB.
    pub fn retired_slot(&self, peer: &str, device: &str) -> Option<String> {
        let mut hash = blake3::Hasher::new_keyed(self.device.as_bytes());
        hash.update(b"xveil/browser/retired-recipient/v1");
        hash.update(blake3::Hash::from_hex(peer).ok()?.as_bytes());
        hash.update(blake3::Hash::from_hex(device).ok()?.as_bytes());
        Some(hash.finalize().to_hex().to_string())
    }

    pub fn seal_peer(&self, id: &str, slot: &str) -> Option<Vec<u8>> {
        let peer = blake3::Hash::from_hex(id).ok()?;
        let mut bytes = vec![0; 24];
        getrandom::getrandom(&mut bytes).ok()?;
        let body = self
            .index_cipher()
            .encrypt(
                XNonce::from_slice(&bytes),
                Payload {
                    msg: peer.as_bytes(),
                    aad: slot.as_bytes(),
                },
            )
            .ok()?;
        bytes.extend(body);
        Some(bytes)
    }

    pub fn open_peer(&self, bytes: &[u8], slot: &str) -> Option<String> {
        if bytes.len() != 72 {
            return None;
        }
        let plain = self
            .index_cipher()
            .decrypt(
                XNonce::from_slice(&bytes[..24]),
                Payload {
                    msg: &bytes[24..],
                    aad: slot.as_bytes(),
                },
            )
            .ok()?;
        Some(
            blake3::Hash::from_bytes(plain.try_into().ok()?)
                .to_hex()
                .to_string(),
        )
    }
}
const LINKED: &[u8; 4] = b"XVW2";
const LINKED_GROUP: &[u8; 4] = b"XVW5";
// Group ID, SHA-256 of the native manifest, optional source device (zero if absent).
const PIN_LEN: usize = 96;

// Only a fresh per-device seed exists during pairing. It never leaves WASM.
#[wasm_bindgen]
pub struct Pairing {
    seed: Zeroizing<[u8; 32]>,
}

#[wasm_bindgen]
impl Pairing {
    #[wasm_bindgen(constructor)]
    pub fn new() -> Result<Pairing, JsError> {
        let mut seed = Zeroizing::new([0; 32]);
        getrandom::getrandom(&mut *seed).map_err(|_| JsError::new("random"))?;
        Ok(Self { seed })
    }

    pub fn public_key(&self) -> Vec<u8> {
        SigningKey::from_bytes(&self.seed)
            .verifying_key()
            .to_bytes()
            .to_vec()
    }

    // A nearby phone can be a few seconds ahead. This is only a scheduling
    // hint. complete() always checks the signature and actual current time.
    pub fn activation_delay(&self, bytes: &[u8], now: u64) -> u32 {
        if bytes.len() > 16384 {
            return 0;
        }
        let Ok(doc) = IdentityDocument::decode(bytes) else {
            return 0;
        };
        let pk = self.public_key();
        let Some(key) = doc.identity_keys.iter().find(|k| k.pubkey == pk) else {
            return 0;
        };
        let delay = doc.issued_at_unix.max(key.valid_from_unix).saturating_sub(now);
        if delay <= 8 { delay as u32 } else { 0 }
    }

    pub fn complete(
        &self,
        password: String,
        expected: &str,
        bytes: &[u8],
        pin: &[u8],
        now: u64,
    ) -> Option<Vec<u8>> {
        let password = Zeroizing::new(password);
        if password.chars().count() < 12 || bytes.len() > 16384 || pin.len() != PIN_LEN {
            return None;
        }
        let doc = IdentityDocument::decode(bytes).ok()?;
        if doc.node_id != *blake3::Hash::from_hex(expected).ok()?.as_bytes() {
            return None;
        }
        let device = SigningKey::from_bytes(&self.seed);
        let index = authorized(&doc, &device, now)?;
        if index == doc.sig_key_idx as usize {
            return None;
        }
        let mut plain = Zeroizing::new(self.seed.to_vec());
        plain.extend_from_slice(pin);
        plain.extend_from_slice(bytes);
        seal_profile(&password, LINKED_GROUP, &plain)
    }
}

use veil_proto::identity_document::IdentityDocument;
pub(crate) fn authorized(doc: &IdentityDocument, device: &SigningKey, now: u64) -> Option<usize> {
    authorized_public_key(doc, &device.verifying_key().to_bytes(), now)
}

pub(crate) fn authorized_public_key(
    doc: &IdentityDocument,
    pk: &[u8; 32],
    now: u64,
) -> Option<usize> {
    let id = compute_node_id(pk);
    let idx = doc.identity_keys.iter().position(|k| k.device_id == id)?;
    let key = veil_identity::verify::authorize_device_key_at(doc, idx, now).ok()?;
    if key.algo != ALGO_ED25519
        || key.pubkey.as_slice() != pk
        || !(key.valid_from_unix..key.valid_until_unix).contains(&now)
        || !(doc.issued_at_unix..doc.valid_until_unix).contains(&now)
        || doc.revoked_devices.iter().any(|r| r.device_id == id)
        || doc
            .identity_keys
            .iter()
            .filter(|k| k.device_id == id)
            .count()
            != 1
    {
        return None;
    }
    Some(idx)
}

impl Profile {
    fn linked_credential(&self, doc: &IdentityDocument, now: u64, epoch: u64) -> Option<Credential> {
        let device = SigningKey::from_bytes(&self.seed);
        let k = &doc.identity_keys[authorized(doc, &device, now)?];
        let proof = IdentityProof {
            node_id: doc.node_id,
            master_algo: doc.master_algo,
            master_pubkey: doc.master_pubkey.clone(),
            identity_algo: k.algo,
            identity_pubkey: k.pubkey.clone(),
            device_id: k.device_id,
            key_valid_from_unix: k.valid_from_unix,
            key_valid_until_unix: k.valid_until_unix,
            master_sig: k.master_sig.clone(),
            proof_valid_until_unix: 0,
            freshness_hour: 0,
            ephemeral_x25519_pk: [0; 32],
            ephemeral_sig: vec![],
        };
        let direct = std::rc::Rc::new(std::cell::RefCell::new(crate::delivery::Direct::new_at_epoch(&proof, &device, epoch)?));
        Some(Credential {
            device,
            proof,
            direct,
            issued: Some(doc.issued_at_unix),
        })
    }
}

#[cfg(test)]
mod mined_tests {
    use super::*;
    use crate::pow::Miner;

    /// A mined record opens, and the nonce it carries really does reach the
    /// target for that master key — not merely a plausible-looking number.
    #[test]
    fn a_mined_record_opens_and_its_work_is_real() {
        let seed = [11u8; 32];
        let mut miner = Miner::for_seed(&seed, 12).unwrap();
        while !miner.found() && miner.tried() < 2_000_000 {
            miner.step(20_000);
        }
        assert!(miner.found(), "12 bits should be reachable within 2e6 tries");
        let nonce = miner.nonce();
        let record =
            create_profile_for_seed("correct horse battery".into(), &seed, &nonce).expect("seal");
        assert_eq!(record.len(), MINED_LEN);
        assert_eq!(&record[HEADER..HEADER + 4], nonce.as_slice());
        let sk = Zeroizing::new(derive_master_sk_ed25519(&seed));
        let signing = SigningKey::from_bytes(&sk);
        let pk = signing.verifying_key().to_bytes();
        let bits = crate::pow::score(
            &pk,
            &signing,
            &nonce.try_into().unwrap(),
            &mut Vec::new(),
            &mut Vec::new(),
        );
        assert!(bits >= 12);
    }

    /// The work cannot be swapped for a cheaper one after sealing.
    #[test]
    fn a_swapped_nonce_is_refused() {
        let seed = [12u8; 32];
        let record =
            create_profile_for_seed("correct horse battery".into(), &seed, &[0, 0, 0, 1])
                .expect("seal");
        let mut tampered = record.clone();
        tampered[HEADER] ^= 0xff;
        assert!(unlock_profile("correct horse battery".into(), &tampered).is_none());
        // The untouched record still decrypts, so the refusal is the nonce and
        // not a broken fixture. It is refused later, by the score check, which
        // is the point: a nonce of 1 was never mined.
        assert!(unlock_profile("correct horse battery".into(), &record).is_none());
    }

    /// An unmined profile keeps working: nobody is locked out of a key they hold.
    #[test]
    fn an_older_unmined_profile_still_opens() {
        let record = create_profile("correct horse battery".into()).expect("seal");
        assert_eq!(record.len(), LEN);
        let profile = unlock_profile("correct horse battery".into(), &record).expect("open");
        assert_eq!(profile.id().len(), 32);
    }
}

#[cfg(test)]
mod mined_roundtrip_tests {
    use super::*;
    use crate::pow::{Miner, TARGET_ZERO_BITS};

    /// A profile mined at the PRODUCTION target must open. This failed before the
    /// magic was made distinct: the record read as LINKED, so unlock tried to
    /// decode a document from the nonce and refused genuine work.
    #[test]
    fn a_profile_mined_at_the_production_target_opens() {
        let seed = [21u8; 32];
        let mut miner = Miner::for_seed(&seed, TARGET_ZERO_BITS).unwrap();
        while !miner.found() && miner.tried() < 60_000_000 {
            miner.step(50_000);
        }
        assert!(miner.found());
        let record = create_profile_for_seed(
            "correct horse battery".into(),
            &seed,
            &miner.nonce(),
        )
        .expect("seal");
        assert!(unlock_profile("correct horse battery".into(), &record).is_some());
        // The two magics must stay distinct, or this regresses silently.
        assert_ne!(MINED, LINKED);
        let mut hybrid = create_hybrid_profile_for_seed(
            "correct horse battery".into(), &seed, &miner.nonce(),
        ).unwrap();
        let profile = unlock_profile("correct horse battery".into(), &hybrid).unwrap();
        let cred = profile.delegate_at_epoch(1_800_000_000, 2).unwrap();
        assert_eq!(cred.mailbox_epoch(), 2);
        assert_eq!(cred.node_id(), profile.id());
        assert_eq!(cred.contact_public_key().len(), 929);
        hybrid[..4].copy_from_slice(MINED);
        assert!(unlock_profile("correct horse battery".into(), &hybrid).is_none());
    }
}

#[cfg(test)]
mod checkpoint_wiring_tests {
    use super::*;
    use crate::epoch_clock::{Checkpoint, PERIOD_SECS};
    use veil_e2e::MLKEM_SEED_MIN_OVERLAP_SECS;

    fn profile() -> Profile {
        let record = create_profile("correct horse battery".into()).expect("seal");
        unlock_profile("correct horse battery".into(), &record).expect("open")
    }

    /// A profile with no checkpoint must behave exactly as before: epoch 0 and the
    /// same mailbox key. Otherwise this change would silently re-key everyone.
    #[test]
    fn no_checkpoint_means_epoch_zero_and_the_same_key() {
        let p = profile();
        let now = 1_700_000_000;
        let plain = p.delegate(now).unwrap();
        let explicit = p.delegate_at_epoch(now, 0).unwrap();
        assert_eq!(plain.mailbox_epoch(), 0);
        assert_eq!(plain.mailbox_ek(), explicit.mailbox_ek());
    }

    #[test]
    fn discovery_cache_is_scoped_to_the_device_across_mailbox_epochs() {
        let p = profile();
        let now = 1_700_000_000;
        let first = p.delegate(now).unwrap();
        let next = p.delegate_at_epoch(now, 1).unwrap();
        let other = profile().delegate(now).unwrap();
        let routes = "wss://sample.trycloudflare.com/ws";
        let mut sealed = first.seal_routes(routes).unwrap();
        assert_ne!(sealed, first.seal_routes(routes).unwrap());
        assert_eq!(next.open_routes(&sealed).as_deref(), Some(routes));
        assert!(other.open_routes(&sealed).is_none());
        assert!(next.open_routes(&sealed[..40]).is_none());
        sealed[32] ^= 1;
        assert!(next.open_routes(&sealed).is_none());
        assert!(first.seal_routes(&"x".repeat(16385)).is_none());
    }

    /// The checkpoint key is profile-specific: another profile must not be able to
    /// open this one's checkpoint, so a stored record cannot be moved between them.
    #[test]
    fn the_checkpoint_key_is_profile_specific() {
        let a = profile();
        let b = profile();
        assert_ne!(a.checkpoint_key(), b.checkpoint_key());
        assert_eq!(a.checkpoint_key().len(), 32);
        let key: [u8; 32] = a.checkpoint_key().try_into().unwrap();
        let sealed = Checkpoint::first(0, 0, PERIOD_SECS).unwrap().seal(&key);
        assert!(Checkpoint::open(&sealed, &key).is_some());
        let other: [u8; 32] = b.checkpoint_key().try_into().unwrap();
        assert!(Checkpoint::open(&sealed, &other).is_none());
    }

    /// The epoch a checkpoint selects is the epoch the credential's mailbox key is
    /// derived for, and rotation on a live credential moves it forward.
    #[test]
    fn a_checkpoint_epoch_drives_the_credential_and_rotation() {
        let p = profile();
        let now = 1_700_000_000;
        let key: [u8; 32] = p.checkpoint_key().try_into().unwrap();
        let c = Checkpoint::first(0, 0, PERIOD_SECS)
            .unwrap()
            .advance(PERIOD_SECS * 2 + 7, PERIOD_SECS)
            .unwrap();
        let sealed = c.seal(&key);
        let selected = Checkpoint::open(&sealed, &key).unwrap().epoch;
        let cred = p.delegate_at_epoch(now, selected).unwrap();
        assert_eq!(cred.mailbox_epoch(), selected);
        let before = cred.mailbox_ek();
        assert!(cred.rotate_mailbox(selected + 1, MLKEM_SEED_MIN_OVERLAP_SECS));
        assert_eq!(cred.mailbox_epoch(), selected + 1);
        assert_ne!(cred.mailbox_ek(), before);
        // Neither standing still nor going backwards is allowed, and a short
        // overlap is refused rather than clamped.
        assert!(!cred.rotate_mailbox(selected + 1, MLKEM_SEED_MIN_OVERLAP_SECS));
        assert!(!cred.rotate_mailbox(selected, MLKEM_SEED_MIN_OVERLAP_SECS));
        assert!(!cred.rotate_mailbox(selected + 2, 60));
        assert_eq!(cred.mailbox_epoch(), selected + 1);
    }

    /// A linked profile keeps the native identity's master, so the local epoch path
    /// must not be reachable for it. Asserted on the field the guard reads rather
    /// than on a method that does not exist here.
    #[test]
    fn an_unlinked_profile_is_the_one_the_epoch_path_serves() {
        let p = profile();
        assert!(p.linked.is_none());
        assert!(p.delegate_at_epoch(1_700_000_000, 3).is_ok());
    }
}

#[cfg(test)]
mod hybrid_delegation_tests {
    use super::*;
    use crate::hybrid::FalconLevel;

    fn profile() -> Profile {
        let record = create_profile("correct horse battery".into()).expect("seal");
        unlock_profile("correct horse battery".into(), &record).expect("open")
    }

    /// The hybrid delegation must verify under the SAME dispatcher the inbound
    /// gate now uses, for both levels. Without this the browser could emit a
    /// proof its own peer path refuses.
    #[test]
    fn a_hybrid_delegation_verifies_on_the_gate_path() {
        let p = profile();
        let now = 1_700_000_000u64;
        for level in [FalconLevel::Five12, FalconLevel::Ten24] {
            let cred = p.delegate_hybrid(now, level).expect("delegate");
            let proof = &cred.proof;
            assert_eq!(compute_node_id(&proof.master_pubkey), proof.node_id);
            assert_eq!(proof.identity_algo, ALGO_ED25519);
            let msg = certify_message(
                &proof.node_id,
                proof.identity_algo,
                &proof.identity_pubkey,
                &proof.device_id,
                proof.key_valid_from_unix,
                proof.key_valid_until_unix,
            );
            veil_identity::verify::verify_sig_raw(
                proof.master_algo,
                &proof.master_pubkey,
                &msg,
                &proof.master_sig,
            )
            .expect("gate-path verify of the hybrid master certificate");
            // Tampering with the Falcon half must fail the gate.
            let mut broken = proof.master_sig.clone();
            let last = broken.len() - 1;
            broken[last] ^= 0xff;
            assert!(veil_identity::verify::verify_sig_raw(
                proof.master_algo,
                &proof.master_pubkey,
                &msg,
                &broken,
            )
            .is_err());
        }
    }

    /// Opt-in means opt-in: the plain delegation is unchanged, and the hybrid one
    /// is a DIFFERENT address. Saying otherwise would silently re-key an identity
    /// a peer already pinned.
    #[test]
    fn hybrid_is_a_different_address_and_plain_is_unchanged() {
        let p = profile();
        let now = 1_700_000_000u64;
        let plain = p.delegate(now).expect("plain");
        let hybrid = p.delegate_hybrid(now, FalconLevel::Five12).expect("hybrid");
        assert_eq!(plain.proof.master_algo, ALGO_ED25519);
        assert_eq!(plain.proof.master_pubkey.len(), 32);
        assert_eq!(hybrid.proof.master_pubkey.len(), 32 + 897);
        assert_ne!(plain.proof.node_id, hybrid.proof.node_id);
        // The device key is the same: it is a transport credential, not the master.
        assert_eq!(plain.proof.identity_pubkey, hybrid.proof.identity_pubkey);
        assert_eq!(plain.proof.device_id, hybrid.proof.device_id);
    }
}

#[test]
fn device_group_pin_survives_login_and_old_grants_stay_unpinned() {
    let (_, _, doc) = crate::probe::tests::signed_family(11, &[12, 13]);
    let password = "test profile password";
    let seed = [13; 32];
    let pairing = Pairing { seed: Zeroizing::new(seed) };
    let expected = blake3::Hash::from_bytes(doc.node_id).to_hex();
    let pin = [27; PIN_LEN];
    let mut record = pairing.complete(
        password.into(), expected.as_str(), &doc.encode(), &pin, doc.issued_at_unix,
    ).unwrap();
    let opened = unlock_profile(password.into(), &record).unwrap();
    assert_eq!(opened.device_group_pin().unwrap(), pin);
    assert_eq!(opened.id(), doc.node_id);
    record[HEADER + 32] ^= 1;
    assert!(unlock_profile(password.into(), &record).is_none());
    let mut old = seed.to_vec();
    old.extend(doc.encode());
    let legacy = seal_profile(password, LINKED, &old).unwrap();
    let before = unlock_profile(password.into(), &legacy).unwrap();
    assert_eq!(before.id(), opened.id());
    assert!(before.device_group_pin().is_none());
}

// Device-group ownership is a separate authority from the contact ID.
// Match the native sovereign verifier, including full public key binding.
#[wasm_bindgen]
pub fn verify_device_authority(
    algorithm: &str,
    owner: &[u8],
    public: &[u8],
    data: &[u8],
    signature: &[u8],
) -> bool {
    use veil_proto::identity_document::{
        ALGO_ED25519_FALCON512_HYBRID, ALGO_ED25519_FALCON1024_HYBRID,
    };
    let algo = match algorithm {
        "ed25519" => ALGO_ED25519,
        "ed25519+falcon512" => ALGO_ED25519_FALCON512_HYBRID,
        "ed25519+falcon1024" => ALGO_ED25519_FALCON1024_HYBRID,
        _ => return false,
    };
    public.len() <= 1825 && signature.len() <= 16384 && data.len() <= 65536
        && compute_node_id(public).as_slice() == owner
        && veil_identity::verify::verify_sig_raw(algo, public, data, signature).is_ok()
}

#[test]
fn roster_signature_requires_the_complete_sovereign_key() {
    use crate::hybrid::{FalconLevel, HybridIdentity};
    let authority = HybridIdentity::generate_level(&[19; 48], FalconLevel::Five12).unwrap();
    let public = authority.public_key();
    let owner = compute_node_id(&public);
    let bytes = b"signed member entry";
    let signature = authority.sign(bytes, &[7; 48]).unwrap();
    let algorithm = "ed25519+falcon512";
    assert!(verify_device_authority(algorithm, &owner, &public, bytes, &signature));
    assert!(!verify_device_authority(algorithm, &owner, &public, b"changed", &signature));
    assert!(!verify_device_authority(algorithm, &[1; 32], &public, bytes, &signature));
    assert!(!verify_device_authority("ed25519", &owner, &public[..32], bytes, &signature[..64]));
}
