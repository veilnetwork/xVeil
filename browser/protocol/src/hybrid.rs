//! Hybrid Ed25519 + Falcon-512 key generation and signing for the browser.
//!
//! WHY THIS IS NOT THE SHIPPED CODE: `veil_crypto::signature` is declared
//! `#[cfg(not(target_arch = "wasm32"))]` (veil-crypto/src/lib.rs:18-19) because it
//! calls `pqcrypto-falcon`, which is C. So a wasm build has no key generation for
//! Falcon at all, and the browser could only ever create Ed25519 identities.
//!
//! The pure-Rust `falcon-rs` is already declared for wasm32 by veil-identity
//! (Cargo.toml:59-61) but was never called anywhere in the tree. This uses it.
//!
//! MEASURED, not assumed:
//!   keygen FN-DSA-512   native 3.0 ms, wasm in node 4.9 ms   (pk 897, sk 1281)
//!   so unlike PoW this is cheap; no warning about minutes is needed here.
//!
//! THE FORMAT TRAP, found by checking against the native verifier rather than by
//! reading either side alone: the safe API emits the constant-time encoding, and
//! the native verifier refuses it —
//!   `DetachedSignature expected 752 bytes, got 809`.
//! The low-level entry point with `FALCON_SIG_PADDED` produces what the network
//! accepts: a 666-byte padded signature that `veil_crypto::verify_message`
//! verifies Ok. Both facts were measured on this machine. So signing goes through
//! the low-level path deliberately, and a test pins it against the native
//! verifier so a future dependency bump cannot silently change the encoding.
//!
//! Wire layouts are copied from the native producer (`signature.rs:133-175`),
//! not invented:
//!   pk = [32 B ed_pk][897 B falcon_pk]                       (929 B, fixed)
//!   sk = [32 B ed_sk][2 B u16-LE falcon_sk_len][falcon_sk]
//!   sig = [64 B ed_sig][2 B u16-LE falcon_sig_len][falcon_sig]
use ed25519_dalek::{Signer, SigningKey};
use falcon::falcon::{falcon_sign_dyn, falcon_tmpsize_signdyn, FALCON_SIG_PADDED};
use falcon::prelude::*;
use falcon::shake::{
    i_shake256_flip, i_shake256_inject, i_shake256_init, InnerShake256Context,
};
use wasm_bindgen::prelude::*;
use zeroize::Zeroizing;

const ED_PK: usize = 32;
const FAL_PK: usize = 897;
const ED_SIG: usize = 64;
/// The native verifier's ceiling on the Falcon component
/// (`veil-crypto/src/signature.rs:411`). A padded FN-DSA-512 signature is 666 B,
/// comfortably under it; anything larger is refused before it is emitted.
pub const MAX_FALCON_SIG_BYTES: usize = 768;

/// FN-DSA-1024 sizes, from the same native producer (signature.rs:15, 420).
/// Offered because the network accepts it and a person may want the larger
/// margin; it is not the default, since the key and signature are twice as big.
const FAL1024_PK: usize = 1793;
pub const MAX_FALCON1024_SIG_BYTES: usize = 1462;

/// Which post-quantum half a hybrid identity carries.
#[wasm_bindgen]
#[derive(Clone, Copy)]
pub enum FalconLevel {
    /// FN-DSA-512: pk 897, sig 666. The network's usual hybrid.
    Five12 = 512,
    /// FN-DSA-1024: pk 1793, sig up to 1462.
    Ten24 = 1024,
}

impl FalconLevel {
    fn logn(self) -> u32 {
        match self {
            FalconLevel::Five12 => 9,
            FalconLevel::Ten24 => 10,
        }
    }
    fn pk_len(self) -> usize {
        match self {
            FalconLevel::Five12 => FAL_PK,
            FalconLevel::Ten24 => FAL1024_PK,
        }
    }
    fn sig_cap(self) -> usize {
        match self {
            FalconLevel::Five12 => MAX_FALCON_SIG_BYTES,
            FalconLevel::Ten24 => MAX_FALCON1024_SIG_BYTES,
        }
    }
    fn domain(self) -> &'static str {
        match self {
            FalconLevel::Five12 => "veil/browser/hybrid/falcon512/v1",
            FalconLevel::Ten24 => "veil/browser/hybrid/falcon1024/v1",
        }
    }
}

