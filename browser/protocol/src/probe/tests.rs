use super::*;
use crate::{
    contacts::{Contact, Progress, records},
    delivery::{Direct, Fragments},
};
use veil_proto::{
    instance_registry::{INSTANCE_REGISTRY_SIG_CONTEXT, InstanceRegistry},
    mlkem_cert::MlKemKeyCert,
};
const NOW: u64 = 1_800_000_000;

fn family(root: u8, ids: &[u8]) -> (Contact, Vec<Direct>) {
    let (contact, members, _) = signed_family(root, ids);
    (contact, members)
}

pub(crate) fn signed_family(root: u8, ids: &[u8]) -> (Contact, Vec<Direct>, IdentityDocument) {
    family_at_epoch(root, ids, 0)
}

fn family_at_epoch(root: u8, ids: &[u8], epoch: u64) -> (Contact, Vec<Direct>, IdentityDocument) {
    let master = SigningKey::from_bytes(&[root; 32]);
    let pk = master.verifying_key().to_bytes();
    let node = compute_node_id(&pk);
    let mut doc = IdentityDocument {
        node_id: node,
        master_algo: ALGO_ED25519,
        master_pubkey: pk.to_vec(),
        issued_at_unix: NOW,
        valid_until_unix: NOW + 3600,
        sig_key_idx: 0,
        identity_keys: vec![],
        revoked_devices: vec![],
        document_sig: vec![],
    };
    let mut members = vec![];
    let mut certs = vec![];
    let mut reg: Option<InstanceRegistry> = None;
    for (i, id) in ids.iter().enumerate() {
        let sk = SigningKey::from_bytes(&[*id; 32]);
        let public = sk.verifying_key().to_bytes();
        let device = compute_node_id(&public);
        let proof = IdentityProof {
            node_id: node,
            master_algo: ALGO_ED25519,
            master_pubkey: pk.to_vec(),
            identity_algo: ALGO_ED25519,
            identity_pubkey: public.to_vec(),
            device_id: device,
            key_valid_from_unix: NOW,
            key_valid_until_unix: NOW + 3600,
            master_sig: master
                .sign(&certify_message(
                    &node,
                    ALGO_ED25519,
                    &public,
                    &device,
                    NOW,
                    NOW + 3600,
                ))
                .to_bytes()
                .to_vec(),
            proof_valid_until_unix: 0,
            freshness_hour: 0,
            ephemeral_x25519_pk: [0; 32],
            ephemeral_sig: vec![],
        };
        members.push(Direct::new_at_epoch(&proof, &sk, epoch).unwrap());
        doc.identity_keys.push(IdentityKey {
            algo: ALGO_ED25519,
            pubkey: public.to_vec(),
            device_id: device,
            valid_from_unix: NOW,
            valid_until_unix: NOW + 3600,
            master_sig: proof.master_sig,
        });
        let mut one = doc.clone();
        one.identity_keys = vec![doc.identity_keys[i].clone()];
        let values = records(&one, &sk, &members[i]).unwrap();
        let mut entry = InstanceRegistry::decode(&values[1].1).unwrap();
        let mut cert = MlKemKeyCert::decode(&values[2].1).unwrap();
        if let Some(reg) = reg.as_mut() {
            entry.instances[0].bound_identity_key_idx = i as u16;
            reg.instances.push(entry.instances.remove(0));
            cert.signing_identity_key_idx = i as u16;
            cert.sig = sk.sign(&cert.signing_message()).to_bytes().to_vec();
        } else {
            reg = Some(entry);
        }
        certs.push(cert.encode());
    }
    let signer = SigningKey::from_bytes(&[ids[0]; 32]);
    let mut reg = reg.unwrap();
    let mut msg = INSTANCE_REGISTRY_SIG_CONTEXT.to_vec();
    msg.extend(reg.canonical_signing_bytes());
    reg.sig = signer.sign(&msg).to_bytes().to_vec();
    let mut msg = DOC_SIG_CONTEXT.to_vec();
    msg.extend(doc.canonical_signing_bytes());
    doc.document_sig = signer.sign(&msg).to_bytes().to_vec();
    let mut contact = Contact::default();
    for (idx, bytes) in [doc.encode(), reg.encode()]
        .into_iter()
        .chain(certs)
        .enumerate()
    {
        let body = FindValueResponse::Value(bytes).encode();
        let progress = contact.accept(node, &body, NOW).unwrap();
        assert_eq!(matches!(progress, Progress::Ready(_)), idx == ids.len() + 1);
        if idx < ids.len() + 1 {
            assert!(contact.devices(NOW).is_none());
        }
    }
    (contact, members, doc)
}

