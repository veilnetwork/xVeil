//! Private-network admission certificates, verified in the browser.
//!
//! The browser refused any HELLO carrying a membership certificate, so a private
//! network was unreachable from a browser at all — not "unverified", simply
//! refused.
//!
//! WHY THIS IS NOT THE SHIPPED VERIFIER: `veil_identity::network_cert` is declared
//! `#[cfg(not(target_arch = "wasm32"))]` (lib.rs:59-60) because it verifies through
//! `veil_crypto::verify_message`, whose Falcon arms are C. So it does not exist in a
//! wasm build. The canonical body layout and every rule below are that module's
//! (`network_cert.rs:56-148`), reproduced rather than reinvented, and the signature
//! check goes through `veil_identity::verify::verify_sig_raw`, which DOES exist on
//! wasm and dispatches hybrids to `verify_web_hybrid`.
//!
//! WHAT THAT MEANS FOR ALGORITHMS, stated rather than hidden: on wasm an owner key
//! may be Ed25519 or an Ed25519+Falcon hybrid. A PURE Falcon owner key cannot be
//! checked here — `verify_sig_raw`'s pure-Falcon arm is also compiled out — so it is
//! refused instead of being waved through. A private network with a pure-Falcon
//! owner needs the native client.
//!
//! The authority is the NETWORK OWNER's key, configured out of band. A certificate
//! is not self-authorising: it says "the owner of this network admits this node".
//! The owner key and network id come from the person's configuration, never from
//! the peer being checked.
//!
//! `valid_until_unix == 0` means no expiry, by the owner's explicit choice; it is not
//! a missing field. Revocation then rests on ban records or on rotating the owner
//! key, which is the native design and is not weakened here.
use veil_proto::identity_document::{
    ALGO_ED25519, ALGO_ED25519_FALCON1024_HYBRID, ALGO_ED25519_FALCON512_HYBRID,
};
use veil_types::{MembershipCert, SignatureAlgorithm, MEMBERSHIP_CERT_VERSION};
use wasm_bindgen::prelude::*;

/// Canonical body: version 1 + network 32 + member 32 + issued 8 + until 8 +
/// admin 1 + algo 1 = 83, then a big-endian u16 signature length.
const BODY_LEN: usize = 83;
const PREFIX_LEN: usize = BODY_LEN + 2;
/// The largest owner signature admitted: a padded Falcon-1024 hybrid is 66+1462.
const MAX_SIG: usize = 66 + 1462;

/// Why a certificate was refused. Named so a caller can say something true rather
/// than one opaque "invalid".
#[wasm_bindgen]
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Admission {
    Admitted,
    Malformed,
    WrongNetwork,
    WrongMember,
    OutOfDate,
    BadSignature,
    /// The owner algorithm cannot be verified in a browser (pure Falcon).
    UnsupportedOwnerAlgo,
}

/// Certificate wire discriminant (`network_cert.rs:238-245`) to the
/// identity-document algorithm numbering `verify_sig_raw` dispatches on. These are
/// two different number spaces: Ed25519 is 1 on the cert wire and 0 in a document.
fn cert_algo_to_doc(b: u8) -> Option<(SignatureAlgorithm, u8)> {
    match b {
        1 => Some((SignatureAlgorithm::Ed25519, ALGO_ED25519)),
        3 => Some((
            SignatureAlgorithm::Ed25519Falcon512Hybrid,
            ALGO_ED25519_FALCON512_HYBRID,
        )),
        4 => Some((
            SignatureAlgorithm::Ed25519Falcon1024Hybrid,
            ALGO_ED25519_FALCON1024_HYBRID,
        )),
        // 2 is pure Falcon-512: no wasm verifier for it.
        _ => None,
    }
}

/// Decode the fixed-size record. Trailing bytes are refused: the shipped decoder
/// checks `blob.len() < 85 + sig_len`, not equality, and a certificate has no
/// trailing section.
fn decode(blob: &[u8]) -> Option<MembershipCert> {
    if blob.len() < PREFIX_LEN {
        return None;
    }
    let sig_len = u16::from_be_bytes([blob[BODY_LEN], blob[BODY_LEN + 1]]) as usize;
    if sig_len == 0 || sig_len > MAX_SIG || blob.len() != PREFIX_LEN + sig_len {
        return None;
    }
    let (algo, _) = cert_algo_to_doc(blob[82])?;
    Some(MembershipCert {
        version: blob[0],
        network_id: blob[1..33].try_into().ok()?,
        member_node_id: blob[33..65].try_into().ok()?,
        issued_at_unix: u64::from_be_bytes(blob[65..73].try_into().ok()?),
        valid_until_unix: u64::from_be_bytes(blob[73..81].try_into().ok()?),
        admin: blob[81] != 0,
        algo,
        owner_signature: blob[PREFIX_LEN..].to_vec(),
    })
}

