use super::*;
use sha2::{Digest, Sha256};
use veil_identity::{mailbox_seal::seal_mailbox_blob, mlkem_fanout::verify_mlkem_cert};
use veil_proto::{AuthAppDeliver, mlkem_cert::MlKemKeyCert};
use zeroize::Zeroize;

const APP: &[u8] = b"xveil.cloud-document-key.app.v1";
const COMMITMENT: &[u8] = b"xveil.cloud-document-key.commitment.v1\0";

#[wasm_bindgen]
impl Probe {
    /// The native document envelope carries a version, document id, epoch,
    /// epoch key and commitment. Never accept arbitrary application data,
    /// caller-supplied recipient keys or an identity outside this dialog.
    pub fn seal_cloud_key(&self, recipient: &str, data: &[u8], now: u64) -> Option<Vec<u8>> {
        if data.len() != 101 || data[0] != 1 || !self.direct_ready(now) {
            return None;
        }
        let expected = Sha256::new()
            .chain_update(COMMITMENT)
            .chain_update(&data[1..69])
            .finalize();
        if data[69..] != expected[..] {
            return None;
        }
        let delegation = self.delegation.as_ref()?;
        if delegation.linked_since.is_some() {
            return None;
        }
        let doc = self.group_document_inner(now)?;
        let index = crate::vault::authorized(&doc, &self.signer, now)?;
        let dst = *blake3::Hash::from_hex(recipient).ok()?.as_bytes();
        let own;
        let certs = if dst == doc.node_id {
            let (_, bytes) = crate::contacts::certificate(
                &doc,
                &self.signer,
                &delegation.direct.borrow(),
                index,
            )?;
            let cert = MlKemKeyCert::decode(&bytes).ok()?;
            own = [verify_mlkem_cert(&cert, &doc, now).ok()?];
            &own[..]
        } else {
            let (peer, certs) = self.current_contact()?.devices(now)?;
            if peer != dst {
                return None;
            }
            certs
        };
        let mut nonce = [0; 8];
        getrandom::getrandom(&mut nonce).ok()?;
        let mut auth = AuthAppDeliver {
            version: AuthAppDeliver::VERSION,
            sender_node_id: doc.node_id,
            sig_key_idx: index.try_into().ok()?,
            timestamp: now,
            nonce: u64::from_be_bytes(nonce),
            dst_node_id: dst,
            app_id: Sha256::digest(APP).into(),
            endpoint_id: 62,
            data: data.to_vec(),
            reply_blocks: Vec::new(),
            signature: Vec::new(),
        };
        let bytes = Zeroizing::new(auth.signing_bytes());
        auth.signature = self.signer.sign(&bytes).to_bytes().to_vec();
        let sealed = seal_mailbox_blob(&auth, certs, &doc.node_id, &dst, &doc);
        auth.data.zeroize();
        sealed.ok().filter(|blob| blob.len() <= 65536)
    }
}

fn hash(value: &serde_json::Value) -> Option<&str> {
    let text = value.as_str()?;
    (text.len() == 64
        && text
            .bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b)))
    .then_some(text)
}

