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
//!
//! TWO verifiers, not one. `veil_crypto::verify_message` is the native path;
//! `veil_identity::verify::verify_sig_raw` is what a wasm build uses, and it goes
//! through `verify_web_hybrid`, which insists on `sig[66] == 0x30 + logn` and
//! calls `falcon_verify` with FALCON_SIG_COMPRESSED. MEASURED: the padded
//! signature passes BOTH (padded 666 B and compressed 656 B both verify Ok on the
//! web path, header 0x39 at logn 9). A test pins both paths for both levels, so
//! neither can regress unnoticed.
//!
//! The classical half is derived exactly as the shipped identity derivation does
//! it — HKDF-SHA256 over the 32-byte master seed with `MASTER_DERIVATION_INFO`
//! (`veil-crypto/src/identity.rs:56-62`) — so a hybrid identity built from a seed
//! has the SAME Ed25519 half as the plain identity from that seed, and the
//! post-quantum half is added beside it rather than replacing anything.
use ed25519_dalek::{Signer, SigningKey};
use falcon::falcon::{falcon_sign_dyn, falcon_tmpsize_signdyn, FALCON_SIG_PADDED};
use falcon::prelude::*;
use falcon::shake::{
    i_shake256_flip, i_shake256_inject, i_shake256_init, InnerShake256Context,
};
use wasm_bindgen::prelude::*;
use zeroize::Zeroizing;

/// Derive the classical half the way the shipped identity derivation does, so the
/// same seed yields the same Ed25519 key whether or not a PQ half is added.
fn classical_from_master_seed(master_seed: &[u8; 32]) -> [u8; 32] {
    *veil_crypto::identity::derive_master_sk_ed25519(master_seed)
}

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
        Self::assemble(&ed_seed, seed, level)
    }

    /// Build a hybrid identity from a 32-byte MASTER SEED, the same material a
    /// browser profile already seals.
    ///
    /// The Ed25519 half is derived by the shipped derivation, so this identity's
    /// classical key — and therefore anything already pinned to it — is unchanged;
    /// the Falcon half is derived from the master seed under its own domain. That
    /// makes adding post-quantum protection an addition, not a re-keying.
    pub fn from_master_seed(
        master_seed: &[u8],
        level: FalconLevel,
    ) -> Result<HybridIdentity, JsError> {
        let master: [u8; 32] = master_seed
            .try_into()
            .map_err(|_| JsError::new("master seed must be 32 bytes"))?;
        let ed_seed = classical_from_master_seed(&master);
        let fal_seed = Zeroizing::new(blake3::derive_key(level.domain(), &master));
        Self::assemble_with_falcon(&ed_seed, fal_seed.as_slice(), level)
    }

    fn assemble(
        ed_seed: &[u8; 32],
        seed: &[u8],
        level: FalconLevel,
    ) -> Result<HybridIdentity, JsError> {
        let fal_seed = Zeroizing::new(blake3::derive_key(level.domain(), seed));
        Self::assemble_with_falcon(ed_seed, fal_seed.as_slice(), level)
    }

    fn assemble_with_falcon(
        ed_seed: &[u8; 32],
        fal_seed: &[u8],
        level: FalconLevel,
    ) -> Result<HybridIdentity, JsError> {
        let ed = SigningKey::from_bytes(ed_seed);
        let falcon = FnDsaKeyPair::generate_deterministic(fal_seed, level.logn())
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

    /// A hybrid identity built from a profile's master seed keeps the SAME
    /// classical key as the plain identity from that seed. That is what makes
    /// adding post-quantum protection an addition rather than a re-keying: a peer
    /// already pinned to the Ed25519 key is not silently given a new identity.
    #[test]
    fn from_master_seed_keeps_the_classical_key_and_adds_the_pq_half() {
        let b64 = base64::engine::general_purpose::STANDARD;
        let master = [21u8; 32];
        let plain_sk = veil_crypto::identity::derive_master_sk_ed25519(&master);
        let plain_pk = SigningKey::from_bytes(&plain_sk).verifying_key().to_bytes();
        for level in [FalconLevel::Five12, FalconLevel::Ten24] {
            let id = HybridIdentity::from_master_seed(&master, level).unwrap();
            let pk = id.public_key();
            assert_eq!(&pk[..ED_PK], &plain_pk, "classical half must not change");
            assert_eq!(pk.len(), ED_PK + level.pk_len());
            // And the certificate a browser would sign verifies on both paths.
            let node_id = veil_crypto::identity::compute_node_id(&pk);
            let device = SigningKey::from_bytes(&[5u8; 32]);
            let device_pk = device.verifying_key().to_bytes();
            let device_id = veil_crypto::identity::compute_node_id(&device_pk);
            let algo = match level {
                FalconLevel::Five12 => veil_proto::identity_document::ALGO_ED25519_FALCON512_HYBRID,
                FalconLevel::Ten24 => veil_proto::identity_document::ALGO_ED25519_FALCON1024_HYBRID,
            };
            let msg = veil_crypto::identity::certify_message(
                &node_id,
                veil_proto::identity_document::ALGO_ED25519,
                &device_pk,
                &device_id,
                1_700_000_000,
                1_700_003_600,
            );
            let sig = id.sign(&msg, &[3u8; 48]).unwrap();
            veil_identity::verify::verify_sig_raw(algo, &pk, &msg, &sig)
                .expect("web verify of a real certificate");
            veil_crypto::verify_message(
                match level {
                    FalconLevel::Five12 => SignatureAlgorithm::Ed25519Falcon512Hybrid,
                    FalconLevel::Ten24 => SignatureAlgorithm::Ed25519Falcon1024Hybrid,
                },
                &b64.encode(&pk),
                &msg,
                &sig,
            )
            .expect("native verify of a real certificate");
        }
    }

    /// The WEB verifier is a different code path from `veil_crypto::verify_message`:
    /// it checks `sig[66] == 0x30 + logn` and calls `falcon_verify` with
    /// FALCON_SIG_COMPRESSED (`veil-identity/src/verify.rs:1580-1592`). Passing the
    /// native path alone would not prove the browser's own verifier accepts what
    /// the browser produces. MEASURED: padded 666 B and compressed 656 B both
    /// verify Ok there, header 0x39 for logn 9.
    #[test]
    fn the_web_verifier_accepts_it_too() {
        for (level, algo, cap) in [
            (
                FalconLevel::Five12,
                veil_proto::identity_document::ALGO_ED25519_FALCON512_HYBRID,
                MAX_FALCON_SIG_BYTES,
            ),
            (
                FalconLevel::Ten24,
                veil_proto::identity_document::ALGO_ED25519_FALCON1024_HYBRID,
                MAX_FALCON1024_SIG_BYTES,
            ),
        ] {
            let id = HybridIdentity::generate_level(&[13u8; 48], level).unwrap();
            let pk = id.public_key();
            let msg = b"veil web verifier probe";
            let sig = id.sign(msg, &[9u8; 48]).unwrap();
            let fal_len = u16::from_le_bytes([sig[ED_SIG], sig[ED_SIG + 1]]) as usize;
            assert!(fal_len <= cap);
            // The header the web verifier insists on.
            assert_eq!(sig[ED_SIG + 2], 0x30 + level.logn() as u8);
            veil_identity::verify::verify_sig_raw(algo, &pk, msg, &sig)
                .expect("web hybrid verify");
            // And it must still refuse a corrupted Falcon half.
            let mut broken = sig.clone();
            let last = broken.len() - 1;
            broken[last] ^= 0xff;
            assert!(veil_identity::verify::verify_sig_raw(algo, &pk, msg, &broken).is_err());
        }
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
