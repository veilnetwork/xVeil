//! Print the node id (BLAKE3 of the ed25519 PUBLIC key) for a fixed test seed.
//!
//! The content-request fixtures need a requester that really is BLAKE3(pk), because
//! `content_request` refuses a requester that does not match its key. An earlier
//! version hashed the SEED bytes, which matched only while the key was treated as
//! opaque 32 bytes for a byte comparison; with a real signature it does not match.
//!
//! Run: cargo run --release --example node_id_hex
use ed25519_dalek::SigningKey;

fn main() {
    let sk = SigningKey::from_bytes(&[7u8; 32]);
    let pk = sk.verifying_key().to_bytes();
    println!("{}", blake3::hash(&pk).to_hex());
}