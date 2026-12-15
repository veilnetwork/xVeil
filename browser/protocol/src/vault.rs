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