/// The exact bytes the owner signs (`network_cert.rs:131-142`).
fn canonical_body(c: &MembershipCert) -> Vec<u8> {
    let disc = match c.algo {
        SignatureAlgorithm::Ed25519 => 1u8,
        SignatureAlgorithm::Ed25519Falcon512Hybrid => 3,
        SignatureAlgorithm::Ed25519Falcon1024Hybrid => 4,
        _ => 2,
    };
    let mut out = Vec::with_capacity(BODY_LEN);
    out.push(c.version);
    out.extend_from_slice(&c.network_id);
    out.extend_from_slice(&c.member_node_id);
    out.extend_from_slice(&c.issued_at_unix.to_be_bytes());
    out.extend_from_slice(&c.valid_until_unix.to_be_bytes());
    out.push(u8::from(c.admin));
    out.push(disc);
    out
}

/// Verify a HELLO membership blob against the CONFIGURED owner key and network.
///
/// `owner_pubkey` and `network_id` are local configuration; `member_node_id` is the
/// peer this handshake is with. Passing the peer's own claims as the authority would
/// make the check meaningless, so they are separate arguments.
#[wasm_bindgen]
pub fn verify_admission(
    blob: &[u8],
    network_id: &[u8],
    owner_algo: u8,
    owner_pubkey: &[u8],
    member_node_id: &[u8],
    now_unix: u64,
) -> Admission {
    let Ok(network) = <[u8; 32]>::try_from(network_id) else {
        return Admission::Malformed;
    };
    let Ok(member) = <[u8; 32]>::try_from(member_node_id) else {
        return Admission::Malformed;
    };
    // An owner algorithm this browser cannot verify is refused, not assumed good.
    if cert_algo_to_doc(owner_algo).is_none() {
        return Admission::UnsupportedOwnerAlgo;
    }
    let Some(cert) = decode(blob) else {
        return Admission::Malformed;
    };
    if cert.version != MEMBERSHIP_CERT_VERSION {
        return Admission::Malformed;
    }
    if cert.network_id != network {
        return Admission::WrongNetwork;
    }
    // The check the shipped verifier does NOT make: the certificate must name THIS
    // peer, not merely some member of the same network.
    if cert.member_node_id != member {
        return Admission::WrongMember;
    }
    // Same lower-bound skew the native side applies, so a member whose clock lags
    // the owner slightly does not reject a freshly issued certificate.
    let skew = veil_identity::verify::TIME_VALIDITY_SKEW_SECS;
    if cert.issued_at_unix > now_unix.saturating_add(skew) {
        return Admission::OutOfDate;
    }
    if cert.valid_until_unix != 0 && cert.valid_until_unix <= now_unix {
        return Admission::OutOfDate;
    }
    if cert.algo != cert_algo_to_doc(owner_algo).expect("checked").0 {
        return Admission::BadSignature;
    }
    let (_, doc_algo) = cert_algo_to_doc(owner_algo).expect("checked");
    match veil_identity::verify::verify_sig_raw(
        doc_algo,
        owner_pubkey,
        &canonical_body(&cert),
        &cert.owner_signature,
    ) {
        Ok(()) => Admission::Admitted,
        Err(_) => Admission::BadSignature,
    }
}

/// Whether a certificate carries the admin flag. Kept separate from admission:
/// being admitted is not being an admin, and this reads a CLAIM — only a blob that
/// `verify_admission` admitted may be believed about it.
#[wasm_bindgen]
pub fn admission_is_admin(blob: &[u8]) -> bool {
    decode(blob).is_some_and(|c| c.admin)
}

#[cfg(all(test, not(target_arch = "wasm32")))]
mod tests {
    use super::*;
    use ed25519_dalek::{Signer, SigningKey};

    const NOW: u64 = 1_800_000_000;
    const ED25519: u8 = 1;

    /// Mint a certificate with the SHIPPED encoder, so a test cannot pass by
    /// agreeing with a private encoding of its own.
    fn mint(
        owner: &SigningKey,
        network: [u8; 32],
        member: [u8; 32],
        until: u64,
        admin: bool,
    ) -> Vec<u8> {
        let mut cert = MembershipCert {
            version: MEMBERSHIP_CERT_VERSION,
            network_id: network,
            member_node_id: member,
            issued_at_unix: NOW,
            valid_until_unix: until,
            admin,
            algo: SignatureAlgorithm::Ed25519,
            owner_signature: vec![],
        };
        cert.owner_signature = owner
            .sign(&veil_identity::network_cert::canonical_cert_body(&cert))
            .to_bytes()
            .to_vec();
        veil_identity::network_cert::encode_cert_blob(&cert)
    }

