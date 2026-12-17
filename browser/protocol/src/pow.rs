//! Identity proof-of-work for the browser, in bounded chunks.
//!
//! WHERE THE WORK BELONGS, checked rather than assumed: the native PoW is bound
//! to the operator's *verified key material* (`veil-cfg/src/identity_ops.rs:237`
//! `search_for_verified_key_material`), and `create_identity` accepts a
//! `pow_difficulty` it never mines with. The browser's local profile is a sealed
//! 32-byte seed (`vault.rs:26-34`) whose master key is derived from it — it is not
//! an identity document and carries no nonce field (`IdentityProof` has none).
//! So this module prices and performs the search over that derived master key;
//! it does not pretend to mint a document the wire would accept.
//!
//! WHY IT IS NOT THE SHIPPED MINER: `veil_crypto::pow` is declared
//! `#[cfg(not(target_arch = "wasm32"))]` (veil-crypto/src/lib.rs:14-15), so it does
//! not exist in a wasm build, and `search_nonce` drives `std::thread::spawn`
//! (search.rs:109), which wasm32-unknown-unknown does not have.
//!
//! So candidates are scored with the same arithmetic the shipped scorer uses
//! (`pow_score_raw_into`, score.rs:122-151): message = pk‖nonce, an ed25519
//! signature over that message, hash = blake3(pk‖nonce‖signature), score =
//! leading zero bits. `agrees_with_the_shipped_scorer` below pins that against
//! the real module on a native build, so the two cannot drift apart silently.
//!
//! MEASURED, not estimated (1e6 candidates, identical scorer, same machine):
//!   native, one thread   128 970 candidates/s
//!   wasm in real Chrome   64 798 candidates/s
//! At the production target of 24 bits that is 2^24 expected attempts, so a mean
//! of ~259 s and a p99 near 1192 s in ONE thread. The caller must warn about that
//! before starting and must call `step` in small chunks so the page keeps
//! painting; a single long call would freeze the tab for minutes.
use ed25519_dalek::{Signer, SigningKey};
use wasm_bindgen::prelude::*;
use zeroize::Zeroizing;

/// The production target, as the shipped policy sets it
/// (`veil-crypto/src/pow/score.rs:28`). Lowering it is a network policy decision,
/// not something a client may choose for itself.
pub const TARGET_ZERO_BITS: u32 = 24;

/// Exposed so the page states the real target instead of its own copy of it.
#[wasm_bindgen]
pub fn pow_target() -> u32 {
    TARGET_ZERO_BITS
}

fn leading_zero_bits(bytes: &[u8]) -> u32 {
    let mut n = 0u32;
    for b in bytes {
        if *b == 0 {
            n += 8;
        } else {
            n += b.leading_zeros();
            break;
        }
    }
    n
}

/// Score one candidate exactly as the shipped scorer does.
pub fn score(
    pk: &[u8; 32],
    signing: &SigningKey,
    nonce: &[u8; 4],
    message: &mut Vec<u8>,
    hash_input: &mut Vec<u8>,
) -> u32 {
    message.clear();
    message.extend_from_slice(pk);
    message.extend_from_slice(nonce);
    let sig = signing.sign(message).to_bytes();
    hash_input.clear();
    hash_input.extend_from_slice(pk);
    hash_input.extend_from_slice(nonce);
    hash_input.extend_from_slice(&sig);
    leading_zero_bits(blake3::hash(hash_input).as_bytes())
}

/// A single-threaded search the page drives in chunks.
#[wasm_bindgen]
pub struct Miner {
    signing: SigningKey,
    pk: [u8; 32],
    next: u32,
    tried: u32,
    best_bits: u32,
    best_nonce: u32,
    target: u32,
    message: Vec<u8>,
    hash_input: Vec<u8>,
}

