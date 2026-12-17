//! Mint admission certificates with the SHIPPED native encoder.
//!
//! The browser's `verify_admission` was checked against certificates minted
//! independently in JS. That shows the two agree with each other, not that either
//! agrees with the native producer. There is no Dart codec for this certificate at
//! all - the producer is `veil_identity::network_cert::encode_cert_blob`, which is
//! compiled out on wasm, so it can only run natively.
//!
//! Run: cargo run --release --example mint_membership_cert
//! Prints one JSON object per case, for the wasm verifier to be checked against.
use base64::Engine;
use ed25519_dalek::{Signer, SigningKey};
use veil_identity::network_cert::{canonical_cert_body, encode_cert_blob};
use veil_types::{MembershipCert, SignatureAlgorithm, MEMBERSHIP_CERT_VERSION};

fn main() {
    let b64 = base64::engine::general_purpose::STANDARD;
    let owner = SigningKey::from_bytes(&[11u8; 32]);
    let owner_pk = owner.verifying_key().to_bytes();
    let network = [1u8; 32];
    let member = [2u8; 32];
    let now: u64 = 1_800_000_000;

    // Every case differs in exactly one respect, so a refusal can only be about that.
    for (name, until, admin) in [
        ("valid", now + 3600, false),
        ("no_expiry", 0, false),
        ("expired", now - 1, false),
        ("admin", now + 3600, true),
    ] {
        let mut cert = MembershipCert {
            version: MEMBERSHIP_CERT_VERSION,
            network_id: network,
            member_node_id: member,
            issued_at_unix: now,
            valid_until_unix: until,
            admin,
            algo: SignatureAlgorithm::Ed25519,
            owner_signature: vec![],
        };
        cert.owner_signature = owner.sign(&canonical_cert_body(&cert)).to_bytes().to_vec();
        let blob = encode_cert_blob(&cert);
        println!(
            "{{\"name\":\"{name}\",\"blob\":\"{}\",\"network\":\"{}\",\"ownerAlgo\":1,\"ownerPubKey\":\"{}\",\"member\":\"{}\",\"now\":{now},\"admin\":{admin}}}",
            b64.encode(&blob),
            blake3::Hash::from_bytes(network).to_hex(),
            b64.encode(owner_pk),
            blake3::Hash::from_bytes(member).to_hex(),
        );
    }
}