    #[test]
    fn an_owner_signed_certificate_admits_its_member() {
        let owner = SigningKey::from_bytes(&[7u8; 32]);
        let pk = owner.verifying_key().to_bytes();
        let net = [1u8; 32];
        let member = [2u8; 32];
        for until in [NOW + 3600, 0] {
            let blob = mint(&owner, net, member, until, false);
            assert_eq!(
                verify_admission(&blob, &net, ED25519, &pk, &member, NOW),
                Admission::Admitted
            );
        }
    }

    /// The authority is the CONFIGURED owner, and the certificate must name THIS
    /// peer. The member check is the one the shipped verifier does not make.
    #[test]
    fn a_foreign_owner_network_or_member_is_refused() {
        let owner = SigningKey::from_bytes(&[7u8; 32]);
        let pk = owner.verifying_key().to_bytes();
        let net = [1u8; 32];
        let member = [2u8; 32];
        let blob = mint(&owner, net, member, NOW + 3600, false);
        let other = SigningKey::from_bytes(&[8u8; 32]);
        assert_eq!(
            verify_admission(
                &blob,
                &net,
                ED25519,
                &other.verifying_key().to_bytes(),
                &member,
                NOW
            ),
            Admission::BadSignature
        );
        assert_eq!(
            verify_admission(&blob, &[9u8; 32], ED25519, &pk, &member, NOW),
            Admission::WrongNetwork
        );
        assert_eq!(
            verify_admission(&blob, &net, ED25519, &pk, &[9u8; 32], NOW),
            Admission::WrongMember
        );
    }

    #[test]
    fn an_expired_certificate_is_refused() {
        let owner = SigningKey::from_bytes(&[7u8; 32]);
        let pk = owner.verifying_key().to_bytes();
        let net = [1u8; 32];
        let member = [2u8; 32];
        let blob = mint(&owner, net, member, NOW - 1, false);
        assert_eq!(
            verify_admission(&blob, &net, ED25519, &pk, &member, NOW),
            Admission::OutOfDate
        );
    }

    /// A member must not promote itself: the admin flag is inside the signed body.
    #[test]
    fn self_promotion_to_admin_is_refused() {
        let owner = SigningKey::from_bytes(&[7u8; 32]);
        let pk = owner.verifying_key().to_bytes();
        let net = [1u8; 32];
        let member = [2u8; 32];
        let mut blob = mint(&owner, net, member, NOW + 3600, false);
        assert!(!admission_is_admin(&blob));
        blob[81] ^= 1;
        assert_eq!(
            verify_admission(&blob, &net, ED25519, &pk, &member, NOW),
            Admission::BadSignature
        );
        let real = mint(&owner, net, member, NOW + 3600, true);
        assert_eq!(
            verify_admission(&real, &net, ED25519, &pk, &member, NOW),
            Admission::Admitted
        );
        assert!(admission_is_admin(&real));
    }

    #[test]
    fn malformed_blobs_and_unsupported_owners_are_refused() {
        let owner = SigningKey::from_bytes(&[7u8; 32]);
        let pk = owner.verifying_key().to_bytes();
        let net = [1u8; 32];
        let member = [2u8; 32];
        let blob = mint(&owner, net, member, NOW + 3600, false);
        assert_eq!(
            verify_admission(&blob[..40], &net, ED25519, &pk, &member, NOW),
            Admission::Malformed
        );
        let mut stretched = blob.clone();
        stretched.extend_from_slice(&[0u8; 4]);
        assert_eq!(
            verify_admission(&stretched, &net, ED25519, &pk, &member, NOW),
            Admission::Malformed
        );
        // Pure Falcon-512 owner (wire 2) has no wasm verifier: refused explicitly.
        assert_eq!(
            verify_admission(&blob, &net, 2, &pk, &member, NOW),
            Admission::UnsupportedOwnerAlgo
        );
        assert_eq!(
            verify_admission(&blob, &net, 0, &pk, &member, NOW),
            Admission::UnsupportedOwnerAlgo
        );
    }

    /// The canonical body this builds must be byte-identical to the shipped one,
    /// or a genuinely signed certificate would fail here.
    #[test]
    fn the_canonical_body_matches_the_shipped_encoding() {
        let owner = SigningKey::from_bytes(&[7u8; 32]);
        let net = [1u8; 32];
        let member = [2u8; 32];
        let blob = mint(&owner, net, member, NOW + 3600, true);
        let ours = decode(&blob).expect("decode");
        let theirs = veil_identity::network_cert::decode_cert_blob(&blob).expect("theirs");
        assert_eq!(canonical_body(&ours), veil_identity::network_cert::canonical_cert_body(&theirs));
        assert_eq!(ours.network_id, theirs.network_id);
        assert_eq!(ours.member_node_id, theirs.member_node_id);
        assert_eq!(ours.issued_at_unix, theirs.issued_at_unix);
        assert_eq!(ours.valid_until_unix, theirs.valid_until_unix);
        assert_eq!(ours.admin, theirs.admin);
        assert_eq!(ours.owner_signature, theirs.owner_signature);
    }
}
