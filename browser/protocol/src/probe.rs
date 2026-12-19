//! Outbound OVL1 session. Never expose the user's master key
//! or reuse a transport identity across candidate endpoints.
mod channel_control;
mod cloud_keys;
mod public_comment;
use super::{frame, greeting};
use veil_crypto::identity::{certify_message, compute_node_id};
use veil_proto::identity_document::{ALGO_ED25519, MAX_FRESHNESS_WINDOW_SECS};
use veil_proto::identity_proof::{IdentityProof, session_identity_proof_challenge};
use veil_proto::{
    discovery::{FindValuePayload, FindValueResponse, StorePayload},
    family::DiscoveryMsg,
    identity_document::{DOC_SIG_CONTEXT, IdentityDocument, IdentityKey},
};
struct Delegation {
    linked_since: Option<u64>,
    device_sync: bool,
    latest: Option<(IdentityDocument, usize)>,
    checking: Option<u32>,
    direct: std::rc::Rc<std::cell::RefCell<crate::delivery::Direct>>,
    proof: IdentityProof,
    challenge: [u8; 32],
    secret: Option<Zeroizing<[u8; 32]>>,
}
// Terminal states, never accepted as wire steps. Only an authenticated
// frame can request a new connection or fail the linked-device check.
const RECONNECT: u16 = u16::MAX - 1;
const LINK_REJECTED: u16 = u16::MAX - 2;
const LINK_REVOKED: u16 = u16::MAX - 3;

// Only a verified master tombstone for this exact linked key survives
// logout. Missing keys, stale documents and lookup failures are transient.
fn signed_link_revocation(
    doc: &IdentityDocument,
    node: &[u8; 32],
    device: &[u8; 32],
    now: u64,
) -> bool {
    doc.node_id == *node
        && doc.revoked_devices.iter().any(|r| r.device_id == *device)
        && veil_identity::verify::verify_identity_document(doc, now).is_ok()
}
// Only called on authenticated identity documents. A document can retain
// withdrawn keys for history. Those keys must never count as active.
fn recipient_check(doc: &IdentityDocument) -> String {
    let hex = |id| blake3::Hash::from_bytes(id).to_hex().to_string();
    let revoked: Vec<_> = doc.revoked_devices.iter().map(|r| r.device_id).collect();
    let active = doc.identity_keys.iter()
        .filter(|k| !revoked.contains(&k.device_id))
        .map(|k| hex(k.device_id)).collect::<Vec<_>>().join(",");
    let retired = revoked.into_iter().map(hex).collect::<Vec<_>>().join(",");
    format!("{}:{active}:{retired}", hex(doc.node_id))
}

fn amended_recipient(body: &[u8], node: &[u8; 32], now: u64) -> Option<String> {
    let FindValueResponse::Value(bytes) = FindValueResponse::decode(body).ok()? else {
        return None;
    };
    let doc = IdentityDocument::decode(&bytes).ok()?;
    if doc.node_id != *node || doc.revoked_devices.is_empty() {
        return None;
    }
    veil_identity::verify::verify_identity_document(&doc, now).ok()?;
    Some(recipient_check(&doc))
}

const PROOF: u16 = SessionMsg::IdentityProof as u16;

use ed25519_dalek::{Signature, Signer, SigningKey, VerifyingKey};
use subtle::ConstantTimeEq;
use veil_crypto::session_cipher::{AEAD_OVERHEAD, SessionCipher};
use veil_crypto::{
    kex::{EphemeralKeypair, compute_shared_secret, generate_ephemeral},
    session_kdf::{compute_confirm_mac, derive_session_keys},
};
use veil_proto::{ControlMsg, FrameFamily, FrameHeader, codec::frame_aad, encode_header};
use veil_proto::{HEADER_SIZE, SessionMsg, VERSION, decode_header, session::*};
use veil_types::{NodeRole, SignatureAlgorithm};
use wasm_bindgen::prelude::*;
use zeroize::Zeroizing;