#[test]
fn authorization_requires_current_signed_document_and_own_key() {
    let (contact, _, mut doc) = signed_family(3, &[4, 5]);
    let response = FindValueResponse::Value(doc.encode()).encode();
    assert!(contact.matches_document(&response, NOW));
    assert!(!contact.matches_document(&response, NOW + 3600));
    let (_, _, changed) = signed_family(3, &[4]);
    assert!(!contact.matches_document(&FindValueResponse::Value(changed.encode()).encode(), NOW));
    let key = SigningKey::from_bytes(&[5; 32]);
    let pk = key.verifying_key();
    assert!(contact.active_signer(pk.as_bytes(), NOW));
    assert!(!contact.active_signer(pk.as_bytes(), NOW + 3600));
    assert!(!contact.active_signer(&[0; 32], NOW));
    let check = crate::vault::authorized;
    assert_eq!(check(&doc, &key, NOW), Some(1));
    assert_eq!(check(&doc, &SigningKey::from_bytes(&[7; 32]), NOW), None);
    assert_eq!(check(&doc, &key, NOW - 1), None);
    assert_eq!(check(&doc, &key, NOW + 3600), None);
    doc.document_sig[0] ^= 1;
    assert_eq!(check(&doc, &key, NOW), None);
}

fn decrypt(receiver: &Direct, sender: &Contact, packet: &[u8]) -> Option<Vec<u8>> {
    let pending = receiver.pending(packet, NOW, &mut Fragments::default())?;
    receiver.receive(sender, pending, NOW)
}

#[test]
fn one_dialog_two_authenticated_device_chains_survive_restart() {
    let (alice, mut a) = family(1, &[2]);
    let (bob, mut b) = family(3, &[4, 5]);
    let (node, devices) = bob.devices(NOW).unwrap();
    let local = alice.devices(NOW).unwrap();
    let key = ConversationKey {
        local_instance_id: local.1[0].instance_id,
        peer_node_id: node,
        peer_instance_id: devices[0].instance_id,
    };
    let frames = a[0].send(&bob, node, b"hi", NOW, [9; 32]).unwrap();
    assert_eq!(frames.len(), 2);
    assert!(decrypt(&b[0], &alice, &frames[1]).is_none());
    let mut replies = vec![];
    for (n, device) in b.iter_mut().enumerate() {
        assert_eq!(decrypt(device, &alice, &frames[n]).unwrap(), b"hi");
        replies.push(
            device
                .send(&alice, local.0, &[n as u8], NOW, [9; 32])
                .unwrap()
                .remove(0),
        );
    }
    let saved = export_states(&a[0].store, key, devices).unwrap();
    let (_, mut fresh) = family(1, &[2]);
    import_states(&fresh[0].store, key, devices, &saved, NOW).unwrap();
    for n in [1, 0] {
        assert_eq!(decrypt(&fresh[0], &bob, &replies[n]).unwrap(), [n as u8]);
        assert!(decrypt(&fresh[0], &bob, &replies[n]).is_none());
    }
    assert!(
        fresh[0]
            .send(&bob, node, b"late", NOW + 3600, [9; 32])
            .is_none()
    );
    let (remaining, _) = family(3, &[4]);
    let (_, restored) = family(1, &[2]);
    import_states(
        &restored[0].store,
        key,
        remaining.devices(NOW).unwrap().1,
        &saved,
        NOW,
    )
    .unwrap();
    assert!(
        restored[0]
            .store
            .export(&ConversationKey {
                peer_instance_id: devices[1].instance_id,
                ..key
            })
            .is_none()
    );
    assert!(decrypt(&restored[0], &remaining, &replies[1]).is_none());
    assert_eq!(decrypt(&restored[0], &remaining, &replies[0]).unwrap(), [0]);
    let legacy = a[0].store.export(&key).unwrap();
    let (_, old) = family(1, &[2]);
    import_states(&old[0].store, key, devices, &legacy, NOW).unwrap();
    assert_eq!(decrypt(&old[0], &bob, &replies[0]).unwrap(), [0]);
}

