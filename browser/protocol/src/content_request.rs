//! Asking a Space member for the bytes behind a reference attachment.
//!
//! The protocol already exists on the native side; nothing here invents one.
//! `GroupContentRequest` (`lib/domain/group_content.dart:118-130`) is signed over a
//! fixed field order, and `requestGroupContent`
//! (`group_service.dart:19084-19126`) sends it to a holder. A protected-channel
//! scope is carried by `chid`/`cep`, and both are signed together — the native
//! constructor asserts the scope is complete, so a request with only one of them is
//! refused rather than sent.
//!
//! What this does NOT do: fetch or decrypt the payload. It builds the request a
//! browser would send. The holder's answer, the voucher check and the piece transfer
//! are the native side's, and a browser cannot claim to have fetched bytes it has
//! not received.
use wasm_bindgen::prelude::*;

/// The bytes the requester signs, in the native field order. Kept here rather than
/// assembled in JS so the order cannot drift from the verifier.
pub(crate) fn canonical(
    gid: &str,
    cid: &str,
    requester: &str,
    nonce: &str,
    ts_ms: u64,
    channel_id: Option<&str>,
    channel_epoch: Option<u64>,
) -> String {
    let mut out = format!(
        "{{\"gid\":\"{gid}\",\"cid\":\"{cid}\",\"req\":\"{requester}\",\"n\":\"{nonce}\",\"ts\":{ts_ms}"
    );
    if let (Some(chid), Some(cep)) = (channel_id, channel_epoch) {
        out.push_str(&format!(",\"chid\":\"{chid}\",\"cep\":{cep}"));
    }
    out.push('}');
    out
}

fn is_hex(s: &str, len: usize) -> bool {
    s.len() == len && s.bytes().all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

/// Build a signed content request for a Space, optionally scoped to a channel.
///
/// Split from the wasm wrapper so the refusals can be tested natively: constructing
/// a `JsError` on a non-wasm target panics inside wasm-bindgen, which would make the
/// refusal paths untestable rather than merely awkward.
fn build(
    gid: &str,
    cid: &str,
    requester: &str,
    nonce: &str,
    ts_ms: u64,
    channel_id: Option<&str>,
    channel_epoch: Option<u64>,
    pub_key: &[u8],
) -> Result<String, &'static str> {
    if !is_hex(gid, 64) || !is_hex(requester, 64) || !is_hex(cid, 64) {
        return Err("ids must be 64 lowercase hex");
    }
    if !is_hex(nonce, 24) {
        return Err("nonce must be 24 lowercase hex");
    }
    if channel_id.is_some() != channel_epoch.is_some() {
        return Err("channel scope must be complete");
    }
    if let Some(cep) = channel_epoch {
        if cep == 0 {
            return Err("channel epoch must be positive");
        }
    }
    if let Some(chid) = channel_id {
        if !is_hex(chid, 64) {
            return Err("channel id must be 64 lowercase hex");
        }
    }
    if pub_key.len() != 32 {
        return Err("public key must be 32 bytes");
    }
    // The requester must be the node this key names, or the holder will refuse a
    // request that claims someone else's identity.
    if blake3::hash(pub_key).as_bytes() != hex_bytes(requester).as_slice() {
        return Err("requester does not match the public key");
    }
    Ok(canonical(
        gid,
        cid,
        requester,
        nonce,
        ts_ms,
        channel_id,
        channel_epoch,
    ))
}

/// `sign` is the caller's Ed25519 signer over these canonical bytes; `pub_key` is
/// bound by node_id == BLAKE3(pk) on the holder's side and is not itself signed,
/// exactly as the native field comment says.
#[wasm_bindgen]
pub fn content_request(
    gid: &str,
    cid: &str,
    requester: &str,
    nonce: &str,
    ts_ms: u64,
    channel_id: Option<String>,
    channel_epoch: Option<u64>,
    pub_key: &[u8],
) -> Result<String, JsError> {
    build(
        gid,
        cid,
        requester,
        nonce,
        ts_ms,
        channel_id.as_deref(),
        channel_epoch,
        pub_key,
    )
    .map_err(JsError::new)
}

fn hex_bytes(s: &str) -> Vec<u8> {
    (0..s.len() / 2)
        .map(|i| u8::from_str_radix(&s[i * 2..i * 2 + 2], 16).unwrap_or(0))
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    const PK: [u8; 32] = [7u8; 32];

    fn requester() -> String {
        blake3::hash(&PK).to_hex().to_string()
    }

    /// The canonical bytes must be exactly what the native signer signs, including
    /// the channel scope appearing only when both fields are present.
    #[test]
    fn canonical_matches_the_native_field_order() {
        let gid = "02".repeat(32);
        let cid = "03".repeat(32);
        let req = requester();
        let nonce = "0a".repeat(12);
        let plain = build(&gid, &cid, &req, &nonce, 5, None, None, &PK).unwrap();
        assert_eq!(
            plain,
            format!("{{\"gid\":\"{gid}\",\"cid\":\"{cid}\",\"req\":\"{req}\",\"n\":\"{nonce}\",\"ts\":5}}")
        );
        let chid = "04".repeat(32);
        let scoped = build(
            &gid, &cid, &req, &nonce, 5, Some(&chid), Some(2), &PK,
        )
        .unwrap();
        assert!(scoped.ends_with(&format!(",\"chid\":\"{chid}\",\"cep\":2}}")));
    }

    /// An incomplete scope, a zero epoch and a mismatched requester are refused
    /// here rather than sent to be refused later.
    #[test]
    fn incomplete_scope_and_mismatched_requester_are_refused() {
        let gid = "02".repeat(32);
        let cid = "03".repeat(32);
        let req = requester();
        let nonce = "0a".repeat(12);
        let chid = "04".repeat(32);
        assert!(build(&gid, &cid, &req, &nonce, 5, Some(&chid), None, &PK).is_err());
        assert!(build(&gid, &cid, &req, &nonce, 5, None, Some(2), &PK).is_err());
        assert!(build(&gid, &cid, &req, &nonce, 5, Some(&chid), Some(0), &PK).is_err());
        // A requester that is not BLAKE3(pk).
        assert!(build(&gid, &cid, &"09".repeat(32), &nonce, 5, None, None, &PK).is_err());
        // Malformed ids and nonce.
        assert!(build(&gid, &cid, &req, "zz", 5, None, None, &PK).is_err());
        assert!(build("short", &cid, &req, &nonce, 5, None, None, &PK).is_err());
        assert!(build(&gid, &cid, &req, &nonce, 5, None, None, &[0u8; 31]).is_err());
    }
}