// Rebuild the native v4 or v7 encrypted reaction exactly, including field order.
// Reject unknown, duplicate or unencrypted fields before device signing.
fn reaction_shape(data: &[u8], identity: &[u8; 32]) -> Option<()> {
    use base64::{Engine, engine::general_purpose::STANDARD};
    if data.len() > 1024 {
        return None;
    }
    let row: serde_json::Value = serde_json::from_slice(data).ok()?;
    let gid = blake3::Hash::from_hex(row["gid"].as_str()?).ok()?.to_hex();
    let author = blake3::Hash::from(*identity).to_hex();
    let seq = row["seq"].as_u64()?;
    let version = row["v"].as_u64()?;
    let (scope, epoch) = match version {
        4 => (r#""epoch""#.to_string(), row["epoch"].as_u64()?),
        7 => {
            let channel = blake3::Hash::from_hex(row["cid"].as_str()?).ok()?.to_hex();
            (format!(r#""cid":"{channel}","cepoch""#), row["cepoch"].as_u64()?)
        }
        _ => return None,
    };
    let ts = row["ts"].as_u64()?;
    let enc = &row["enc"];
    let nonce = enc["nonce"].as_str()?;
    let ct = enc["ct"].as_str()?;
    let mac = enc["mac"].as_str()?;
    if epoch == 0 || seq > 9_007_199_254_740_991 || ts == 0
        || STANDARD.decode(nonce).ok()?.len() != 12
        || STANDARD.decode(mac).ok()?.len() != 16
        || !(1..=512).contains(&STANDARD.decode(ct).ok()?.len())
    {
        return None;
    }
    let canonical = format!(
        r#"{{"v":{version},"gid":"{gid}","author":"{author}","seq":{seq},{scope}:{epoch},"enc":{{"v":1,"nonce":"{nonce}","ct":"{ct}","mac":"{mac}"}},"ts":{ts}}}"#
    );
    (canonical.as_bytes() == data).then_some(())
}

fn publication_shape(data: &[u8], identity: &[u8; 32]) -> Option<()> {
    let author = blake3::Hash::from(*identity).to_hex();
    let text = std::str::from_utf8(data).ok()?;
    let row: serde_json::Value = serde_json::from_str(text).ok()?;
    let v = row["v"].as_u64()?;
    let seq = row["seq"].as_u64()?;
    let prev = row["prev"].as_str()?;
    if row["author"] != author.as_str() || (seq == 0) != prev.is_empty() {
        return None;
    }
    if seq > 0 {
        blake3::Hash::from_hex(prev).ok()?;
    }
    let field = match v {
        4 if row["op"] == "checkpoint" && row["controlCheckpoint"].is_object() => "gid",
        5 | 7 if row["visibility"] == "public" && row["body"].is_string() => "sid",
        6 | 8 if row["visibility"] == "members" && row["enc"]["ct"].is_string() => "sid",
        _ => return None,
    };
    let id = row[field].as_str()?;
    blake3::Hash::from_hex(id).ok()?;
    let prefix = format!(
        r#"{{"v":{v},"{field}":"{id}","author":"{author}","seq":{seq},"prev":"{prev}","#
    );
    let suffix = text.strip_prefix(&prefix)?;
    if v == 4 {
        suffix.strip_prefix(r#""op":"checkpoint","controlCheckpoint":"#)?;
    } else {
        suffix.strip_prefix(r#""type":"post","visibility":"#)?;
        let checkpoint = row["checkpoint"].as_str()?;
        blake3::Hash::from_hex(checkpoint).ok()?;
        if v >= 7 {
            let op = row["op"].as_str()?;
            let target = row["target"].as_u64()?;
            if !matches!(op, "edit" | "delete") || target >= seq {
                return None;
            }
            let visibility = if v == 7 { "public" } else { "members" };
            suffix.strip_prefix(&format!(
                r#""type":"post","visibility":"{visibility}","checkpoint":"{checkpoint}","op":"{op}","target":{target},"#
            ))?;
            if v == 7 && op == "delete" && (row["title"] != "" || row["body"] != "") {
                return None;
            }
        } else if row.get("op").is_some() || row.get("target").is_some() {
            return None;
        }
    }
    Some(())
}

fn invalid() -> JsError {
    JsError::new("Invalid OVL1 handshake")
}
// A linked upload may publish a file reference or create a folder, never
// a deletion, permission change, arbitrary group post or device command.
fn cloud_row(data: &[u8], author: &str, metadata: bool) -> Option<()> {
    if data.len() > 4096 { return None; }
    let row: serde_json::Value = serde_json::from_slice(data).ok()?;
    let gid = row["gid"].as_str()?;
    blake3::Hash::from_hex(gid).ok()?;
    let seq = row["seq"].as_u64()?;
    let pv = row["pv"].as_u64()?;
    let ts = row["ts"].as_u64()?;
    let event: serde_json::Value = serde_json::from_str(row["body"].as_str()?).ok()?;
    let key = |id: &str| !id.is_empty() && id.len() <= 128 &&
        id.bytes().all(|c| c.is_ascii_alphanumeric() || c == b'_' || c == b'-');
    let id = event["id"].as_str()?;
    let kind = event["k"].as_str()?;
    if metadata && kind != "cloudEntry" { return None; }
    let p = &event["p"];
    let rev = p["rev"].as_u64()?;
    if !key(id) || ts == 0 || rev == 0 || rev > 9_007_199_254_740_991 { return None; }
    let deletion = (kind == "cloudFolder" || metadata) && p["del"] == true && rev > 1;
    let (name, created) = if deletion {
        (String::new(), 0)
    } else {
        let name = p["name"].as_str()?;
        let created = p["created"].as_u64()?;
        if name.trim().is_empty() || name.len() > 720 ||
            name.chars().any(|c| c.is_control() || matches!(c, '/' | '\\' | ':')) ||
            created == 0 || ts < created { return None; }
        (serde_json::to_string(name).ok()?, created)
    };
    let parent = match p.get(if kind == "cloudFolder" { "parent" } else { "folder" }) {
        None => String::new(),
        Some(v) => {
            let folder = v.as_str()?;
            if !key(folder) || folder == id { return None; }
            let field = if kind == "cloudFolder" { "parent" } else { "folder" };
            format!(r#","{field}":"{folder}""#)
        }
    };
    let (payload, att) = match kind {
        "cloudFolder" if deletion => (
            format!(r#"{{"del":true,"rev":{rev}{parent}}}"#), String::new()),
        "cloudFolder" if (rev == 1 && created == ts) || (rev > 1 && created < ts) => (
            format!(r#"{{"name":{name},"created":{created},"rev":{rev}{parent}}}"#), String::new()),
        "cloudEntry" if deletion => (
            format!(r#"{{"del":true,"rev":{rev}}}"#), String::new()),
        "cloudEntry" => {
            let size = p["size"].as_u64()?;
            let cid = p["cid"].as_str()?;
            if size > 9_007_199_254_740_991 ||
                blake3::Hash::from_hex(cid).ok()?.to_hex().as_str() != cid { return None; }
            let note = p["type"] == "note";
            let mut parents = String::new();
            let mut mime = String::new();
            let mut thumb = String::new();
            if note {
                if metadata || size > 1_048_576 { return None; }
                mime.push_str(r#","mime":"text/plain; charset=utf-8""#);
                if rev == 1 {
                    if created != ts { return None; }
                } else {
                    if created >= ts { return None; }
                    let list = p["parents"].as_array()?;
                    if list.is_empty() || list.len() > 32 { return None; }
                    let mut previous = "";
                    for value in list {
                        let hash = value.as_str()?;
                        if hash <= previous || hash == cid ||
                            blake3::Hash::from_hex(hash).ok()?.to_hex().as_str() != hash { return None; }
                        previous = hash;
                    }
                    parents = format!(r#","parents":{}"#, serde_json::to_string(list).ok()?);
                }
            } else if metadata || (rev >= 3 && created < ts) {
                if created >= ts { return None; }
                if let Some(value) = p.get("mime") {
                    let text = value.as_str()?;
                    if text.encode_utf16().count() > 255 { return None; }
                    mime = format!(r#","mime":{}"#, serde_json::to_string(text).ok()?);
                }
                if let Some(value) = p.get("thumb") {
                    let hash = value.as_str()?;
                    if blake3::Hash::from_hex(hash).ok()?.to_hex().as_str() != hash { return None; }
                    thumb = format!(r#","thumb":"{hash}""#);
                }
            }
            let att = if metadata {
                String::new()
            } else {
                if size == 0 || size > 16_777_216 { return None; }
                format!(r#","att":{{"k":"cloud","d":"AA==","w":1,"h":1,"cid":"{cid}"}}"#)
            };
            let item_type = if note { "note" } else { "file" };
            (format!(r#"{{"type":"{item_type}","name":{name},"cid":"{cid}","size":{size},"created":{created},"rev":{rev}{mime}{parent}{thumb}{parents}}}"#), att)
        }
        _ => return None,
    };
    let event = format!(r#"{{"v":1,"k":"{kind}","id":"{id}","ts":{ts},"p":{payload}}}"#);
    let body = serde_json::to_string(&event).ok()?;
    let canonical = format!(r#"{{"gid":"{gid}","author":"{author}","seq":{seq},"prev":"","body":{body},"pv":{pv},"ts":{ts}{att}}}"#);
    (data == canonical.as_bytes()).then_some(())
}

#[wasm_bindgen]
pub struct Probe {
    pin: [u8; 32],
    local: [u8; 32],
    signer: SigningKey,
    delegation: Option<Delegation>,
    verifier: Option<VerifyingKey>,
    kx: Option<EphemeralKeypair>,
    expected: Option<SessionConfirmPayload>,
    tx: blake3::Hasher,
    rx: blake3::Hasher,
    pending: Vec<u8>,
    step: u16,
    awaiting: bool,
    publication: Vec<(u32, Vec<u8>)>,
    lookup: Option<(u32, [u8; 32])>,
    answer: Option<([u8; 32], Vec<u8>)>,
    fragments: crate::delivery::Fragments,
    inbox: std::collections::VecDeque<crate::delivery::Pending>,
    /// Content ids whose delivery a genuine recipient receipt has proven.
    confirmed_delivery: Vec<[u8; 32]>,
    /// Contacts whose published document CHANGED since it was verified. The old
    /// one is dropped immediately (fail-closed: an amendment may be a revocation),
    /// and the id is reported so the page can look the contact up again without
    /// asking the person to retype an address.
    amended: Vec<[u8; 32]>,
    recipient_checks: Vec<String>,
    /// Private-network admission, configured by the person: (network id, owner
    /// algorithm discriminant, owner public key). None means this browser is not
    /// configured for a private network, and a HELLO carrying a certificate is
    /// refused — the owner key cannot be taken from the peer being checked.
    admission: Option<([u8; 32], u8, Vec<u8>)>,
    candidate: crate::contacts::Contact,
    refresh: std::collections::BTreeMap<u32, [u8; 32]>,
    verified: std::collections::BTreeMap<[u8; 32], crate::contacts::Contact>,
    selected: Option<[u8; 32]>,
    next_query: Option<([u8; 32], [u8; 32])>,
    readback: Option<bool>,
    ciphers: Option<(SessionCipher, SessionCipher)>,
}

/// The shape a group content request must have before this device signs it.
///
/// Split out as a free function so every refusal is exercised natively without a live
/// direct session: `sign_content_request` needs one, and a test that could only reach the
/// not-ready branch would prove nothing about these rules.
///
/// The requester is the authenticated identity. Its delegated signing key
/// generally has a different address. Require the exact native field order.
pub(crate) fn content_request_shape_ok(text: &str, identity: &[u8;32]) -> bool {
    let Ok(v) = serde_json::from_str::<serde_json::Value>(text) else {
        return false;
    };
    let hex = |s: &str, len: usize| {
        s.len() == len
            && s.bytes()
                .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
    };
    let Some(gid) = v["gid"].as_str() else { return false };
    let Some(cid) = v["cid"].as_str() else { return false };
    let Some(req) = v["req"].as_str() else { return false };
    let Some(nonce) = v["n"].as_str() else { return false };
    if !hex(gid, 64) || !hex(cid, 64) || !hex(req, 64) || !hex(nonce, 24) {
        return false;
    }
    if v["ts"].as_u64().is_none() {
        return false;
    }
    if blake3::Hash::from_bytes(*identity).to_hex().as_str() != req {
        return false;
    }
    let scope = v["chid"].as_str();
    let epoch = v["cep"].as_u64();
    let valid = match (scope, epoch) {
        (None, None) => true,
        (Some(chid), Some(cep)) => hex(chid, 64) && cep != 0,
        _ => false,
    };
    valid && text == crate::content_request::canonical(
        gid, cid, req, nonce, v["ts"].as_u64().unwrap_or_default(), scope, epoch)

}

// Rebuild the native v3 envelope to reject mixed scopes and extra fields.
fn restricted_message(text: &str, value: &serde_json::Value, author: &str) -> Option<()> {
    use base64::{Engine, engine::general_purpose::STANDARD};
    let gid = value["gid"].as_str()?;
    let channel = value["channel"].as_str()?;
    let seq = value["seq"].as_u64()?;
    let prev = value["prev"].as_str()?;
    let epoch = value["cepoch"].as_u64()?;
    let enc = &value["enc"];
    let nonce = enc["nonce"].as_str()?;
    let ct = enc["ct"].as_str()?;
    let mac = enc["mac"].as_str()?;
    let pv = value["pv"].as_u64()?;
    let ts = value["ts"].as_u64()?;
    let hash = |s: &str| blake3::Hash::from_hex(s).is_ok_and(|h| h.to_hex().as_str() == s);
    if epoch == 0 || seq >= 32 || ts == 0 || !hash(gid) || !hash(channel)
        || (!prev.is_empty() && !hash(prev))
        || STANDARD.decode(nonce).ok()?.len() != 12
        || STANDARD.decode(mac).ok()?.len() != 16
        || STANDARD.decode(ct).ok()?.is_empty()
    {
        return None;
    }
    let canonical = format!(
        r#"{{"v":3,"gid":"{gid}","channel":"{channel}","author":"{author}","seq":{seq},"prev":"{prev}","cepoch":{epoch},"enc":{{"v":1,"nonce":"{nonce}","ct":"{ct}","mac":"{mac}"}},"pv":{pv},"ts":{ts}}}"#
    );
    (canonical == text).then_some(())
}

#[wasm_bindgen]
impl Probe {
    #[wasm_bindgen(constructor)]
    pub fn new(pin: &str) -> Result<Probe, JsError> {
        let pin = *blake3::Hash::from_hex(pin)
            .map_err(|_| invalid())?
            .as_bytes();
        let mut seed = Zeroizing::new([0; 32]);
        getrandom::getrandom(&mut *seed).map_err(|_| invalid())?;
        let signer = SigningKey::from_bytes(&seed);
        let local = *blake3::hash(signer.verifying_key().as_bytes()).as_bytes();
        let mut tx = blake3::Hasher::new();
        tx.update(b"ovl1-handshake-transcript-v1");
        Ok(Self {
            pin,
            local,
            signer,
            delegation: None,
            verifier: None,
            kx: None,
            expected: None,
            rx: tx.clone(),
            tx,
            pending: vec![],
            step: 0,
            awaiting: false,
            publication: Vec::new(),
            lookup: None,
            answer: None,
            fragments: Default::default(),
            inbox: Default::default(),
            confirmed_delivery: Vec::new(),
            amended: Vec::new(),
            recipient_checks: Vec::new(),
            admission: None,
            candidate: Default::default(),
            refresh: Default::default(),
            verified: Default::default(),
            selected: None,
            next_query: None,
            readback: None,
            ciphers: None,
        })
    }
    pub fn start(&self) -> Result<Vec<u8>, JsError> {
        greeting(self.local)
    }
    /// One group of 64 members, excluding the local identity. The sibling
    /// synchronization session has a separate slot.
    pub fn dialog_capacity(&self) -> usize {
        63
    }
    pub fn confirmed(&self) -> bool {
        self.step == 7
    }
    pub fn wants_reconnect(&self) -> bool {
        self.step == RECONNECT
    }
    pub fn link_rejected(&self) -> bool {
        matches!(self.step, LINK_REJECTED | LINK_REVOKED)
    }
    pub fn link_revoked(&self) -> bool {
        self.step == LINK_REVOKED
    }
    pub fn awaiting_ack(&self) -> bool {
        self.awaiting
    }
    pub fn check_link(&mut self) -> Result<Vec<u8>, JsError> {
        if !self.confirmed() {
            return Err(invalid());
        }
        let auth = self.delegation.as_mut().ok_or_else(invalid)?;
        if auth.linked_since.is_none() || auth.checking.is_some() {
            return Err(invalid());
        }
        let mut nonce = [0; 4];
        getrandom::getrandom(&mut nonce).map_err(|_| invalid())?;
        let mut h = FrameHeader::new(FrameFamily::Discovery as u8, DiscoveryMsg::FindValue as u16);
        h.request_id = (u32::from_be_bytes(nonce) & 0x3fff_fffe) | 0x8000_0000;
        auth.checking = Some(h.request_id);
        let key = IdentityDocument::dht_key(&auth.proof.node_id);
        self.seal(h, &FindValuePayload { key }.encode())
    }
    // Expose only the document accepted by the most recent online check.
    // The initial grant alone must never advance durable authorization state.
    pub fn verified_link_issue(&self) -> Option<u64> {
        let auth = self.delegation.as_ref()?;
        if !self.confirmed() || auth.checking.is_some() {
            return None;
        }
        let (doc, _) = auth.latest.as_ref()?;
        (auth.linked_since == Some(doc.issued_at_unix)).then_some(doc.issued_at_unix)
    }

    pub fn link_pending(&self) -> bool {
        self.delegation
            .as_ref()
            .is_some_and(|auth| auth.checking.is_some())
    }
    pub fn publish(&mut self, now: u64) -> Result<Vec<u8>, JsError> {
        if !self.confirmed() || self.link_pending() || !self.publication.is_empty() {
            return Err(invalid());
        }
        let p = &self.delegation.as_ref().ok_or_else(invalid)?.proof;
        if now < p.key_valid_from_unix || now >= p.key_valid_until_unix {
            return Err(invalid());
        }
        let auth = self.delegation.as_ref().ok_or_else(invalid)?;
        let records = if auth.linked_since.is_some() {
            let (doc, idx) = auth.latest.as_ref().ok_or_else(invalid)?;
            if now >= doc.valid_until_unix {
                return Err(invalid());
            }
            // A linked browser cannot replace the family document or registry.
            vec![crate::contacts::certificate(doc, &self.signer, &auth.direct.borrow(), *idx).ok_or_else(invalid)?]
        } else {
            let doc = self.group_document_inner(now).ok_or_else(invalid)?;
            crate::contacts::records(&doc, &self.signer, &auth.direct.borrow()).ok_or_else(invalid)?
        };
        let mut nonce = [0; 4];
        getrandom::getrandom(&mut nonce).map_err(|_| invalid())?;
        let mut request_id = u32::from_be_bytes(nonce) | 1;
        let mut output = Vec::new();
        for (key, value) in records {
            let store = StorePayload::unsigned(key, value.clone()).encode();
            output.extend(self.seal(
                FrameHeader::new(FrameFamily::Discovery as u8, DiscoveryMsg::Store as u16),
                &store,
            )?);
            let mut lookup =
                FrameHeader::new(FrameFamily::Discovery as u8, DiscoveryMsg::FindValue as u16);
            lookup.request_id = request_id;
            output.extend(self.seal(lookup, &FindValuePayload { key }.encode())?);
            self.publication.push((request_id, value));
            request_id = request_id.wrapping_add(2);
        }
        self.readback = None;
        Ok(output)
    }
    pub fn find_contact(&mut self, id: &str) -> Result<Vec<u8>, JsError> {
        if !self.confirmed() || self.delegation.is_none() || self.lookup.is_some() {
            return Err(invalid());
        }
        let node = *blake3::Hash::from_hex(id)
            .map_err(|_| invalid())?
            .as_bytes();
        self.cancel_lookup();
        self.refresh.retain(|_, id| *id != node);
        self.verified.remove(&node);
        self.selected = None;
        self.next_query = Some((node, IdentityDocument::dht_key(&node)));
        self.next_lookup()
    }
    pub fn next_lookup(&mut self) -> Result<Vec<u8>, JsError> {
        let Some((node, key)) = self.next_query.take() else {
            return Ok(vec![]);
        };
        let mut nonce = [0; 4];
        getrandom::getrandom(&mut nonce).map_err(|_| invalid())?;
        // Reserve odd correlation IDs for publication readbacks.
        let mut h = FrameHeader::new(FrameFamily::Discovery as u8, DiscoveryMsg::FindValue as u16);
        h.request_id = (u32::from_be_bytes(nonce) & 0x7fff_fffe).max(2);
        let request_id = h.request_id;
        let wire = self.seal(h, &FindValuePayload { key }.encode())?;
        self.lookup = Some((request_id, node));
        Ok(wire)
    }
    pub fn cancel_lookup(&mut self) {
        self.lookup = None;
        self.answer = None;

        self.candidate = Default::default();
        self.next_query = None;
    }
    pub fn take_recipient_checks(&mut self) -> String {
        std::mem::take(&mut self.recipient_checks).join(";")
    }

    pub fn take_contact(&mut self, now: u64) -> Option<String> {
        use crate::contacts::Progress;
        let (node, body) = self.answer.take()?;
        let first = self.candidate.document.is_none();
        match self.candidate.accept(node, &body, now) {
            Ok(Progress::Query(key)) => {
                if first && let Some(doc) = &self.candidate.document {
                    self.recipient_checks.push(recipient_check(doc));
                }
                self.next_query = Some((node, key));
                None
            }
            Ok(Progress::Ready(id)) => {
                if self.verified.len() >= self.dialog_capacity() + usize::from(self.delegation.as_ref().is_some_and(|a| a.device_sync)) {
                    return Some("capacity".into());
                }
                // Reload only chains authorized by the new registry.
                if let Some(auth) = &self.delegation {
                    let store = &auth.direct.borrow().store;
                    for key in store.keys().into_iter().filter(|k| k.peer_node_id == node) {
                        store.forget(&key);
                    }
                }
                self.verified
                    .insert(node, std::mem::take(&mut self.candidate));
                self.selected = Some(node);
                Some(id)
            }
            Err(reason) => {
                self.cancel_lookup();
                Some(reason.into())
            }
        }
    }
    pub fn cancel_publication(&mut self) {
        self.publication.clear();
    }
    pub fn take_readback(&mut self) -> Option<bool> {
        self.readback.take()
    }
    pub fn ping(&mut self) -> Result<Vec<u8>, JsError> {
        if self.step != 7 || self.awaiting {
            return Err(invalid());
        }
        self.awaiting = true;
        self.control(ControlMsg::Keepalive)
    }
    pub fn multiple_devices(&self, id: &str) -> bool {
        blake3::Hash::from_hex(id)
            .ok()
            .and_then(|node| self.verified.get(node.as_bytes()))
            .and_then(|contact| contact.document.as_ref())
            .is_some_and(|doc| doc.identity_keys.len() > 1)
    }

    // Only completed DHT lookups enter this set. A partially verified
    // candidate cannot replace the keys used by a different conversation.
    pub fn refresh_contact(&mut self, id: &str) -> Result<Vec<u8>, JsError> {
        let node = *blake3::Hash::from_hex(id)
            .map_err(|_| invalid())?
            .as_bytes();
        if !self.confirmed()
            || !self.verified.contains_key(&node)
            || self.refresh.values().any(|k| k == &node)
        {
            return Err(invalid());
        }
        let mut nonce = [0; 4];
        getrandom::getrandom(&mut nonce).map_err(|_| invalid())?;
        let mut h = FrameHeader::new(FrameFamily::Discovery as u8, DiscoveryMsg::FindValue as u16);
        // High bits 11 distinguish dialog refresh from own link (10),
        // contact lookup (0x), and publication (odd).
        h.request_id = (u32::from_be_bytes(nonce) & !1) | 0xc000_0000;
        if self.refresh.contains_key(&h.request_id) {
            return Err(invalid());
        }
        self.refresh.insert(h.request_id, node);
        let key = IdentityDocument::dht_key(&node);
        self.seal(h, &FindValuePayload { key }.encode())
    }
    pub fn refreshing(&self, id: &str) -> bool {
        blake3::Hash::from_hex(id)
            .is_ok_and(|hash| self.refresh.values().any(|k| k == hash.as_bytes()))
    }
    pub fn forget_contact(&mut self, id: &str) {
        if let Ok(hash) = blake3::Hash::from_hex(id) {
            self.refresh.retain(|_, id| id != hash.as_bytes());
            self.verified.remove(hash.as_bytes());
            if self.selected.as_ref() == Some(hash.as_bytes()) {
                self.selected = None;
            }
        }
    }
    pub fn select_contact(&mut self, id: &str, now: u64) -> bool {
        self.selected = blake3::Hash::from_hex(id).ok().map(|hash| *hash.as_bytes());
        self.direct_ready(now)
    }
    fn current_contact(&self) -> Option<&crate::contacts::Contact> {
        self.verified.get(&self.selected?)
    }
    fn group_document_inner(&self, now: u64) -> Option<IdentityDocument> {
        let auth = self.delegation.as_ref()?;
        let p = &auth.proof;
        if !(p.key_valid_from_unix..p.key_valid_until_unix).contains(&now) {
            return None;
        }
        if auth.linked_since.is_some() {
            let (doc, _) = auth.latest.as_ref()?;
            return (now < doc.valid_until_unix).then(|| doc.clone());
        }
        let mut doc = IdentityDocument {
            node_id: p.node_id,
            master_algo: p.master_algo,
            master_pubkey: p.master_pubkey.clone(),
            issued_at_unix: p.key_valid_from_unix,
            valid_until_unix: p.key_valid_until_unix,
            sig_key_idx: 0,
            identity_keys: vec![IdentityKey {
                algo: p.identity_algo,
                pubkey: p.identity_pubkey.clone(),
                device_id: p.device_id,
                valid_from_unix: p.key_valid_from_unix,
                valid_until_unix: p.key_valid_until_unix,
                master_sig: p.master_sig.clone(),
            }],
            revoked_devices: vec![],
            document_sig: vec![],
        };
        let mut message = DOC_SIG_CONTEXT.to_vec();
        message.extend(doc.canonical_signing_bytes());
        doc.document_sig = self.signer.sign(&message).to_bytes().to_vec();
        Some(doc)
    }

    pub fn channel_document(&self, now: u64) -> Option<Vec<u8>> {
        if !self.direct_ready(now) {
            return None;
        }
        Some(self.group_document_inner(now)?.encode())
    }

    pub fn channel_public_key(&self) -> Vec<u8> {
        self.signer.verifying_key().as_bytes().to_vec()
    }

    pub fn space_request(
        &self, gid: &str, cid: &str, nonce: &str, ts: u64,
        channel: Option<String>, epoch: Option<u64>,
    ) -> Option<String> {
        if channel.is_some() != epoch.is_some() {
            return None;
        }
        let id = self.delegation.as_ref()?.proof.node_id;
        let req = blake3::Hash::from_bytes(id).to_hex();
        let text = crate::content_request::canonical(gid,cid,&req,nonce,ts,channel.as_deref(),epoch);
        content_request_shape_ok(&text,&id).then_some(text)
    }

    // A linked browser belongs to the device group under its device ID.
    // Never let JS substitute an arbitrary requester or signed payload.
    pub fn sign_sibling_request(&mut self, gid: &str, cid: &str, nonce: &str, ts: u64, now: u64) -> Option<Vec<u8>> {
        if !self.select_siblings(now) {
            return None;
        }
        let id = self.delegation.as_ref()?.proof.device_id;
        let req = blake3::Hash::from_bytes(id).to_hex();
        let text = crate::content_request::canonical(gid, cid, &req, nonce, ts, None, None);
        if !content_request_shape_ok(&text, &id) {
            return None;
        }
        Some(self.signer.sign(text.as_bytes()).to_bytes().to_vec())
    }

    /// Sign a group content request's canonical bytes.
    ///
    /// The native authorizer verifies a plain signature over those bytes
    /// (`group_content.dart:214-238` takes a `verify` callback with no domain prefix),
    /// so this cannot reuse `sign_channel_message`: that one demands a channel-message
    /// prefix and would refuse. The shape checks below are the ones the authorizer and
    /// the request constructor enforce, applied before anything is signed.
    ///
    /// A request naming someone else is refused: signing it would let this device
    /// impersonate another member's ask.
    pub fn sign_content_request(&self, data: &[u8], now: u64) -> Option<Vec<u8>> {
        if !self.direct_ready(now) || data.len() > 4096 {
            return None;
        }
        let text = std::str::from_utf8(data).ok()?;
        if !content_request_shape_ok(text, &self.group_document_inner(now)?.node_id) {
            return None;
        }
        Some(self.signer.sign(data).to_bytes().to_vec())
    }

    // Encrypted GroupMessage v2 or restricted-channel v3 from the worker.
    // The device signer is also used for identity proofs and DHT records.
    pub fn sign_channel_message(&self, data: &[u8], now: u64) -> Option<Vec<u8>> {
        // A 12 KiB inline image is base64 encoded in both the cleartext
        // attachment and the encrypted payload. Retain the canonical row checks.
        if !self.direct_ready(now) || data.len() > 26 * 1024 {
            return None;
        }
        let doc = self.group_document_inner(now)?;
        let text = std::str::from_utf8(data).ok()?;
        let author = blake3::Hash::from(doc.node_id).to_hex();
        let value: serde_json::Value = serde_json::from_str(text).ok()?;
        let gid = value["gid"].as_str()?;
        blake3::Hash::from_hex(gid).ok()?;
        if value["v"].as_u64()? == 3 {
            restricted_message(text, &value, author.as_str())?;
            return Some(self.signer.sign(data).to_bytes().to_vec());
        }
        if value["v"].as_u64()? != 2 || value.get("cepoch").is_some() {
            return None;
        }
        let (scope, target) = match (value.get("channel"), value.get("post")) {
            (Some(channel), None) => {
                let id = channel.as_str()?;
                blake3::Hash::from_hex(id).ok()?;
                ("channel", id)
            }
            (None, Some(post)) => {
                let id = post.as_str()?;
                let (owner, seq) = id.split_once(':')?;
                blake3::Hash::from_hex(owner).ok()?;
                if seq.parse::<u64>().ok()?.to_string() != seq {
                    return None;
                }
                ("post", id)
            }
            _ => return None,
        };
        let prefix =
            format!(r#"{{"v":2,"gid":"{gid}","{scope}":"{target}","author":"{author}","seq":"#);
        if !text.starts_with(&prefix)
            || value["author"] != author.as_str()
            || !value["enc"]["ct"].is_string()
            || value["epoch"].as_u64()? == 0
        {
            return None;
        }
        Some(self.signer.sign(data).to_bytes().to_vec())
    }

    pub fn sign_group_reaction(&self, data: &[u8], now: u64) -> Option<Vec<u8>> {
        if !self.direct_ready(now) {
            return None;
        }
        let doc = self.group_document_inner(now)?;
        reaction_shape(data, &doc.node_id)?;
        Some(self.signer.sign(data).to_bytes().to_vec())
    }

    // Never expose arbitrary control-log signing to the browser worker.
    pub fn sign_space_publication(&self, data: &[u8], now: u64) -> Option<Vec<u8>> {
        if !self.direct_ready(now) || data.len() > 12288 || self.delegation.as_ref()?.linked_since.is_some() {
            return None;
        }
        let doc = self.group_document_inner(now)?;
        publication_shape(data, &doc.node_id)?;
        Some(self.signer.sign(data).to_bytes().to_vec())
    }

    pub fn sign_note_edit(&self, data: &[u8], now: u64) -> Option<Vec<u8>> {
        if !self.direct_ready(now) || data.len() > 4096 {
            return None;
        }
        let doc = self.group_document_inner(now)?;
        let author = blake3::Hash::from(doc.node_id).to_hex();
        let v: serde_json::Value = serde_json::from_slice(data).ok()?;
        let did = v["did"].as_str()?;
        let epoch = v["epoch"].as_u64()?;
        let seq = v["seq"].as_u64()?;
        let prev = v["prev"].as_str()?;
        let id = v["id"].as_str()?;
        let parents = v["parents"].as_array()?;
        let payload = v["payload"].as_str()?;
        let ts = v["ts"].as_u64()?;
        if epoch == 0 || parents.len() > 32 || (seq == 0) != prev.is_empty() {
            return None;
        }
        for field in [did, id, payload] {
            blake3::Hash::from_hex(field).ok()?;
        }
        if seq > 0 {
            blake3::Hash::from_hex(prev).ok()?;
        }
        for parent in parents {
            blake3::Hash::from_hex(parent.as_str()?).ok()?;
        }
        let op = v["op"].as_str()?;
        if !matches!(op, "rt.v1" | "tasks.v1" | "calendar.v1") {
            return None;
        }
        let parents = serde_json::to_string(parents).ok()?;
        let canonical = format!(
            r#"{{"v":1,"did":"{did}","epoch":{epoch},"author":"{author}","seq":{seq},"prev":"{prev}","id":"{id}","parents":{parents},"op":"{op}","payload":"{payload}","ts":{ts}}}"#
        );
        if data != canonical.as_bytes() {
            return None;
        }
        Some(self.signer.sign(data).to_bytes().to_vec())
    }

    // Open only the native group and document key endpoints. Do not expose a general
    // decapsulation interface or accept a document supplied by the envelope.
    pub fn open_group_key(&self, blob: &[u8], now: u64) -> Option<Vec<u8>> {
        self.open_epoch_key(blob, now, 63, b"xveil.group-epoch-key.app.v1", None)
    }

    pub fn open_cloud_key(&self, blob: &[u8], now: u64) -> Option<Vec<u8>> {
        self.open_epoch_key(blob, now, 62, b"xveil.cloud-document-key.app.v1", None)
    }

    // The verified channel control identifies the issuer. Keep the owner
    // selected so a routed grant never switches the active direct session.
    pub fn open_channel_key(
        &self,
        issuer: &str,
        blob: &[u8],
        document: &[u8],
        now: u64,
    ) -> Option<Vec<u8>> {
        let id = *blake3::Hash::from_hex(issuer).ok()?.as_bytes();
        if self.selected == Some(id) || document.len() > 32768 {
            return None;
        }
        self.open_epoch_key(
            blob, now, 63, b"xveil.group-epoch-key.app.v1", Some((id, document)),
        )
    }

    fn open_epoch_key(
        &self,
        blob: &[u8],
        now: u64,
        endpoint: u32,
        domain: &[u8],
        issuer: Option<([u8; 32], &[u8])>,
    ) -> Option<Vec<u8>> {
        use sha2::{Digest, Sha256};
        let p = &self.delegation.as_ref()?.proof;
        if !self.direct_ready(now)
            || blob.len() > 65536
            || !(p.key_valid_from_unix..p.key_valid_until_unix).contains(&now)
        {
            return None;
        }
        let supplied;
        let (doc, contact) = match issuer {
            Some((id, _)) if id == p.node_id => return None,
            Some((id, bytes)) if !self.verified.contains_key(&id) => {
                supplied = IdentityDocument::decode(bytes).ok()?;
                if supplied.node_id != id {
                    return None;
                }
                veil_identity::verify::verify_identity_document(&supplied, now).ok()?;
                (&supplied, None)
            }
            _ => {
                let known = match issuer {
                    Some((id, _)) => self.verified.get(&id)?,
                    None => self.current_contact()?,
                };
                (known.document.as_ref()?, Some(known))
            }
        };
        let direct = self.delegation.as_ref()?.direct.borrow();
        let instance = p.device_id[..16].try_into().ok()?;
        let mut auth = direct.ring().decrypt_seeds().iter().find_map(|seed| {
            veil_identity::mailbox_seal::open_mailbox_blob(
                blob, instance, &p.node_id, &doc.node_id, seed,
                direct.mailbox_epoch().checked_add(1)?, doc, now, 7 * 86400,
            ).ok()
        })?;
        let data = Zeroizing::new(std::mem::take(&mut auth.data));
        let key = doc.identity_keys.get(auth.sig_key_idx as usize)?;
        let app: [u8; 32] = Sha256::digest(domain).into();
        if auth.endpoint_id != endpoint
            || auth.app_id != app
            || !match contact {
                Some(known) => known.active_signer(&key.pubkey, now),
                None => {
                    let pk = key.pubkey.as_slice().try_into().ok()?;
                    crate::vault::authorized_public_key(doc, pk, now)
                        == Some(auth.sig_key_idx as usize)
                }
            }
        {
            return None;
        }
        Some(data.to_vec())
    }

    // A group member may sign with a device key. Never let a document
    // relayed by the owner override our own contact lookup.
    pub fn channel_member_signer(
        &self,
        author: &str,
        key: &[u8],
        document: &[u8],
        now: u64,
    ) -> bool {
        let (Ok(id), Ok(pk)) = (blake3::Hash::from_hex(author), <&[u8; 32]>::try_from(key)) else {
            return false;
        };
        if !self.direct_ready(now)
            || document.len() > 32768
            || self.selected == Some(*id.as_bytes())
        {
            return false;
        }
        // Never learn a sibling's authority from the channel owner. Only
        // our own checked device registry may authorize another local writer.
        if let Some(auth) = self.delegation.as_ref().filter(|d| d.proof.node_id == *id.as_bytes()) {
            return auth.linked_since.is_some()
                && compute_node_id(pk) != self.local
                && auth.latest.as_ref().is_some_and(|(doc, _)| {
                    crate::vault::authorized_public_key(doc, pk, now).is_some()
                });
        }
        if let Some(known) = self.verified.get(id.as_bytes()) {
            return known.active_signer(key, now);
        }
        if compute_node_id(pk) == *id.as_bytes() {
            return true;
        }
        let Ok(doc) = IdentityDocument::decode(document) else {
            return false;
        };
        doc.node_id == *id.as_bytes()
            && crate::vault::authorized_public_key(&doc, pk, now).is_some()
    }

    pub fn active_contact_signer(&self, peer: &str, key: &[u8], now: u64) -> bool {
        self.direct_ready(now)
            && self
                .selected
                .is_some_and(|id| blake3::Hash::from(id).to_hex().as_str() == peer)
            && self
                .current_contact()
                .is_some_and(|c| c.active_signer(key, now))
    }

    pub fn direct_ready(&self, now: u64) -> bool {
        self.confirmed()
            && self.delegation.is_some()
            && self
                .current_contact()
                .and_then(|c| c.devices(now))
                .is_some_and(|(node, _)| {
                    self.delegation
                        .as_ref()
                        .is_some_and(|auth| node != auth.proof.node_id)
                })
    }
    pub fn send_direct(
        &mut self,
        target: &str,
        data: &[u8],
        now: u64,
    ) -> Result<js_sys::Array, JsError> {
        if !self.confirmed() {
            return Err(invalid());
        }
        let node = *blake3::Hash::from_hex(target)
            .map_err(|_| invalid())?
            .as_bytes();
        let body = self
            .delegation
            .as_ref()
            .ok_or_else(invalid)?
            .direct
            .borrow_mut()
            .send(
                self.current_contact().ok_or_else(invalid)?,
                node,
                data,
                now,
                self.pin,
            )
            .ok_or_else(invalid)?;
        self.delivery_frames(body)
    }

    fn delivery_frames(&mut self, body: Vec<Vec<u8>>) -> Result<js_sys::Array, JsError> {
        let mut h = FrameHeader::new(
            FrameFamily::Delivery as u8,
            veil_proto::family::DeliveryMsg::Forward as u16,
        );
        h.set_priority(veil_proto::priority::INTERACTIVE);
        let frames = js_sys::Array::new();
        for packet in body {
            let frame = self.seal(h.clone(), &packet)?;
            frames.push(&js_sys::Uint8Array::from(frame.as_slice()));
        }
        Ok(frames)
    }
    pub fn pending_senders(&mut self) -> String {
        let now = web_time::Instant::now();
        self.inbox.retain(|p| p.expires > now);
        self.inbox
            .iter()
            .map(|p| blake3::Hash::from(p.sender).to_hex().to_string())
            .collect::<std::collections::BTreeSet<_>>()
            .into_iter()
            .collect::<Vec<_>>()
            .join(",")
    }
    /// Configure private-network admission from the person's own settings.
    ///
    /// The owner key is the AUTHORITY for admission, so it must come from here and
    /// never from the peer. `algo` is the certificate wire discriminant (Ed25519
    /// is 1), not the identity-document numbering.
    pub fn set_admission(
        &mut self,
        network_id: &[u8],
        owner_algo: u8,
        owner_pubkey: &[u8],
    ) -> bool {
        let Ok(network) = <[u8; 32]>::try_from(network_id) else {
            return false;
        };
        if owner_pubkey.is_empty() || owner_pubkey.len() > 1825 {
            return false;
        }
        self.admission = Some((network, owner_algo, owner_pubkey.to_vec()));
        true
    }

    /// Contacts whose document changed and were therefore dropped, hex, comma
    /// separated. Drained so each is reported once. The page re-looks them up;
    /// without this a revoked contact stayed dropped until the person noticed and
    /// retyped the address.
    pub fn take_amended(&mut self) -> String {
        self.amended
            .drain(..)
            .map(|id| blake3::Hash::from_bytes(id).to_hex().to_string())
            .collect::<Vec<_>>()
            .join(",")
    }

    /// Content ids proven delivered since the last call, hex, comma separated.
    /// Drained so the page reports each confirmation once.
    pub fn take_delivered(&mut self) -> String {
        self.confirmed_delivery
            .drain(..)
            .map(|id| blake3::Hash::from_bytes(id).to_hex().to_string())
            .collect::<Vec<_>>()
            .join(",")
    }

    /// Sends that have waited `wait_secs` without a receipt, hex, comma
    /// separated. The page retransmits these and gives up after a few tries;
    /// without this a lost message stayed lost until the person noticed.
    pub fn overdue_delivery(&mut self, now: u64, wait_secs: u64) -> String {
        let Some(auth) = &mut self.delegation else {
            return String::new();
        };
        auth.direct
            .borrow_mut()
            .overdue(now, wait_secs)
            .into_iter()
            .map(|id| blake3::Hash::from_bytes(id).to_hex().to_string())
            .collect::<Vec<_>>()
            .join(",")
    }

    /// Count a retransmission, returning how many attempts this send has had.
    pub fn note_retry(&mut self, id: &str) -> u32 {
        let Ok(hash) = blake3::Hash::from_hex(id) else {
            return 0;
        };
        let Some(auth) = &mut self.delegation else {
            return 0;
        };
        auth.direct
            .borrow_mut()
            .retried(hash.as_bytes())
            .unwrap_or(0)
    }

    /// Stop awaiting a receipt for a send the page has given up on.
    pub fn abandon_delivery(&mut self, id: &str) -> bool {
        let Ok(hash) = blake3::Hash::from_hex(id) else {
            return false;
        };
        let Some(auth) = &mut self.delegation else {
            return false;
        };
        auth.direct.borrow_mut().abandon(hash.as_bytes())
    }

    pub fn enable_device_sync(&mut self) -> Option<String> {
        let auth = self.delegation.as_mut()?;
        auth.linked_since?;
        auth.device_sync = true;
        Some(blake3::Hash::from(auth.proof.device_id).to_hex().to_string())
    }

    // A sibling is never a chat contact. Its registry must match the latest
    // document from the link gate byte for byte, even across a refresh.
    pub fn select_siblings(&mut self, now: u64) -> bool {
        let Some(auth) = &self.delegation else { return false };
        let Some((doc, _)) = &auth.latest else { return false };
        let id = auth.proof.node_id;
        if !self.confirmed() || !auth.device_sync || auth.checking.is_some()
            || !self.verified.get(&id).is_some_and(|c| {
                c.document.as_ref().is_some_and(|d| d.encode() == doc.encode())
                    && c.devices(now).is_some()
            })
        {
            return false;
        }
        self.selected = Some(id);
        true
    }

    pub fn sibling_author(&mut self, key: &[u8], now: u64) -> bool {
        self.select_siblings(now)
            && compute_node_id(key) != self.local
            && self.current_contact().is_some_and(|c| c.active_signer(key, now))
    }

    pub fn sibling_available(&mut self, device: &[u8], now: u64) -> bool {
        self.select_siblings(now) && device != self.local
            && self.current_contact().and_then(|c| c.devices(now)).is_some_and(|(_, keys)| {
                keys.iter().any(|k| k.device_id.as_ref().is_some_and(|id| id == device))
            })
    }

    pub fn send_sibling(&mut self, device: &[u8], data: &[u8], now: u64) -> Result<js_sys::Array, JsError> {
        if !self.select_siblings(now) {
            return Err(invalid());
        }
        let body = self.delegation.as_ref().ok_or_else(invalid)?.direct.borrow_mut()
            .send_sibling(self.current_contact().ok_or_else(invalid)?,
                device.try_into().map_err(|_| invalid())?, data, now, self.pin)
            .ok_or_else(invalid)?;
        self.delivery_frames(body)
    }

    pub fn sign_device_cloud(&mut self, data: &[u8], now: u64, metadata: bool) -> Option<Vec<u8>> {
        if !self.select_siblings(now) { return None; }
        let author = blake3::Hash::from(self.delegation.as_ref()?.proof.node_id).to_hex();
        cloud_row(data, author.as_str(), metadata)?;
        Some(self.signer.sign(data).to_bytes().to_vec())
    }

    // Only sign a delivered device journal mirror. In particular a browser cannot
    // use this entry point for membership, credentials or contact decisions.
    pub fn sign_device_mirror(&mut self, data: &[u8], now: u64) -> Option<Vec<u8>> {
        if data.len() > 12288 || !self.select_siblings(now) {
            return None;
        }
        let author = blake3::Hash::from(self.delegation.as_ref()?.proof.node_id).to_hex();
        let row: serde_json::Value = serde_json::from_slice(data).ok()?;
        let gid = row["gid"].as_str()?;
        blake3::Hash::from_hex(gid).ok()?;
        let seq = row["seq"].as_u64()?;
        let pv = row["pv"].as_u64()?;
        let ts = row["ts"].as_u64()?;
        let body = row["body"].as_str()?;
        let event: serde_json::Value = serde_json::from_str(body).ok()?;
        let p = &event["p"];
        blake3::Hash::from_hex(p["peer"].as_str()?).ok()?;
        let attachment = if let Some(value) = p.get("cid") {
            let cid = value.as_str()?;
            if blake3::Hash::from_hex(cid).ok()?.to_hex().as_str() != cid
                || p["fname"] != p["body"] || p["fname"].as_str()?.len() > 720
                || !(1..=16_777_216).contains(&p["fsize"].as_u64()?)
                || p.as_object()?.len() != 7 {
                return None;
            }
            format!(r#","att":{{"k":"file","d":"AA==","w":1,"h":1,"cid":"{cid}"}}"#)
        } else {
            if p.as_object()?.len() != 4 { return None; }
            String::new()
        };
        let canonical = format!(r#"{{"gid":"{gid}","author":"{author}","seq":{seq},"prev":"","body":{},"pv":{pv},"ts":{ts}{attachment}}}"#, serde_json::to_string(body).ok()?);
        if canonical.as_bytes() != data || event["v"] != 1 || event["k"] != "msgMirror"
            || event["id"].as_str()?.is_empty() || event["ts"] != ts
            || p["dir"] != "outgoing" || p["st"] != "delivered" || p["body"].as_str()?.is_empty()
            || event.as_object()?.len() != 5 {
            return None;
        }
        Some(self.signer.sign(data).to_bytes().to_vec())
    }

    pub fn take_sibling(&mut self, now: u64) -> Option<Vec<u8>> {
        if !self.select_siblings(now) {
            return None;
        }
        let auth = self.delegation.as_ref()?;
        let node = auth.proof.node_id;
        let contact = self.verified.get(&node)?;
        while let Some(pos) = self.inbox.iter().position(|p| p.sender == node) {
            if let Some((sender, bytes)) = auth.direct.borrow().receive_sibling(
                contact, self.inbox.remove(pos)?, now,
            ) {
                let mut out = sender.to_vec();
                out.extend(bytes);
                return Some(out);
            }
        }
        None
    }

    pub fn take_direct(&mut self, now: u64) -> Option<Vec<u8>> {
        let (node, _) = self.current_contact()?.devices(now)?;
        let contact = self.verified.get(&node)?;
        let auth = self.delegation.as_ref()?;
        while let Some(pos) = self.inbox.iter().position(|p| p.sender == node) {
            if let Some(data) = auth.direct.borrow_mut().receive(contact, self.inbox.remove(pos)?, now) {
                return Some(data);
            }
        }
        None
    }
    pub fn receive(&mut self, chunk: &[u8], now: u64) -> Result<Vec<u8>, JsError> {
        if (self.step > 7 && self.step != PROOF) || chunk.len() + self.pending.len() > 131072 {
            return Err(invalid());
        }
        self.pending.extend_from_slice(chunk);
        let mut out = vec![];
        let mut offset = 0;
        while self.pending.len() - offset >= HEADER_SIZE {
            let h = decode_header(&self.pending[offset..offset + HEADER_SIZE])
                .map_err(|_| invalid())?;
            if h.body_len > 65536
                || ((self.step < 6 || self.step == PROOF)
                    && (h.family != 0 || h.msg_type != self.step))
            {
                return Err(invalid());
            }
            let end = offset + HEADER_SIZE + h.body_len as usize;
            if self.pending.len() < end {
                break;
            }
            let body = self.pending[offset + HEADER_SIZE..end].to_vec();
            offset = end;
            if (6..=7).contains(&self.step) {
                // Invalidate the connection on any AEAD or framing failure.
                let step = std::mem::replace(&mut self.step, u16::MAX);
                let (_, rx) = self.ciphers.as_mut().ok_or_else(invalid)?;
                let plain = rx.open(&body, &frame_aad(&h)).map_err(|_| invalid())?;
                if h.family == FrameFamily::Discovery as u8
                    && h.msg_type == DiscoveryMsg::FindValueResponse as u16
                    && let Some(node) = self.refresh.remove(&h.request_id)
                {
                    if let Some(contact) = self.verified.get(&node)
                        && contact.matches_document(&plain, now)
                    {
                        if let Some(doc) = &contact.document {
                            self.recipient_checks.push(recipient_check(doc));
                        }
                    } else if self.verified.remove(&node).is_some() {
                        // Drop the contact even on malformed updates. Only signed
                        // withdrawals may affect a future lookup.
                        if let Some(check) = amended_recipient(&plain, &node, now) {
                            self.recipient_checks.push(check);
                        }
                        if self.selected.as_ref() == Some(&node) {
                            self.selected = None;
                        }
                        if !self.amended.contains(&node) && self.amended.len() < self.dialog_capacity() {
                            self.amended.push(node);
                        }
                    }
                }
                if h.family == FrameFamily::Discovery as u8
                    && h.msg_type == DiscoveryMsg::FindValueResponse as u16
                    && let Some(auth) = &mut self.delegation
                    && auth.checking == Some(h.request_id)
                {
                    self.step = LINK_REJECTED;
                    let Ok(FindValueResponse::Value(bytes)) = FindValueResponse::decode(&plain)
                    else {
                        return Err(invalid());
                    };
                    let doc = IdentityDocument::decode(&bytes).map_err(|_| invalid())?;
                    if signed_link_revocation(&doc, &auth.proof.node_id, &auth.proof.device_id, now) {
                        self.step = LINK_REVOKED;
                        return Err(invalid());
                    }
                    if doc.node_id != auth.proof.node_id
                        || doc.issued_at_unix < auth.linked_since.ok_or_else(invalid)?
                    {
                        return Err(invalid());
                    }
                    let idx =
                        crate::vault::authorized(&doc, &self.signer, now).ok_or_else(invalid)?;
                    auth.linked_since = Some(doc.issued_at_unix);
                    auth.latest = Some((doc, idx));
                    auth.checking = None;
                    self.step = u16::MAX;
                }
                if h.family == FrameFamily::Discovery as u8
                    && h.msg_type == DiscoveryMsg::FindValueResponse as u16
                    && let Some(index) = self
                        .publication
                        .iter()
                        .position(|(id, _)| *id == h.request_id)
                {
                    let (_, expected) = self.publication.swap_remove(index);
                    if !matches!(FindValueResponse::decode(&plain), Ok(FindValueResponse::Value(v)) if v==expected)
                    {
                        self.publication.clear();
                        self.readback = Some(false);
                    } else if self.publication.is_empty() {
                        self.readback = Some(true);
                    }
                }
                if h.family == FrameFamily::Discovery as u8
                    && h.msg_type == DiscoveryMsg::FindValueResponse as u16
                    && self.lookup.is_some_and(|(id, _)| id == h.request_id)
                {
                    if let Some((_, node)) = self.lookup.take() {
                        self.answer = Some((node, plain.to_vec()));
                    }
                }
                if h.family == FrameFamily::Delivery as u8
                    && h.msg_type == veil_proto::family::DeliveryMsg::Forward as u16
                    && let Some(auth) = &self.delegation
                    && let Some(data) = auth.direct.borrow().pending_for(&plain, now, &mut self.fragments, auth.device_sync)
                {
                    let instant = web_time::Instant::now();
                    self.inbox.retain(|p| p.expires > instant);
                    if self.inbox.len() < 32
                        && self
                            .inbox
                            .iter()
                            .filter(|p| p.sender == data.sender)
                            .count()
                            < 16
                    {
                        self.inbox.push_back(data);
                    }
                }
                // A delivery receipt. Accepted only if its MAC proves the real
                // recipient saw this content id; a relay cannot forge it. The
                // confirmed id is handed to the page so "sent" can become
                // "delivered" instead of staying a guess.
                if h.family == FrameFamily::Delivery as u8
                    && h.msg_type == veil_proto::family::DeliveryMsg::DeliveryStatus as u16
                    && let Some(auth) = &self.delegation
                    && let Some(id) = auth.direct.borrow_mut().confirm(&plain)
                {
                    self.confirmed_delivery.push(id);
                }
                if h.family == FrameFamily::Control as u8 {
                    if h.msg_type == ControlMsg::Keepalive as u16 {
                        out.extend(self.control(ControlMsg::KeepaliveAck)?);
                    } else if h.msg_type == ControlMsg::KeepaliveAck as u16 && self.awaiting {
                        self.awaiting = false;
                        self.step = 7;
                        continue;
                    }
                } else if h.family == FrameFamily::Session as u8
                    && (h.msg_type == SessionMsg::Detach as u16
                        || h.msg_type == SessionMsg::RekeyInit as u16)
                {
                    // Discard any queued output and never reuse this session.
                    self.step = RECONNECT;
                    self.ciphers = None;
                    self.pending.clear();
                    return Ok(vec![]);
                }
                self.step = step;
                continue;
            }
            if (1..=3).contains(&self.step) || self.step == PROOF {
                self.rx.update(&body);
            }
            let step = self.step;
            self.step = u16::MAX;
            let response =
                self.advance(SessionMsg::try_from(step).map_err(|_| invalid())?, &body, now)?;
            self.step = match step {
                3 if self.delegation.is_some() => PROOF,
                PROOF => 4,
                _ => step + 1,
            };
            if self.step < 6 || self.step == PROOF {
                let wire = frame(self.step, &response)?;
                if self.step <= 3 || self.step == PROOF {
                    self.tx.update(&wire[HEADER_SIZE..]);
                }
                out.extend(wire);
            } else {
                self.awaiting = true;
                out.extend(self.control(ControlMsg::Keepalive)?);
            }
        }
        self.pending.drain(..offset);
        Ok(out)
    }
}
impl Probe {
    pub(crate) fn delegated(
        pin: &str,
        signer: SigningKey,
        proof: IdentityProof,
        direct: std::rc::Rc<std::cell::RefCell<crate::delivery::Direct>>,
        linked_since: Option<u64>,
    ) -> Result<Self, JsError> {
        let mut session = Self::new(pin)?;
        session.local = proof.device_id;
        session.signer = signer;
        session.delegation = Some(Delegation {
            linked_since,
            device_sync: false,
            latest: None,
            checking: None,
            direct,
            proof,
            challenge: [0; 32],
            secret: None,
        });
        Ok(session)
    }
    fn capabilities(&self) -> CapabilitiesPayload {
        let mut caps = CapabilitiesPayload::from_node_role(NodeRole::Leaf);
        caps.flags |= cap_flags::NO_DHT_SERVICE;
        if self.delegation.is_some() {
            caps.flags |= cap_flags::SUPPORTS_SOVEREIGN_IDENTITY;
            caps.extra_flags3 |= cap_extra_flags3::SUPPORTS_SESSION_IDENTITY_PROOF;
        }
        caps
    }
    fn control(&mut self, msg: ControlMsg) -> Result<Vec<u8>, JsError> {
        let h = FrameHeader::new(FrameFamily::Control as u8, msg as u16);
        let mut pad = [0; 97];
        getrandom::getrandom(&mut pad).map_err(|_| invalid())?;
        let data = &pad[1..=1 + (pad[0] as usize % 96)];
        self.seal(h, data)
    }
    fn seal(&mut self, mut h: FrameHeader, data: &[u8]) -> Result<Vec<u8>, JsError> {
        let (tx, _) = self.ciphers.as_mut().ok_or_else(invalid)?;
        h.body_len = (data.len() + AEAD_OVERHEAD) as u32;
        let mut out = encode_header(&h).to_vec();
        out.extend(tx.seal(data, &frame_aad(&h)).map_err(|_| invalid())?);
        Ok(out)
    }
    fn advance(&mut self, msg: SessionMsg, b: &[u8], now: u64) -> Result<Vec<u8>, JsError> {
        let algo = SignatureAlgorithm::Ed25519.wire_byte();
        match msg {
            SessionMsg::Hello => {
                let h = HelloPayload::decode(b).map_err(|_| invalid())?;
                if h.node_id != self.pin || h.ovl1_major != VERSION as u16 {
                    return Err(invalid());
                }
                // A private network presents an admission certificate. Verify it
                // against the CONFIGURED owner key and network, and require that
                // it names this peer. Without configuration there is no authority
                // to check against, so it is refused rather than waved through.
                if let Some(blob) = &h.membership_cert_blob {
                    let Some((network, algo, owner)) = &self.admission else {
                        return Err(invalid());
                    };
                    let now = web_time::SystemTime::now()
                        .duration_since(web_time::UNIX_EPOCH)
                        .map_err(|_| invalid())?
                        .as_secs();
                    if crate::admission::verify_admission(
                        blob, network, *algo, owner, &h.node_id, now,
                    ) != crate::admission::Admission::Admitted
                    {
                        return Err(invalid());
                    }
                }
                Ok(IdentityPayload {
                    algo,
                    public_key: self.signer.verifying_key().to_bytes().to_vec(),
                    node_id: self.local,
                    // This probe does not claim a mined identity.
                    nonce: b"AAAAAA==".to_vec(),
                    // Advertise the mailbox ML-KEM key when a delegation exists,
                    // so the peer can cache a post-quantum key for this browser
                    // (native peer_handshake.rs reads this field). It is an
                    // UNATTESTED attach key on their side, not a certificate.
                    mlkem_pubkey: self
                        .delegation
                        .as_ref()
                        .map(|a| a.direct.borrow().mlkem_ek()),
                }
                .encode())
            }
            SessionMsg::Identity => {
                let id = IdentityPayload::decode(b).map_err(|_| invalid())?;
                if id.algo != algo
                    || id.node_id != self.pin
                    || *blake3::hash(&id.public_key).as_bytes() != self.pin
                {
                    return Err(invalid());
                }
                self.verifier = Some(
                    VerifyingKey::from_bytes(
                        id.public_key.as_slice().try_into().map_err(|_| invalid())?,
                    )
                    .map_err(|_| invalid())?,
                );
                Ok(self.capabilities().encode().to_vec())
            }
            SessionMsg::Capabilities => {
                let remote = CapabilitiesPayload::decode(b).map_err(|_| invalid())?;
                if self.delegation.is_some()
                    && !self
                        .capabilities()
                        .session_identity_proof_negotiated(&remote)
                {
                    return Err(invalid());
                }
                let kp = generate_ephemeral();
                let pk = kp.public_key;
                self.kx = Some(kp);
                Ok(KeyAgreementPayload {
                    algo: 1,
                    ephemeral_pubkey: pk.to_vec(),
                    ephemeral_sig: self.signer.sign(&pk).to_bytes().to_vec(),
                }
                .encode())
            }
            SessionMsg::KeyAgreement => {
                let ka = KeyAgreementPayload::decode(b).map_err(|_| invalid())?;
                if ka.algo != 1 {
                    return Err(invalid());
                }
                let pk = ka
                    .ephemeral_pubkey
                    .as_slice()
                    .try_into()
                    .map_err(|_| invalid())?;
                let sig = Signature::from_slice(&ka.ephemeral_sig).map_err(|_| invalid())?;
                self.verifier
                    .as_ref()
                    .ok_or_else(invalid)?
                    .verify_strict(&ka.ephemeral_pubkey, &sig)
                    .map_err(|_| invalid())?;
                let pair = self.kx.take().ok_or_else(invalid)?;
                let ours = pair.public_key;
                let secret = compute_shared_secret(pair, pk).map_err(|_| invalid())?;
                if let Some(auth) = self.delegation.as_mut() {
                    auth.challenge = session_identity_proof_challenge(pk, &ours);
                    auth.secret = Some(secret);
                    auth.proof.ephemeral_x25519_pk = session_identity_proof_challenge(&ours, pk);
                    auth.proof.ephemeral_sig = self
                        .signer
                        .sign(&auth.proof.ephemeral_signing_message())
                        .to_bytes()
                        .to_vec();
                    return Ok(auth.proof.encode());
                }
                self.confirm(&secret)
            }
            SessionMsg::IdentityProof => {
                let auth = self.delegation.as_mut().ok_or_else(invalid)?;
                let proof = IdentityProof::decode(b).map_err(|_| invalid())?;
                // This initial path admits a pinned, self-certifying peer whose
                // MASTER is Ed25519 or an Ed25519+Falcon hybrid. The device key
                // stays Ed25519. Never promote another master for that pin: the
                // node id must still be the blake3 of the master key presented,
                // so a hybrid peer is admitted only under its own hybrid pin.
                let master_ok = matches!(
                    proof.master_algo,
                    ALGO_ED25519
                        | veil_proto::identity_document::ALGO_ED25519_FALCON512_HYBRID
                        | veil_proto::identity_document::ALGO_ED25519_FALCON1024_HYBRID
                );
                if proof.node_id != self.pin
                    || compute_node_id(&proof.master_pubkey) != self.pin
                    || proof.identity_algo != ALGO_ED25519
                    || !master_ok
                    || proof.ephemeral_x25519_pk != auth.challenge
                    || proof.freshness_hour != 0
                    || proof.proof_valid_until_unix != 0
                    || proof.key_valid_from_unix > now
                    || proof.key_valid_until_unix <= now
                    || !(auth.proof.key_valid_from_unix..auth.proof.key_valid_until_unix).contains(&now)
                    || proof.key_valid_until_unix - proof.key_valid_from_unix
                        > MAX_FRESHNESS_WINDOW_SECS
                    || compute_node_id(&proof.identity_pubkey) != proof.device_id
                {
                    return Err(invalid());
                }
                let msg = certify_message(
                    &proof.node_id,
                    proof.identity_algo,
                    &proof.identity_pubkey,
                    &proof.device_id,
                    proof.key_valid_from_unix,
                    proof.key_valid_until_unix,
                );
                // The master certificate is verified by the same dispatcher the
                // native side uses, so a hybrid signature is checked in BOTH
                // halves rather than by the Ed25519 prefix alone. On wasm this
                // reaches verify_web_hybrid; a bare Ed25519 check here would
                // accept a hybrid proof whose Falcon half was never examined.
                veil_identity::verify::verify_sig_raw(
                    proof.master_algo,
                    &proof.master_pubkey,
                    &msg,
                    &proof.master_sig,
                )
                .map_err(|_| invalid())?;
                verify(
                    &proof.identity_pubkey,
                    &proof.ephemeral_signing_message(),
                    &proof.ephemeral_sig,
                )?;
                let secret = auth.secret.take().ok_or_else(invalid)?;
                self.confirm(&secret)
            }
            SessionMsg::SessionConfirm => {
                let remote = SessionConfirmPayload::decode(b).map_err(|_| invalid())?;
                let expected = self.expected.take().ok_or_else(invalid)?;
                if !bool::from(
                    remote.mac.ct_eq(&expected.mac) & remote.session_id.ct_eq(&expected.session_id),
                ) {
                    return Err(invalid());
                }
                Ok(AttachPayload {
                    role: NodeRole::Leaf.to_role_bits(),
                    realm_id: 0,
                    attach_epoch: 0,
                    mailbox_preference_count: 0,
                    gateway_preference_count: 0,
                    flags: 0,
                }
                .encode()
                .to_vec())
            }
            SessionMsg::Attach => {
                AttachPayload::decode(b).map_err(|_| invalid())?;
                Ok(vec![])
            }
            _ => Err(invalid()),
        }
    }
    fn confirm(&mut self, secret: &[u8; 32]) -> Result<Vec<u8>, JsError> {
        let keys = derive_session_keys(secret, &self.local, &self.pin);
        self.ciphers = Some((
            SessionCipher::new(&keys.tx_key, true),
            SessionCipher::new(&keys.rx_key, true),
        ));
        let mut hashes = [
            *self.tx.finalize().as_bytes(),
            *self.rx.finalize().as_bytes(),
        ];
        hashes.sort();
        let mut composite = blake3::Hasher::new();
        composite
            .update(b"ovl1-handshake-transcript-composite-v1")
            .update(&hashes[0])
            .update(&hashes[1]);
        let mac = compute_confirm_mac(
            secret,
            self.local,
            self.pin,
            composite.finalize().as_bytes(),
        );
        let confirm = SessionConfirmPayload {
            session_id: keys.session_id,
            mac,
        };
        let data = confirm.encode().to_vec();
        self.expected = Some(confirm);
        Ok(data)
    }
}
pub(crate) fn verify(pk: &[u8], msg: &[u8], sig: &[u8]) -> Result<(), JsError> {
    let key =
        VerifyingKey::from_bytes(pk.try_into().map_err(|_| invalid())?).map_err(|_| invalid())?;
    let sig = Signature::from_slice(sig).map_err(|_| invalid())?;
    key.verify_strict(msg, &sig).map_err(|_| invalid())
}

// A record is scoped to a local device and a remote identity. The history and ratchet advance
// together. Only authenticated ciphertext crosses the storage boundary.
use chacha20poly1305::{
    XChaCha20Poly1305, XNonce,
    aead::{Aead, KeyInit, Payload},
};
use veil_e2e::ratchet::ConversationKey;
const MAX_HISTORY: usize = 1024 * 1024;
const MAX_RECORD: usize = 8 * 1024 * 1024;

impl Probe {
    fn storage(&self, now: u64) -> Result<(ConversationKey, Zeroizing<[u8; 32]>), JsError> {
        let auth = self.delegation.as_ref().ok_or_else(invalid)?;
        let (node, _) = self
            .current_contact()
            .and_then(|c| c.devices(now))
            .ok_or_else(invalid)?;
        let key = ConversationKey {
            local_instance_id: auth.proof.device_id[..16]
                .try_into()
                .map_err(|_| invalid())?,
            peer_node_id: node,
            peer_instance_id: self
                .current_contact()
                .map(|c| c.storage_anchor)
                .ok_or_else(invalid)?,
        };
        let local = Zeroizing::new(blake3::derive_key(
            "xveil/browser/conversation/v1",
            self.signer.as_bytes(),
        ));
        Ok((key, local))
    }
}

#[wasm_bindgen]
impl Probe {
    pub fn history_slot(&self, now: u64) -> Result<String, JsError> {
        let (key, secret) = self.storage(now)?;
        Ok(blake3::keyed_hash(&secret, &key.storage_key())
            .to_hex()
            .to_string())
    }

    // Older builds stored a dialogue under the remote device. This
    // affects local encryption only, never the list of authorized recipients.
    pub fn legacy_devices(&self) -> String {
        self.current_contact()
            .into_iter()
            .flat_map(|c| c.legacy_devices())
            .map(|id| blake3::Hash::from_bytes(id).to_hex().to_string())
            .collect::<Vec<_>>()
            .join(",")
    }

    pub fn use_archive_anchor(&mut self, device: &str) -> Result<(), JsError> {
        let id = blake3::Hash::from_hex(device).map_err(|_| invalid())?;
        let contact = self
            .verified
            .get_mut(&self.selected.ok_or_else(invalid)?)
            .ok_or_else(invalid)?;
        contact.storage_anchor.copy_from_slice(&id.as_bytes()[..16]);
        Ok(())
    }

    // File keys are isolated from the ratchet checkpoint, other conversations
    // and other content IDs. Only the encrypted record goes to IndexedDB.
    pub fn file_record(
        &self,
        cid: &str,
        data: &[u8],
        seal: bool,
        now: u64,
    ) -> Result<Vec<u8>, JsError> {
        if cid.len() != 36 || !cid.bytes().all(|b| b.is_ascii_hexdigit() || b == 45) {
            return Err(invalid());
        }
        let (key, secret) = self.storage(now)?;
        let mut h = blake3::Hasher::new_keyed(&secret);
        h.update(b"xveil/browser/attachment/v1")
            .update(&key.storage_key())
            .update(cid.as_bytes());
        let file_key = Zeroizing::new(*h.finalize().as_bytes());
        let cipher = XChaCha20Poly1305::new((&*file_key).into());
        const LIMIT: usize = 16 * 1024 * 1024;
        if seal {
            if !(1..=LIMIT).contains(&data.len()) {
                return Err(invalid());
            }
            let mut out = vec![0; 24];
            getrandom::getrandom(&mut out).map_err(|_| invalid())?;
            let body = cipher
                .encrypt(XNonce::from_slice(&out), data)
                .map_err(|_| invalid())?;
            out.extend(body);
            Ok(out)
        } else {
            if !(41..=LIMIT + 40).contains(&data.len()) {
                return Err(invalid());
            }
            cipher
                .decrypt(XNonce::from_slice(&data[..24]), &data[24..])
                .map_err(|_| invalid())
        }
    }

    pub fn checkpoint(&self, history: String, now: u64) -> Result<Vec<u8>, JsError> {
        let history = Zeroizing::new(history);
        let (key, secret) = self.storage(now)?;
        let store = &self.delegation.as_ref().ok_or_else(invalid)?.direct.borrow().store;
        let peers = self
            .current_contact()
            .and_then(|c| c.devices(now))
            .ok_or_else(invalid)?
            .1;
        let state = export_states(store, key, peers).ok_or_else(invalid)?;
        if history.len() > MAX_HISTORY || history.len() + state.len() + 44 > MAX_RECORD {
            return Err(invalid());
        }
        let mut data = Zeroizing::new(Vec::with_capacity(4 + state.len() + history.len()));
        data.extend_from_slice(&(state.len() as u32).to_be_bytes());
        data.extend_from_slice(&state);
        data.extend_from_slice(history.as_bytes());
        let mut record = vec![0; 24];
        getrandom::getrandom(&mut record).map_err(|_| invalid())?;
        let cipher = XChaCha20Poly1305::new((&*secret).into());
        let body = cipher
            .encrypt(
                XNonce::from_slice(&record),
                Payload {
                    msg: &data,
                    aad: &key.storage_key(),
                },
            )
            .map_err(|_| invalid())?;
        record.extend(body);
        Ok(record)
    }

    pub fn resume_history(&self, record: &[u8], now: u64) -> Result<String, JsError> {
        if !(44..=MAX_RECORD).contains(&record.len()) {
            return Err(invalid());
        }
        let (key, secret) = self.storage(now)?;
        let cipher = XChaCha20Poly1305::new((&*secret).into());
        let data = Zeroizing::new(
            cipher
                .decrypt(
                    XNonce::from_slice(&record[..24]),
                    Payload {
                        msg: &record[24..],
                        aad: &key.storage_key(),
                    },
                )
                .map_err(|_| invalid())?,
        );
        let len = u32::from_be_bytes(data[..4].try_into().map_err(|_| invalid())?) as usize;
        let end = 4usize.checked_add(len).ok_or_else(invalid)?;
        let history = data
            .get(end..)
            .filter(|s| s.len() <= MAX_HISTORY)
            .ok_or_else(invalid)?;
        let text = std::str::from_utf8(history).map_err(|_| invalid())?;
        let store = &self.delegation.as_ref().ok_or_else(invalid)?.direct.borrow().store;
        let peers = self
            .current_contact()
            .and_then(|c| c.devices(now))
            .ok_or_else(invalid)?
            .1;
        import_states(store, key, peers, &data[4..end], now).ok_or_else(invalid)?;
        Ok(text.to_owned())
    }
}

// One CAS-protected record per chat, including each independent device chain.
// The first version stored a single unframed entry for the original device.
const MULTI: &[u8] = b"XVRS2";
fn export_states(
    store: &veil_e2e::ratchet::RatchetStore,
    base: ConversationKey,
    devices: &[veil_identity::mlkem_fanout::VerifiedMlkemCert],
) -> Option<Zeroizing<Vec<u8>>> {
    let mut out = Zeroizing::new(MULTI.to_vec());
    for peer in devices {
        let key = ConversationKey {
            peer_instance_id: peer.instance_id,
            ..base
        };
        if let Some(state) = store.export(&key) {
            if state.len() + 20 + out.len() > MAX_RECORD {
                return None;
            }
            out.extend_from_slice(&peer.instance_id);
            out.extend_from_slice(&(state.len() as u32).to_be_bytes());
            out.extend_from_slice(&state);
        }
    }
    (out.len() > MULTI.len()).then_some(out)
}

fn import_states(
    store: &veil_e2e::ratchet::RatchetStore,
    base: ConversationKey,
    devices: &[veil_identity::mlkem_fanout::VerifiedMlkemCert],
    bytes: &[u8],
    now: u64,
) -> Option<()> {
    let mut states = std::collections::BTreeMap::new();
    if let Some(mut buf) = bytes.strip_prefix(MULTI) {
        while !buf.is_empty() {
            if states.len() >= veil_identity::mlkem_fanout::MAX_FANOUT_CERTS {
                return None;
            }
            let id: [u8; 16] = buf.get(..16)?.try_into().ok()?;
            let len = u32::from_be_bytes(buf.get(16..20)?.try_into().ok()?) as usize;
            let (entry, rest) = buf.get(20..)?.split_at_checked(len)?;
            if entry.is_empty() || states.insert(id, entry).is_some() {
                return None;
            }
            buf = rest;
        }
    } else {
        states.insert(base.peer_instance_id, bytes);
    }
    if states.is_empty() {
        return None;
    }
    for peer in devices {
        let key = ConversationKey {
            peer_instance_id: peer.instance_id,
            ..base
        };
        if let Some(entry) = states.get(&peer.instance_id) {
            store.import(&key, entry, now).ok()?;
        }
    }
    Some(())
}

#[cfg(test)]
pub(crate) mod tests;