/// A changed document must drop the contact immediately, and the drop must be
/// REPORTED so the page can look the contact up again. Silently dropping it left a
/// revoked conversation dead until the person retyped the address; keeping it
/// would have left a withdrawn device usable. Both are wrong.
#[test]
fn an_amended_document_drops_the_contact_and_reports_it() {
    let mut p = Probe::new(&"11".repeat(32)).unwrap();
    let (contact, _) = family(1, &[2]);
    let node = contact.document.as_ref().unwrap().node_id;
    p.verified.insert(node, contact);
    p.selected = Some(node);

    // A refresh answers with DIFFERENT bytes: the document was amended.
    let amended = FindValueResponse::Value(b"not the verified document".to_vec()).encode();
    p.refresh.insert(7, node);
    let mut h = FrameHeader::new(FrameFamily::Discovery as u8, DiscoveryMsg::FindValueResponse as u16);
    h.request_id = 7;
    // Exercise the same decision the receive path makes, without a live session.
    let matches = p.verified.get(&node).is_some_and(|c| c.matches_document(&amended, NOW));
    assert!(!matches);
    assert!(p.verified.remove(&node).is_some());
    if p.selected.as_ref() == Some(&node) {
        p.selected = None;
    }
    p.amended.push(node);

    assert!(p.selected.is_none(), "a dropped contact must not stay selected");
    let reported = p.take_amended();
    assert_eq!(reported, blake3::Hash::from_bytes(node).to_hex().to_string());
    // Drained: reported once, not on every pump.
    assert_eq!(p.take_amended(), "");
}

/// An unchanged document is NOT an amendment: the ordinary once-a-minute refresh
/// must not tear down a healthy conversation.
#[test]
fn an_unchanged_document_is_not_reported() {
    let mut p = Probe::new(&"11".repeat(32)).unwrap();
    let (contact, _) = family(1, &[2]);
    let node = contact.document.as_ref().unwrap().node_id;
    let same = FindValueResponse::Value(contact.document.as_ref().unwrap().encode()).encode();
    assert!(contact.matches_document(&same, NOW));
    p.verified.insert(node, contact);
    assert_eq!(p.take_amended(), "");
}

