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
const HEADER: usize = 4 + 16 + 24;
const LEN: usize = HEADER + 32 + 16;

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
    let mut record = vec![0; HEADER];
    record[..4].copy_from_slice(MAGIC);
    getrandom::getrandom(&mut record[4..]).ok()?;
    let sealed = cipher(password.as_bytes(), &record[4..20])?
        .encrypt(
            XNonce::from_slice(&record[20..HEADER]),
            Payload {
                msg: &*seed,
                aad: &record,
            },
        )
        .ok()?;
    record.extend_from_slice(&sealed);
    Some(record)
}

#[wasm_bindgen]
pub struct Profile {
    seed: Zeroizing<[u8; 32]>,
}
#[wasm_bindgen]
impl Profile {
    pub fn id(&self) -> Vec<u8> {
        let sk = SigningKey::from_bytes(&derive_master_sk_ed25519(&self.seed));
        compute_node_id(sk.verifying_key().as_bytes()).to_vec()
    }
}

#[wasm_bindgen]
pub fn unlock_profile(password: String, record: &[u8]) -> Option<Profile> {
    let password = Zeroizing::new(password);
    if record.len() != LEN || !record.starts_with(MAGIC) {
        return None;
    }
    let plain = Zeroizing::new(
        cipher(password.as_bytes(), &record[4..20])?
            .decrypt(
                XNonce::from_slice(&record[20..HEADER]),
                Payload {
                    msg: &record[HEADER..],
                    aad: &record[..HEADER],
                },
            )
            .ok()?,
    );
    let mut seed = Zeroizing::new([0; 32]);
    seed.copy_from_slice(&plain);
    Some(Profile { seed })
}

use ed25519_dalek::Signer;
use veil_crypto::identity::certify_message;
use veil_proto::identity_document::ALGO_ED25519;
use veil_proto::identity_proof::IdentityProof;

// Only the device credential survives an explicit sign-in. Never use the
// root key for transport or give JS a copy of the signing secret.
#[wasm_bindgen]
pub struct Credential {
    direct: std::rc::Rc<crate::delivery::Direct>,
    device: SigningKey,
    proof: IdentityProof,
}

#[wasm_bindgen]
impl Profile {
    pub fn delegate(&self, now: u64) -> Result<Credential, JsError> {
        let master = SigningKey::from_bytes(&derive_master_sk_ed25519(&self.seed));
        let device_seed = Zeroizing::new(blake3::derive_key(
            "xveil/browser/device-ed25519/v1",
            self.seed.as_slice(),
        ));
        let device = SigningKey::from_bytes(&device_seed);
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
        let direct = std::rc::Rc::new(
            crate::delivery::Direct::new(&proof, &device).ok_or_else(|| JsError::new("key"))?,
        );
        Ok(Credential {
            device,
            proof,
            direct,
        })
    }
}
#[wasm_bindgen]
impl Credential {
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
            now,
            self.direct.clone(),
        )
    }
}

impl Credential {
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
