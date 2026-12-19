use super::*;
use sha2::{Digest, Sha256};

fn hash(text: &str) -> Option<&str> {
    (text.len() == 64
        && text
            .bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b)))
    .then_some(text)
}

fn reference(text: &str) -> Option<&str> {
    let (author, seq) = text.split_once(':')?;
    hash(author)?;
    (seq.parse::<u64>().ok()?.to_string() == seq).then_some(text)
}

// Only the text-only, pre-lifecycle schema exposed by the browser composer.
fn canonical(data: &[u8], id: &[u8; 32]) -> Option<()> {
    if data.len() > 8192 {
        return None;
    }
    let row: serde_json::Value = serde_json::from_slice(data).ok()?;
    let space = hash(row["space"].as_str()?)?;
    let post = reference(row["post"].as_str()?)?;
    let author = blake3::Hash::from(*id).to_hex();
    let seq = row["seq"].as_u64()?;
    let prev = row["prev"].as_str()?;
    if !prev.is_empty() {
        hash(prev)?;
    }
    let body = row["body"].as_str()?;
    let op = row["op"].as_str()?;
    let created = row["created"].as_u64()?;
    if seq >= 32
        || created == 0
        || created > 9_007_199_254_740_991
        || body.len() > 1024
        || (body.trim().is_empty() != (op == "delete"))
        || body.trim() != body
    {
        return None;
    }
    let mut target = String::new();
    let mut reply = String::new();
    match op {
        "create" => {
            if let Some(value) = row.get("replyTo") {
                let parent = reference(value.as_str()?)?;
                if parent == format!("{author}:{seq}") {
                    return None;
                }
                reply = format!(r#","replyTo":"{parent}""#);
            }
        }
        "edit" | "delete" => {
            let n = row["target"].as_u64()?;
            if n >= seq || prev.is_empty() {
                return None;
            }
            target = format!(r#","target":{n}"#);
        }
        _ => return None,
    }
    let body = serde_json::to_string(body).ok()?;
    let lifecycle = Sha256::digest(format!("xveil.space-post-lifecycle.genesis.v1|{space}"));
    let expected = format!(
        r#"{{"v":1,"kind":"xveil.space.public-comment","space":"{space}","post":"{post}","author":"{author}","seq":{seq},"prev":"{prev}","op":"{op}"{target},"body":{body}{reply},"lifecycle":"{lifecycle:x}","created":{created}}}"#
    );
    (expected.as_bytes() == data).then_some(())
}

#[wasm_bindgen]
impl Probe {
    pub fn sign_public_comment(&self, data: &[u8], now: u64) -> Option<Vec<u8>> {
        if !self.direct_ready(now) {
            return None;
        }
        canonical(data, &self.group_document_inner(now)?.node_id)?;
        Some(self.signer.sign(data).to_bytes().to_vec())
    }
}

#[test]
fn public_comment_rejects_wrong_author_scope_and_extra_fields() {
    let id = [1; 32];
    let a = blake3::Hash::from(id).to_hex();
    let lifecycle = Sha256::digest(format!("xveil.space-post-lifecycle.genesis.v1|{a}"));
    let valid = format!(
        r#"{{"v":1,"kind":"xveil.space.public-comment","space":"{a}","post":"{a}:0","author":"{a}","seq":1,"prev":"","op":"create","body":"hello","lifecycle":"{lifecycle:x}","created":1}}"#
    );
    canonical(valid.as_bytes(), &id).unwrap();
    assert!(canonical(valid.as_bytes(), &[2; 32]).is_none());
    for bad in [
        valid.replace("public-comment", "other"),
        valid.replace("hello", ""),
        valid.replace("create\",", "delete\","),
        valid.replace("1}", "1,\"target\":0}"),
        valid.replace(":0\"", ":00\""),
    ] {
        assert!(canonical(bad.as_bytes(), &id).is_none());
    }
}

fn canonical_reaction(data: &[u8], id: &[u8; 32]) -> Option<()> {
    if data.len() > 1024 {
        return None;
    }
    let row: serde_json::Value = serde_json::from_slice(data).ok()?;
    let space = hash(row["space"].as_str()?)?;
    let post = reference(row["post"].as_str()?)?;
    let author = blake3::Hash::from(*id).to_hex();
    let seq = row["seq"].as_u64()?;
    let prev = row["prev"].as_str()?;
    if !prev.is_empty() {
        hash(prev)?;
    }
    let created = row["created"].as_u64()?;
    let emoji = row["emoji"].as_str()?;
    if seq > 9_007_199_254_740_991
        || created == 0
        || created > 9_007_199_254_740_991
        || emoji.len() > 64
        || emoji.chars().any(char::is_control)
        || (emoji.is_empty() && prev.is_empty())
    {
        return None;
    }
    let emoji = serde_json::to_string(emoji).ok()?;
    let lifecycle = Sha256::digest(format!("xveil.space-post-lifecycle.genesis.v1|{space}"));
    let expected = format!(
        r#"{{"v":1,"kind":"xveil.space.public-reaction","space":"{space}","post":"{post}","author":"{author}","seq":{seq},"prev":"{prev}","emoji":{emoji},"lifecycle":"{lifecycle:x}","created":{created}}}"#
    );
    (expected.as_bytes() == data).then_some(())
}

#[wasm_bindgen]
impl Probe {
    pub fn sign_public_reaction(&self, data: &[u8], now: u64) -> Option<Vec<u8>> {
        if !self.direct_ready(now) {
            return None;
        }
        canonical_reaction(data, &self.group_document_inner(now)?.node_id)?;
        Some(self.signer.sign(data).to_bytes().to_vec())
    }
}

#[test]
fn public_reaction_only_signs_the_exact_scope_and_author() {
    let id = [2u8; 32];
    let a = blake3::Hash::from(id).to_hex();
    let lifecycle = Sha256::digest(format!("xveil.space-post-lifecycle.genesis.v1|{a}"));
    let valid = format!(
        r#"{{"v":1,"kind":"xveil.space.public-reaction","space":"{a}","post":"{a}:0","author":"{a}","seq":1,"prev":"","emoji":"👍","lifecycle":"{lifecycle:x}","created":1}}"#
    );
    canonical_reaction(valid.as_bytes(), &id).unwrap();
    assert!(canonical_reaction(valid.as_bytes(), &[3; 32]).is_none());
    for bad in [
        valid.replace("👍", ""),
        valid.replace("👍", &"👍".repeat(17)),
        valid.replace("public-reaction", "public-comment"),
        valid.replace(":0\"", ":00\""),
        valid.replace("1}", "1,\"extra\":2}"),
    ] {
        assert!(canonical_reaction(bad.as_bytes(), &id).is_none());
    }
}