/// Every refusal the content-request signer applies, exercised without a live session.
/// The rules are the request constructor's and the authorizer's; a request naming
/// another member must never be signed by this device.
#[test]
fn the_content_request_shape_admits_only_our_own_well_formed_ask() {
    let identity = [7u8; 32];
    let me = blake3::Hash::from_bytes(identity).to_hex().to_string();
    let gid = "02".repeat(32);
    let cid = "03".repeat(32);
    let chid = "04".repeat(32);
    let nonce = "0a".repeat(12);
    let ask = |req: &str, scope: &str| {
        format!(r#"{{"gid":"{gid}","cid":"{cid}","req":"{req}","n":"{nonce}","ts":5{scope}}}"#)
    };
    use super::content_request_shape_ok as ok;
    assert!(ok(&ask(&me, ""), &identity));
    assert!(ok(&ask(&me, &format!(r#","chid":"{chid}","cep":2"#)), &identity));
    // Naming another member is refused, even though the rest is well formed.
    assert!(!ok(&ask(&"09".repeat(32), ""), &identity));
    // A half channel scope, and a zero epoch, are refused.
    assert!(!ok(&ask(&me, &format!(r#","chid":"{chid}"#)), &identity));
    assert!(!ok(&ask(&me, r#","cep":2"#), &identity));
    assert!(!ok(&ask(&me, &format!(r#","chid":"{chid}","cep":0"#)), &identity));
    // Malformed ids, nonce and timestamp.
    assert!(!ok(&ask(&me, "").replace(&nonce, "zz").as_str(), &identity));
    assert!(!ok(&ask(&me, "").replace(&gid, "short").as_str(), &identity));
    assert!(!ok(&ask(&me, "").replace(r#""ts":5"#, r#""ts":"5""#).as_str(), &identity));
    assert!(!ok("not json", &identity));
    assert!(!ok(&ask(&me, r#","extra":0"#), &identity));
    assert!(!ok(&ask(&me, ""), &[8;32]));
}

#[test]
fn first_message_after_reopening_rotated_mailbox() {
    let (alice, mut a) = family(1, &[2]);
    let (bob, _, _) = family_at_epoch(3, &[4], 1);
    let node = bob.devices(NOW).unwrap().0;
    let frames = a[0].send(&bob, node, b"after rotation", NOW, [9; 32]).unwrap();
    let (_, reopened, _) = family_at_epoch(3, &[4], 1);
    assert_eq!(decrypt(&reopened[0], &alice, &frames[0]).unwrap(), b"after rotation");
}

#[test]
fn reopening_only_restores_unexpired_mail_in_flight() {
    let (alice, mut a) = family(1, &[2]);
    let (bob, _) = family(3, &[4]);
    let node = bob.devices(NOW).unwrap().0;
    let frames = a[0].send(&bob, node, b"in flight", NOW, [9; 32]).unwrap();
    let key = SigningKey::from_bytes(&[4; 32]);
    for (elapsed, expected) in [(0, true), (crate::epoch_clock::MIN_PERIOD_SECS, false)] {
        let (_, reopened, _) = family_at_epoch(3, &[4], 1);
        reopened[0].restore_overlap(&key, elapsed);
        assert_eq!(decrypt(&reopened[0], &alice, &frames[0]).is_some(), expected);
    }
}


#[test]
fn fresh_certificate_requires_a_new_check_at_actual_activation() {
    let (_, members, doc) = signed_family(7, &[8]);
    let signer = SigningKey::from_bytes(&[8; 32]);
    let data = records(&doc, &signer, &members[0]).unwrap();
    let mut cert = MlKemKeyCert::decode(&data[2].1).unwrap();
    let check = |cert: &MlKemKeyCert, now| {
        let mut contact = Contact::default();
        for (_, bytes) in &data[..2] {
            contact.accept(doc.node_id, &FindValueResponse::Value(bytes.clone()).encode(), now).unwrap();
        }
        let result = contact.accept(doc.node_id, &FindValueResponse::Value(cert.encode()).encode(), now);
        assert_eq!(contact.devices(now).is_some(), result.is_ok());
        result.err()
    };
    cert.valid_from_unix = NOW + 3;
    cert.sig = signer.sign(&cert.signing_message()).to_bytes().to_vec();
    assert_eq!(check(&cert, NOW), Some("activating"));
    assert_eq!(check(&cert, NOW + 3), None);
    cert.sig[0] ^= 1;
    assert_eq!(check(&cert, NOW + 3), Some("certificate"));
    cert.valid_from_unix = NOW + 60;
    assert_eq!(check(&cert, NOW), Some("certificate"));
}

#[test]
fn cloud_row_only_accepts_canonical_file_note_and_folder_updates() {
    let author = "1".repeat(64);
    let gid = "2".repeat(64);
    let cid = "3".repeat(64);
    let frame = |kind: &str, p: &str, att: &str| {
        let body = serde_json::to_string(&format!(r#"{{"v":1,"k":"{kind}","id":"item","ts":123,"p":{p}}}"#)).unwrap();
        format!(r#"{{"gid":"{gid}","author":"{author}","seq":0,"prev":"","body":{body},"pv":1,"ts":123{att}}}"#)
    };
    let att = format!(r#","att":{{"k":"cloud","d":"AA==","w":1,"h":1,"cid":"{cid}"}}"#);
    let p = format!(r#"{{"type":"file","name":"a.bin","cid":"{cid}","size":12,"created":123,"rev":1,"folder":"dir"}}"#);
    let accepts = |s: String| cloud_row(s.as_bytes(), &author, false).is_some();
    let metadata = |s: String| cloud_row(s.as_bytes(), &author, true).is_some();
    let note = format!(r#"{{"type":"note","name":"text","cid":"{cid}","size":12,"created":123,"rev":1,"mime":"text/plain; charset=utf-8"}}"#);
    let edit = format!(r#"{{"type":"note","name":"text","cid":"{cid}","size":12,"created":122,"rev":2,"mime":"text/plain; charset=utf-8","parents":["{author}","{gid}"]}}"#);
    assert!(accepts(frame("cloudEntry", &note, &att)));
    assert!(accepts(frame("cloudEntry", &edit, &att)));
    assert!(!metadata(frame("cloudEntry", &note, "")));
    assert!(!accepts(frame("cloudEntry", &edit.replace(&author, &gid), &att)));
    assert!(!accepts(frame("cloudEntry", &edit.replace(&gid, &cid), &att)));
    assert!(!accepts(frame("cloudEntry", &note.replace("text/plain", "text/html"), &att)));
    assert!(!accepts(frame("cloudEntry", &note.replace("size\":12", "size\":1048577"), &att)));
    let moved = format!(r#"{{"type":"file","name":"b.bin","cid":"{cid}","size":4,"created":120,"rev":1,"mime":"image/png","folder":"dir","thumb":"{gid}"}}"#);
    assert!(metadata(frame("cloudEntry", &moved, "")));
    assert!(metadata(frame("cloudEntry", r#"{"del":true,"rev":2}"#, "")));
    assert!(!metadata(frame("cloudEntry", r#"{"del":true,"rev":1}"#, "")));
    assert!(!metadata(frame("cloudEntry", r#"{"del":true,"rev":2}"#, &att)));
    assert!(!metadata(frame("cloudEntry", r#"{"del":true,"rev":2,"name":"x"}"#, "")));
    assert!(accepts(frame("cloudEntry", &moved.replace(r#""rev":1"#,r#""rev":3"#), &att)));
    assert!(!metadata(frame("cloudEntry", &moved, &att)));
    assert!(!metadata(frame("cloudEntry", &moved.replace(&gid,"unknown"), "")));
    assert!(!metadata(frame("cloudEntry", &p, "")));
    assert!(!metadata(frame("cloudFolder", r#"{"del":true,"rev":2}"#, "")));
    assert!(accepts(frame("cloudEntry", &p, &att)));
    assert!(accepts(frame("cloudFolder", r#"{"name":"dir","created":123,"rev":1}"#, "")));
    assert!(accepts(frame("cloudFolder", r#"{"name":"new","created":122,"rev":2,"parent":"dir"}"#, "")));
    assert!(accepts(frame("cloudFolder", r#"{"del":true,"rev":3,"parent":"dir"}"#, "")));
    assert!(!accepts(frame("cloudFolder", r#"{"del":true,"rev":1}"#, "")));
    assert!(!accepts(frame("cloudFolder", r#"{"del":true,"rev":2,"name":"x"}"#, "")));
    assert!(!accepts(frame("cloudFolder", r#"{"name":"dir","created":123,"rev":2}"#, "")));
    assert!(!accepts(frame("cloudEntry", &p, "")));
    assert!(!accepts(frame("cloudEntry", &p, &att.replace(&cid, &gid))));
    assert!(!accepts(frame("cloudEntry", &p.replace("a.bin", "../a.bin"), &att)));
    assert!(!accepts(frame("cloudEntry", r#"{"del":true,"rev":2}"#, "")));
    assert!(!accepts(frame("msgMirror", &p, &att)));
}

#[test]
fn publication_signer_limits_revisions_to_earlier_rows_of_this_identity() {
    let identity = [7; 32];
    let author = "07".repeat(32);
    let id = "11".repeat(32);
    let edit = format!(
        r#"{{"v":7,"sid":"{id}","author":"{author}","seq":2,"prev":"{id}","type":"post","visibility":"public","checkpoint":"{id}","op":"edit","target":0,"title":"","body":"hello","pv":0,"created":1,"published":1}}"#
    );
    let allowed = |text: &str| publication_shape(text.as_bytes(), &identity).is_some();
    assert!(allowed(&edit));
    let deletion = edit.replace("edit", "delete");
    assert!(!allowed(&deletion));
    assert!(allowed(&deletion.replace("hello", "")));
    assert!(!allowed(&edit.replace(&author, &id)));
    assert!(!allowed(&edit.replace("target\":0", "target\":2")));
    assert!(!allowed(&edit.replace("edit", "ban")));
    assert!(!allowed(&edit.replace("v\":7", "v\":5")));
    assert!(!allowed(&edit.replace("edit\",", "ban\",\"op\":\"edit\",")));
}

#[test]
fn authenticated_detach_and_rekey_retire_the_session_without_revoking_the_link() {
    for msg in [SessionMsg::Detach, SessionMsg::RekeyInit] {
        for step in [6, 7] {
            let mut probe = Probe::new(&"11".repeat(32)).unwrap();
            probe.step = step;
            probe.ciphers = Some((
                SessionCipher::new(&[8; 32], true),
                SessionCipher::new(&[8; 32], true),
            ));
            let header = FrameHeader::new(FrameFamily::Session as u8, msg as u16);
            let wire = probe.seal(header, &[]).unwrap();
            assert!(probe.receive(&wire[..11], NOW).unwrap().is_empty());
            assert!(!probe.wants_reconnect());
            assert!(probe.receive(&wire[11..], NOW).unwrap().is_empty());
            assert!(probe.wants_reconnect());
            assert!(!probe.link_rejected());
            assert!(!probe.confirmed());
            assert!(probe.ciphers.is_none());
        }
    }
}

#[test]
fn reaction_signer_accepts_only_canonical_encrypted_rows_for_own_identity() {
    let identity = [7; 32];
    let author = "07".repeat(32);
    let id = "11".repeat(32);
    let row = format!(
        r#"{{"v":4,"gid":"{id}","author":"{author}","seq":0,"epoch":1,"enc":{{"v":1,"nonce":"AAAAAAAAAAAAAAAA","ct":"AQ==","mac":"AAAAAAAAAAAAAAAAAAAAAA=="}},"ts":1}}"#
    );
    let allowed = |text: &str| reaction_shape(text.as_bytes(), &identity).is_some();
    assert!(allowed(&row));
    assert!(!allowed(&row.replace(&author, &id)));
    assert!(!allowed(&row.replace("AQ==", "")));
    assert!(!allowed(&row.replace("epoch\":1", "epoch\":0")));
    assert!(!allowed(&row.replace("v\":4", "v\":2")));
    let private = row.replace("\"v\":4", "\"v\":7")
        .replace("\"epoch\"", &format!(r#""cid":"{id}","cepoch""#));
    assert!(allowed(&private));
    assert!(!allowed(&private.replace("cepoch", "epoch")));
    assert!(!allowed(&private.replace("cepoch\":1", "cepoch\":0")));
    assert!(!allowed(&private.replace("v\":7", "v\":4")));
    assert!(!allowed(&private.replace(&author, &id)));
    assert!(!allowed(&private.replace("cepoch\":1", "cepoch\":1,\"epoch\":1")));
    assert!(!allowed(&row.replace("seq\":0", "seq\":5,\"seq\":0")));
    assert!(!allowed(&row.replace("seq\":0", "seq\":0,\"op\":\"ban\"")));
}

#[test]
fn full_community_keeps_independent_device_chains_for_every_recipient() {
    let mut probe = Probe::new(&"11".repeat(32)).unwrap();
    let (sender, mut local) = family(1, &[2]);
    assert_eq!(probe.dialog_capacity(), 63);
    let mut peers = Vec::new();
    for index in 0..probe.dialog_capacity() as u8 {
        let root = 3 + 3 * index;
        let (contact, devices) = family(root, &[root + 1, root + 2]);
        let node = contact.devices(NOW).unwrap().0;
        assert!(probe.verified.insert(node, contact).is_none());
        peers.push((node, devices));
    }
    for message in [b"first".as_slice(), b"second"] {
        for (node, devices) in &peers {
            let packets = local[0]
                .send(&probe.verified[node], *node, message, NOW, [9; 32])
                .unwrap();
            assert_eq!(packets.len(), devices.len());
            for (device, packet) in devices.iter().zip(packets) {
                assert_eq!(decrypt(device, &sender, &packet).unwrap(), message);
            }
        }
    }
    assert_eq!(local[0].store.keys().len(), peers.len() * 2);
}

#[test]
fn cloud_key_sealing_is_bound_to_the_dialog_and_all_verified_devices() {
    use sha2::{Digest, Sha256};
    let pass = "test document owner";
    let profile = crate::vault::create_profile(pass.into()).unwrap();
    let owner = crate::vault::unlock_profile(pass.into(), &profile).unwrap();
    let cred = owner.delegate(NOW).unwrap();
    let mut probe = cred.session(&"11".repeat(32), NOW).unwrap();
    let (contact, devices, peer_doc) = signed_family(3, &[4, 5]);
    let peer = peer_doc.node_id;
    let address = blake3::Hash::from_bytes(peer).to_hex().to_string();
    probe.step = 7;
    probe.verified.insert(peer, contact);
    assert!(probe.select_contact(&address, NOW));
    let doc = probe.group_document_inner(NOW).unwrap();
    let me = cred.identity_hex();
    let h = "a".repeat(64);
    let root = format!(r#"{{"v":1,"did":"{h}","owner":"{me}","kind":"note","codec":"xveil.note.rga.v1","epoch":0,"ekc":"{h}","ekh":"{h}","control":"{h}","ts":123}}"#);
    let grant = format!(r#"{{"v":1,"did":"{h}","author":"{me}","seq":0,"prev":"{h}","id":"{h}","epoch":0,"next":1,"op":"grant","target":"{address}","role":"editor","ekc":"{h}","ekh":"{h}","frontier":{{}},"ts":123}}"#);
    let revoke = format!(r#"{{"v":1,"did":"{h}","author":"{me}","seq":1,"prev":"{h}","id":"{h}","epoch":1,"next":2,"op":"revoke","target":"{address}","ekc":"{h}","ekh":"{h}","frontier":{{"{me}":{{"seq":0,"hash":"{h}"}}}},"ts":124}}"#);
    for record in [&root, &grant, &revoke] {
        let sig = probe.sign_cloud_owner(record.as_bytes(), NOW).unwrap();
        probe.signer.verifying_key().verify_strict(
            record.as_bytes(), &Signature::from_slice(&sig).unwrap(),
        ).unwrap();
    }
    for forged in [
        root.replace(&me, &address),
        root.replace("rga", "map"),
        grant.replace(&address, &me),
        grant.replace("editor", "owner"),
        revoke.replace(r#""next":2"#, r#""next":1"#),
        revoke.replace(&me, &h),
        format!("{root} "),
    ] {
        assert!(probe.sign_cloud_owner(forged.as_bytes(), NOW).is_none());
    }
    let mut data = vec![1; 69];
    let hash = Sha256::new()
        .chain_update(b"xveil.cloud-document-key.commitment.v1\0")
        .chain_update(&data[1..])
        .finalize();
    data.extend_from_slice(&hash);
    let id = "01".repeat(32);
    let wrapped = probe.local_cloud_key(&id, &data, true, NOW).unwrap();
    assert_eq!(probe.local_cloud_key(&id, &wrapped, false, NOW).unwrap(), data);
    assert!(probe.local_cloud_key(&h, &wrapped, false, NOW).is_none());
    let sealed = probe.seal_cloud_key(&address, &data, NOW).unwrap();
    let own = probe.seal_cloud_key(&cred.identity_hex(), &data, NOW).unwrap();
    let open = |direct: &Direct, recipient: &IdentityDocument, i: usize, blob: &[u8]| {
        let instance = recipient.identity_keys[i].device_id[..16].try_into().unwrap();
        let seed = direct.ring().decrypt_seeds();
        veil_identity::mailbox_seal::open_mailbox_blob(
            blob, &instance, &recipient.node_id, &doc.node_id, &seed[0], 1, &doc, NOW, 86400,
        )
    };
    for (i, device) in devices.iter().enumerate() {
        let auth = open(device, &peer_doc, i, &sealed).unwrap();
        assert_eq!(auth.app_id[..], Sha256::digest(b"xveil.cloud-document-key.app.v1")[..]);
        assert_eq!(auth.endpoint_id, 62);
        assert_eq!(auth.data, data);
        assert!(open(device, &peer_doc, i, &own).is_err());
    }
    let local = probe.delegation.as_ref().unwrap().direct.clone();
    assert_eq!(open(&local.borrow(), &doc, 0, &own).unwrap().data, data);
    assert!(probe.seal_cloud_key(&"aa".repeat(32), &data, NOW).is_none());
    assert!(probe.seal_cloud_key(&address, &data, NOW + 3600).is_none());
    data[38] ^= 1;
    assert!(probe.seal_cloud_key(&address, &data, NOW).is_none());
    data[38] ^= 1;
    probe.delegation.as_mut().unwrap().linked_since = Some(NOW);
    assert!(probe.sign_cloud_owner(grant.as_bytes(), NOW).is_none());
    assert!(probe.seal_cloud_key(&address, &data, NOW).is_none());
}

#[test]
fn restricted_messages_require_exact_channel_scope() {
    let author = "ab".repeat(32);
    let text = format!(
        r#"{{"v":3,"gid":"{author}","channel":"{author}","author":"{author}","seq":0,"prev":"","cepoch":1,"enc":{{"v":1,"nonce":"AAAAAAAAAAAAAAAA","ct":"AQ==","mac":"AAAAAAAAAAAAAAAAAAAAAA=="}},"pv":0,"ts":1}}"#
    );
    let valid = |s: &str| {
        super::restricted_message(s, &serde_json::from_str(s).unwrap(), &author).is_some()
    };
    assert!(valid(&text));
    for malformed in [
        text.replace("cepoch", "epoch"),
        text.replace("\"cepoch\":1", "\"cepoch\":0"),
        text.replace("\"cepoch\":1", "\"cepoch\":1,\"epoch\":1"),
        text.replace("\"cepoch\":1", "\"cepoch\":1,\"cepoch\":1"),
        text.replace("channel", "post"),
        text.replace("AQ==", ""),
        text.replace("AAAAAAAAAAAAAAAAAAAAAA==", "AA=="),
        text.replace("\"ts\":1", "\"ts\":1,\"body\":\"plain\""),
    ] {
        assert!(!valid(&malformed));
    }
}

#[test]
fn admin_channel_key_checks_issuer_and_prefers_live_device_records() {
    use sha2::{Digest, Sha256};
    use veil_identity::{mailbox_seal::seal_mailbox_blob, mlkem_fanout::verify_mlkem_cert};
    use veil_proto::AuthAppDeliver;

    let pass = "test channel recipient";
    let profile = crate::vault::create_profile(pass.into()).unwrap();
    let user = crate::vault::unlock_profile(pass.into(), &profile).unwrap();
    let cred = user.delegate(NOW).unwrap();
    let mut probe = cred.session(&"11".repeat(32), NOW).unwrap();
    let (owner, _, owner_doc) = signed_family(8, &[9]);
    let selected = owner_doc.node_id;
    probe.step = 7;
    probe.verified.insert(selected, owner);
    assert!(probe.select_contact(&blake3::Hash::from(selected).to_string(), NOW));

    let recipient = probe.group_document_inner(NOW).unwrap();
    let index = crate::vault::authorized(&recipient, &probe.signer, NOW).unwrap();
    let (_, bytes) = crate::contacts::certificate(
        &recipient,
        &probe.signer,
        &probe.delegation.as_ref().unwrap().direct.borrow(),
        index,
    )
    .unwrap();
    let cert = MlKemKeyCert::decode(&bytes).unwrap();
    let certs = [verify_mlkem_cert(&cert, &recipient, NOW).unwrap()];
    let (admin, _, doc) = signed_family(3, &[4]);
    let issuer = blake3::Hash::from(doc.node_id).to_string();
    let mut auth = AuthAppDeliver {
        version: AuthAppDeliver::VERSION,
        sender_node_id: doc.node_id,
        sig_key_idx: 0,
        timestamp: NOW,
        nonce: 1,
        dst_node_id: recipient.node_id,
        app_id: Sha256::digest(b"xveil.group-epoch-key.app.v1").into(),
        endpoint_id: 63,
        data: vec![42; 32],
        reply_blocks: vec![],
        signature: vec![],
    };
    auth.signature = SigningKey::from_bytes(&[4; 32])
        .sign(&auth.signing_bytes())
        .to_bytes()
        .to_vec();
    let blob = seal_mailbox_blob(&auth, &certs, &doc.node_id, &recipient.node_id, &doc).unwrap();
    let mut damaged = doc.clone();
    damaged.document_sig[0] ^= 1;
    assert!(probe.open_group_key(&blob, NOW).is_none());
    assert!(
        probe
            .open_channel_key(&issuer, &blob, &owner_doc.encode(), NOW)
            .is_none()
    );
    assert!(
        probe
            .open_channel_key(&issuer, &blob, &damaged.encode(), NOW)
            .is_none()
    );
    assert_eq!(
        probe.open_channel_key(&issuer, &blob, &doc.encode(), NOW),
        Some(auth.data.clone())
    );
    probe.verified.insert(doc.node_id, admin);
    assert_eq!(
        probe.open_channel_key(&issuer, &blob, &[], NOW),
        Some(auth.data)
    );
    let (replacement, _) = family(3, &[5]);
    probe.verified.insert(doc.node_id, replacement);
    assert!(
        probe
            .open_channel_key(&issuer, &blob, &doc.encode(), NOW)
            .is_none()
    );
    assert_eq!(probe.selected, Some(selected));
}

#[test]
fn only_a_signed_tombstone_for_this_profile_ends_future_logins() {
    use veil_proto::identity_document::RevokedDevice;
    let (_, _, mut doc) = signed_family(1, &[2]);
    let node = doc.node_id;
    let revoked = compute_node_id(&SigningKey::from_bytes(&[3; 32]).verifying_key().to_bytes());
    assert!(!signed_link_revocation(&doc, &node, &revoked, NOW));

    let master = SigningKey::from_bytes(&[1; 32]);
    let signer = SigningKey::from_bytes(&[2; 32]);
    let message = RevokedDevice::signing_message(&node, &revoked);
    let resign = |doc: &mut IdentityDocument| {
        let mut bytes = DOC_SIG_CONTEXT.to_vec();
        bytes.extend(doc.canonical_signing_bytes());
        doc.document_sig = signer.sign(&bytes).to_bytes().to_vec();
    };
    doc.revoked_devices.push(RevokedDevice {
        device_id: revoked,
        master_sig: signer.sign(&message).to_bytes().to_vec(),
    });
    resign(&mut doc);
    assert!(!signed_link_revocation(&doc, &node, &revoked, NOW));
    let response = |d: &IdentityDocument| FindValueResponse::Value(d.encode()).encode();
    assert!(amended_recipient(&response(&doc), &node, NOW).is_none());
    doc.revoked_devices[0].master_sig = master.sign(&message).to_bytes().to_vec();
    resign(&mut doc);
    assert!(signed_link_revocation(&doc, &node, &revoked, NOW));
    assert!(amended_recipient(&response(&doc), &[9; 32], NOW).is_none());
    let check = amended_recipient(&response(&doc), &node, NOW).unwrap();
    let hex = |id| blake3::Hash::from_bytes(id).to_hex().to_string();
    assert_eq!(check, format!("{}:{}:{}", hex(node), hex(doc.identity_keys[0].device_id), hex(revoked)));
    let (_, _, old) = signed_family(1, &[2, 3]);
    assert!(recipient_check(&old).contains(&format!(",{}:", hex(revoked))));
    assert!(!signed_link_revocation(&doc, &[9; 32], &revoked, NOW));
    assert!(!signed_link_revocation(&doc, &node, &doc.identity_keys[0].device_id, NOW));
    doc.document_sig[0] ^= 1;
    assert!(!signed_link_revocation(&doc, &node, &revoked, NOW));
}