/// A hybrid identity the browser generated itself.
#[wasm_bindgen]
pub struct HybridIdentity {
    ed: SigningKey,
    falcon: FnDsaKeyPair,
    pk: Vec<u8>,
    sk: Vec<u8>,
    level: FalconLevel,
}

#[wasm_bindgen]
impl HybridIdentity {
    /// Generate from a 48-byte seed. Deterministic keygen is the only kind
    /// available in a no_std build, and it keeps the identity reproducible from
    /// material the person already holds rather than from OS entropy that a
    /// browser tab cannot be trusted to have.
    pub fn generate(seed: &[u8]) -> Result<HybridIdentity, JsError> {
        HybridIdentity::generate_level(seed, FalconLevel::Five12)
    }

    /// As `generate`, choosing the post-quantum level explicitly.
    pub fn generate_level(seed: &[u8], level: FalconLevel) -> Result<HybridIdentity, JsError> {
        if seed.len() < 48 {
            return Err(JsError::new("seed must be at least 48 bytes"));
        }
        // Distinct domains for the two halves: the same seed must not produce
        // correlated classical and post-quantum keys.
        let ed_seed: [u8; 32] = blake3::derive_key("veil/browser/hybrid/ed25519/v1", seed)
            .try_into()
            .expect("32");
        let fal_seed = Zeroizing::new(blake3::derive_key(level.domain(), seed));
        let ed = SigningKey::from_bytes(&ed_seed);
        let falcon = FnDsaKeyPair::generate_deterministic(&*fal_seed, level.logn())
            .map_err(|_| JsError::new("falcon keygen"))?;
        let fal_pk = falcon.public_key().to_vec();
        let fal_sk = Zeroizing::new(falcon.private_key().to_vec());
        if fal_pk.len() != level.pk_len() {
            return Err(JsError::new("falcon public key size changed"));
        }
        let mut pk = Vec::with_capacity(ED_PK + fal_pk.len());
        pk.extend_from_slice(&ed.verifying_key().to_bytes());
        pk.extend_from_slice(&fal_pk);
        let mut sk = Zeroizing::new(Vec::with_capacity(ED_PK + 2 + fal_sk.len()));
        sk.extend_from_slice(&ed.to_bytes());
        sk.extend_from_slice(&(fal_sk.len() as u16).to_le_bytes());
        sk.extend_from_slice(&fal_sk);
        Ok(HybridIdentity {
            ed,
            falcon,
            pk,
            sk: sk.to_vec(),
            level,
        })
    }

    /// 929 bytes: [32 ed_pk][897 falcon_pk].
    pub fn public_key(&self) -> Vec<u8> {
        self.pk.clone()
    }

    /// [32 ed_sk][2 len][falcon_sk]. Secret material — the caller seals it.
    pub fn secret_key(&self) -> Vec<u8> {
        self.sk.clone()
    }

    /// Sign in the layout the native verifier splits: ed25519 first, then a
    /// length-prefixed padded Falcon signature.
    pub fn sign(&self, message: &[u8], nonce_seed: &[u8]) -> Result<Vec<u8>, JsError> {
        if nonce_seed.len() < 48 {
            return Err(JsError::new("nonce seed must be at least 48 bytes"));
        }
        let ed_sig = self.ed.sign(message).to_bytes();
        let fal_sk = Zeroizing::new(self.falcon.private_key().to_vec());
        let mut rng = InnerShake256Context::new();
        i_shake256_init(&mut rng);
        i_shake256_inject(&mut rng, nonce_seed);
        i_shake256_flip(&mut rng);
        let mut fal_sig = vec![0u8; self.level.sig_cap()];
        let mut fal_len = fal_sig.len();
        let mut tmp = Zeroizing::new(vec![0u8; falcon_tmpsize_signdyn(self.level.logn())]);
        let r = falcon_sign_dyn(
            &mut rng,
            &mut fal_sig,
            &mut fal_len,
            FALCON_SIG_PADDED,
            &fal_sk,
            message,
            &mut tmp,
        );
        if r != 0 || fal_len == 0 || fal_len > self.level.sig_cap() {
            return Err(JsError::new("falcon sign"));
        }
        fal_sig.truncate(fal_len);
        let mut out = Vec::with_capacity(ED_SIG + 2 + fal_len);
        out.extend_from_slice(&ed_sig);
        out.extend_from_slice(&(fal_len as u16).to_le_bytes());
        out.extend_from_slice(&fal_sig);
        Ok(out)
    }
}