#[wasm_bindgen]
impl Miner {
    /// Mine for the master key derived from `seed` — the same key
    /// `create_profile` seals, so the nonce belongs to the identity being made.
    pub fn for_seed(seed: &[u8], target: u32) -> Result<Miner, JsError> {
        let seed: [u8; 32] = seed
            .try_into()
            .map_err(|_| JsError::new("seed must be 32 bytes"))?;
        let sk = Zeroizing::new(veil_crypto::identity::derive_master_sk_ed25519(&seed));
        let signing = SigningKey::from_bytes(&sk);
        let pk = signing.verifying_key().to_bytes();
        Ok(Miner {
            signing,
            pk,
            next: 0,
            tried: 0,
            best_bits: 0,
            best_nonce: 0,
            target,
            message: Vec::with_capacity(36),
            hash_input: Vec::with_capacity(100),
        })
    }

    /// Try at most `attempts` candidates and return. Bounded on purpose: the
    /// caller yields to the event loop between calls so the tab stays usable
    /// and the person can cancel.
    pub fn step(&mut self, attempts: u32) -> u32 {
        for _ in 0..attempts {
            if self.best_bits >= self.target {
                break;
            }
            let candidate = self.next;
            self.next = self.next.wrapping_add(1);
            self.tried = self.tried.wrapping_add(1);
            let nonce = candidate.to_be_bytes();
            let bits = score(
                &self.pk,
                &self.signing,
                &nonce,
                &mut self.message,
                &mut self.hash_input,
            );
            if bits > self.best_bits {
                self.best_bits = bits;
                self.best_nonce = candidate;
            }
        }
        self.best_bits
    }

    pub fn found(&self) -> bool {
        self.best_bits >= self.target
    }
    /// The production target this miner was asked for, so the caller can show
    /// the same number the policy sets rather than its own guess.
    pub fn target(&self) -> u32 {
        self.target
    }
    pub fn tried(&self) -> u32 {
        self.tried
    }
    pub fn best_bits(&self) -> u32 {
        self.best_bits
    }
    /// The winning nonce, big-endian, as the wire carries it.
    pub fn nonce(&self) -> Vec<u8> {
        self.best_nonce.to_be_bytes().to_vec()
    }
    pub fn public_key(&self) -> Vec<u8> {
        self.pk.to_vec()
    }
}

#[cfg(all(test, not(target_arch = "wasm32")))]
mod tests {
    use super::*;
    use veil_crypto::pow::score::{
        pow_score_raw_into, u32_to_nonce, CachedSigningKey, PowScratch,
    };
    use veil_types::SignatureAlgorithm;

    /// The browser scorer must be the shipped scorer, candidate for candidate.
    /// Without this the browser could mine a nonce the network refuses.
    #[test]
    fn agrees_with_the_shipped_scorer() {
        let seed = [7u8; 32];
        let sk = veil_crypto::identity::derive_master_sk_ed25519(&seed);
        let signing = SigningKey::from_bytes(&sk);
        let pk = signing.verifying_key().to_bytes();
        let cached =
            CachedSigningKey::from_private_key(SignatureAlgorithm::Ed25519, &*sk).unwrap();
        let mut scratch = PowScratch::default();
        let mut message = Vec::new();
        let mut hash_input = Vec::new();
        for candidate in [0u32, 1, 2, 255, 256, 65535, 65536, u32::MAX - 1, u32::MAX] {
            let nonce = candidate.to_be_bytes();
            let ours = score(&pk, &signing, &nonce, &mut message, &mut hash_input);
            let theirs = pow_score_raw_into(
                &pk,
                &cached,
                &u32_to_nonce(candidate),
                &mut scratch,
            )
            .unwrap()
            .zero_bits;
            assert_eq!(ours, theirs, "candidate {candidate}");
        }
    }

    /// A chunked search reaches the same answer as one long run, and stops when
    /// the target is met rather than burning the rest of the budget.
    #[test]
    fn chunking_does_not_change_the_answer() {
        let seed = [3u8; 32];
        let mut whole = Miner::for_seed(&seed, 12).unwrap();
        whole.step(400_000);
        let mut chunks = Miner::for_seed(&seed, 12).unwrap();
        while !chunks.found() && chunks.tried() < 400_000 {
            chunks.step(5_000);
        }
        assert_eq!(chunks.best_bits(), whole.best_bits());
        assert_eq!(chunks.nonce(), whole.nonce());
        assert!(chunks.found());
        // It stopped at the target instead of spending the whole budget.
        assert!(chunks.tried() <= whole.tried());
    }
}
