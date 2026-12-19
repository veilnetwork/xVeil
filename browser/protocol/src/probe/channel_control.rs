use super::*;

fn hash(value: &str) -> Option<&str> {
    (value.len() == 64
        && value
            .bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b)))
    .then_some(value)
}

// Admit only the canonical v2 ordinary text channel and category schema. Membership,
// access controls and epoch changes are never signable through this API.
fn channel_shape(data: &[u8], identity: &[u8; 32]) -> Option<()> {
    if data.len() > 8192 {
        return None;
    }
    let v: serde_json::Value = serde_json::from_slice(data).ok()?;
    let gid = hash(v["gid"].as_str()?)?;
    let author = blake3::Hash::from(*identity).to_hex();
    let seq = v["seq"].as_u64()?;
    let prev = v["prev"].as_str()?;
    if seq >= 144 || (seq == 0) != prev.is_empty() {
        return None;
    }
    if seq != 0 {
        hash(prev)?;
    }
    let op = v["op"].as_str()?;
    if !matches!(op, "createChannel" | "updateChannel") {
        return None;
    }
    let c = &v["channel"];
    let cid = hash(c["cid"].as_str()?)?;
    let name = c["name"].as_str()?;
    let desc = c["desc"].as_str()?;
    if name.trim().is_empty()
        || name.encode_utf16().count() > 100
        || desc.encode_utf16().count() > 1024
    {
        return None;
    }
    let name = serde_json::to_string(name).ok()?;
    let desc = serde_json::to_string(desc).ok()?;
    let category = match c.get("category") {
        None => String::new(),
        Some(id) => format!(r#","category":"{}""#, hash(id.as_str()?)?),
    };
    let position = c["position"].as_i64()?;
    if !(-1000000..=1000000).contains(&position) {
        return None;
    }
    let default = c["default"].as_bool()?;
    let kind = c["kind"].as_str()?;
    match kind {
        "text" => (),
        "category" if !default && category.is_empty() => (),
        _ => return None,
    }
    let archived = c["archived"].as_bool()?;
    let history = c["history"].as_str()?;
    let since = match history {
        "since" => format!(r#","historySince":{}"#, c["historySince"].as_u64()?),
        "full" | "fromJoin" => String::new(),
        _ => return None,
    };
    let creator = hash(c["creator"].as_str()?)?;
    let created = c["createdAt"].as_u64()?;
    let seen = v["seen"].as_str()?;
    let (writer, index) = seen.split_once(':')?;
    hash(writer)?;
    if index.parse::<u64>().ok()?.to_string() != index {
        return None;
    }
    let pv = v["pv"].as_u64()?;
    let ts = v["ts"].as_u64()?;
    if ts == 0
        || ts > 9_007_199_254_740_991
        || (default && archived)
        || (op == "createChannel" && (creator != author.as_str() || archived || created != ts))
    {
        return None;
    }
    let expected = format!(
        r#"{{"v":2,"gid":"{gid}","author":"{author}","seq":{seq},"prev":"{prev}","op":"{op}","channel":{{"v":1,"sid":"{gid}","cid":"{cid}","kind":"{kind}","name":{name},"desc":{desc}{category},"position":{position},"default":{default},"archived":{archived},"history":"{history}"{since},"creator":"{creator}","createdAt":{created}}},"seen":"{seen}","pv":{pv},"ts":{ts}}}"#
    );
    (data == expected.as_bytes()).then_some(())
}

#[wasm_bindgen]
impl Probe {
    pub fn sign_channel_control(&self, data: &[u8], now: u64) -> Option<Vec<u8>> {
        if !self.direct_ready(now) || self.delegation.as_ref()?.linked_since.is_some() {
            return None;
        }
        channel_shape(data, &self.group_document_inner(now)?.node_id)?;
        Some(self.signer.sign(data).to_bytes().to_vec())
    }
}

#[test]
fn restricted_channel_control_signatures() {
    let id = [1u8; 32];
    let a = blake3::Hash::from(id).to_hex();
    let row = format!(
        r#"{{"v":2,"gid":"{a}","author":"{a}","seq":0,"prev":"","op":"createChannel","channel":{{"v":1,"sid":"{a}","cid":"{a}","kind":"text","name":"Новости","desc":"","position":1,"default":false,"archived":false,"history":"fromJoin","creator":"{a}","createdAt":7}},"seen":"{a}:1","pv":0,"ts":7}}"#
    );
    channel_shape(row.as_bytes(), &id).unwrap();
    channel_shape(
        row.replace("createChannel", "updateChannel").as_bytes(),
        &id,
    )
    .unwrap();
    assert!(channel_shape(row.as_bytes(), &[2; 32]).is_none());
    let folder = row.replace("text", "category");
    channel_shape(folder.as_bytes(), &id).unwrap();
    for bad in [
        folder.replace("false", "true"),
        folder.replace(r#""default":false"#, r#""default":true"#),
        folder.replace(r#""position""#, &format!(r#""category":"{a}","position""#)),
        row.replace("createChannel", "addMember"),
        row.replace("text", "voice"),
        row.replace("Новости", ""),
        row.replace("\"pv\":", "\"role\":\"admin\",\"pv\":"),
    ] {
        assert!(channel_shape(bad.as_bytes(), &id).is_none());
    }
}