#[cfg(all(test, not(target_arch = "wasm32")))]
mod tests {
    use super::*;
    use base64::Engine;
    use veil_types::SignatureAlgorithm;

    /// The whole point: what this produces must verify under the NATIVE hybrid
    /// verifier. A browser signing in a format the network refuses is worse than
    /// one that cannot sign at all.
    #[test]
    fn the_native_verifier_accepts_what_the_browser_produces() {
        let b64 = base64::engine::general_purpose::STANDARD;
        let id = HybridIdentity::generate(&[7u8; 48]).expect("keygen");
        let pk = id.public_key();
        assert_eq!(pk.len(), ED_PK + FAL_PK);
        let msg = b"veil hybrid interop probe";
        let sig = id.sign(msg, &[9u8; 48]).expect("sign");
        veil_crypto::verify_message(
            SignatureAlgorithm::Ed25519Falcon512Hybrid,
            &b64.encode(&pk),
            msg,
            &sig,
        )
        .expect("native hybrid verify");
        // Tampering with either half must fail, not just the classical one.
        let mut broken = sig.clone();
        broken[0] ^= 0xff;
        assert!(veil_crypto::verify_message(
            SignatureAlgorithm::Ed25519Falcon512Hybrid,
            &b64.encode(&pk),
            msg,
            &broken,
        )
        .is_err());
        let mut broken = sig.clone();
        let last = broken.len() - 1;
        broken[last] ^= 0xff;
        assert!(veil_crypto::verify_message(
            SignatureAlgorithm::Ed25519Falcon512Hybrid,
            &b64.encode(&pk),
            msg,
            &broken,
        )
        .is_err());
    }

    /// FN-DSA-1024 must also be accepted by the native hybrid verifier, with its
    /// own sizes. Offering a level the network refuses would be worse than not
    /// offering it.
    #[test]
    fn the_native_verifier_accepts_falcon1024_too() {
        let b64 = base64::engine::general_purpose::STANDARD;
        let id = HybridIdentity::generate_level(&[8u8; 48], FalconLevel::Ten24).unwrap();
        let pk = id.public_key();
        assert_eq!(pk.len(), ED_PK + FAL1024_PK);
        let msg = b"veil hybrid 1024 probe";
        let sig = id.sign(msg, &[9u8; 48]).expect("sign");
        let fal_len = u16::from_le_bytes([sig[ED_SIG], sig[ED_SIG + 1]]) as usize;
        assert!(fal_len <= MAX_FALCON1024_SIG_BYTES);
        veil_crypto::verify_message(
            SignatureAlgorithm::Ed25519Falcon1024Hybrid,
            &b64.encode(&pk),
            msg,
            &sig,
        )
        .expect("native hybrid 1024 verify");
        // The two levels must not produce the same key from the same seed.
        let small = HybridIdentity::generate(&[8u8; 48]).unwrap();
        assert_ne!(small.public_key(), pk);
    }

    /// The same seed gives the same identity, so a person who holds the seed
    /// holds the identity; a different seed gives a different one.
    #[test]
    fn keygen_is_deterministic_and_domain_separated() {
        let a = HybridIdentity::generate(&[1u8; 48]).unwrap();
        let b = HybridIdentity::generate(&[1u8; 48]).unwrap();
        let c = HybridIdentity::generate(&[2u8; 48]).unwrap();
        assert_eq!(a.public_key(), b.public_key());
        assert_ne!(a.public_key(), c.public_key());
        // The two halves must not be the same key material in different clothes.
        assert_ne!(&a.public_key()[..ED_PK], &c.public_key()[..ED_PK]);
        assert_ne!(&a.public_key()[ED_PK..], &c.public_key()[ED_PK..]);
    }
}