// Restrict the signing operation to native root and ACL schemas, with the
// local identity as owner and only the selected peer as a possible grantee.
fn owner_record(data: &[u8], owner: &str, peer: &str) -> Option<()> {
    if data.len() > 2048 {
        return None;
    }
    let v: serde_json::Value = serde_json::from_slice(data).ok()?;
    let did = hash(&v["did"])?;
    let ekc = hash(&v["ekc"])?;
    let ekh = hash(&v["ekh"])?;
    let ts = v["ts"].as_u64()?;
    if !(1..=9_007_199_254_740_991).contains(&ts) {
        return None;
    }
    let canonical = if let Some(kind) = v["kind"].as_str() {
        let control = hash(&v["control"])?;
        let codec = match kind {
            "note" => "xveil.note.rga.v1",
            "taskList" => "xveil.tasks.map.v1",
            "calendar" => "xveil.calendar.map.v1",
            _ => return None,
        };
        format!(
            r#"{{"v":1,"did":"{did}","owner":"{owner}","kind":"{kind}","codec":"{codec}","epoch":0,"ekc":"{ekc}","ekh":"{ekh}","control":"{control}","ts":{ts}}}"#
        )
    } else {
        let epoch = v["epoch"].as_u64()?;
        if epoch >= u32::MAX as u64 {
            return None;
        }
        let next = epoch + 1;
        let prev = hash(&v["prev"])?;
        let id = hash(&v["id"])?;
        let op = v["op"].as_str()?;
        let role = match op {
            "grant" | "setRole" => match v["role"].as_str()? {
                "viewer" => r#","role":"viewer""#,
                "editor" => r#","role":"editor""#,
                _ => return None,
            },
            "revoke" => "",
            _ => return None,
        };
        let mut heads = Vec::new();
        let mut authors = [owner, peer];
        authors.sort();
        for author in authors {
            if let Some(head) = v["frontier"].as_object()?.get(author) {
                let seq = head["seq"].as_u64()?;
                if seq > 9_007_199_254_740_991 {
                    return None;
                }
                let digest = hash(&head["hash"])?;
                heads.push(format!(r#""{author}":{{"seq":{seq},"hash":"{digest}"}}"#));
            }
        }
        let frontier = heads.join(",");
        format!(
            r#"{{"v":1,"did":"{did}","author":"{owner}","seq":{epoch},"prev":"{prev}","id":"{id}","epoch":{epoch},"next":{next},"op":"{op}","target":"{peer}"{role},"ekc":"{ekc}","ekh":"{ekh}","frontier":{{{frontier}}},"ts":{ts}}}"#
        )
    };
    (data == canonical.as_bytes()).then_some(())
}

#[wasm_bindgen]
impl Probe {
    pub fn sign_cloud_owner(&self, data: &[u8], now: u64) -> Option<Vec<u8>> {
        if !self.direct_ready(now) || self.delegation.as_ref()?.linked_since.is_some() {
            return None;
        }
        let doc = self.group_document_inner(now)?;
        crate::vault::authorized(&doc, &self.signer, now)?;
        let owner = blake3::Hash::from(doc.node_id).to_hex();
        let peer = blake3::Hash::from(self.selected?).to_hex();
        owner_record(data, &owner, &peer)?;
        Some(self.signer.sign(data).to_bytes().to_vec())
    }
}

#[wasm_bindgen]
impl Probe {
    /// Keep a private local copy independent of the mailbox overlap period.
    /// This record stays in the encrypted dialog journal, outside wire frames.
    pub fn local_cloud_key(&self, did: &str, data: &[u8], seal: bool, now: u64) -> Option<Vec<u8>> {
        if !self.direct_ready(now) || self.delegation.as_ref()?.linked_since.is_some() {
            return None;
        }
        let doc = blake3::Hash::from_hex(did).ok()?;
        let (scope, secret) = self.storage(now).ok()?;
        let mut h = blake3::Hasher::new_keyed(&secret);
        h.update(b"xveil/browser/owned-document/v1")
            .update(&scope.storage_key())
            .update(doc.as_bytes());
        let key = Zeroizing::new(*h.finalize().as_bytes());
        let cipher = XChaCha20Poly1305::new((&*key).into());
        if seal {
            if data.len() != 101 || data[0] != 1 || data[1..33] != doc.as_bytes()[..] {
                return None;
            }
            let mut out = vec![0; 24];
            getrandom::getrandom(&mut out).ok()?;
            let body = cipher.encrypt(XNonce::from_slice(&out), data).ok()?;
            out.extend(body);
            Some(out)
        } else if data.len() == 141 {
            cipher
                .decrypt(XNonce::from_slice(&data[..24]), &data[24..])
                .ok()
        } else {
            None
        }
    }
}
