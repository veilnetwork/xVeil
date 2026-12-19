//! One lookup at a time, bounded by the native fanout limit. Keep the
//! verified keys inside WASM. A matching DHT slot alone is not authority.
use veil_crypto::{
    kex::{compute_shared_secret, generate_ephemeral},
    x3dh::PreparedEncapsulator,
};
use veil_identity::{
    mlkem_fanout::{MAX_FANOUT_CERTS, MlkemFanoutError, VerifiedMlkemCert, verify_mlkem_cert},
    verify::{authorize_device_key_at, verify_identity_document},
};
use veil_proto::{
    discovery::FindValueResponse,
    identity_document::{ALGO_ED25519, IdentityDocument},
    instance_registry::{INSTANCE_REGISTRY_SIG_CONTEXT, InstanceRegistry},
    mlkem_cert::MlKemKeyCert,
};

#[derive(Default)]
pub struct Contact {
    pub(crate) document: Option<IdentityDocument>,
    registry: Option<InstanceRegistry>,
    keys: Vec<VerifiedMlkemCert>,
    pub storage_anchor: [u8; 16],
}

pub enum Progress {
    Query([u8; 32]),
    Ready(String),
}

impl Contact {
    // Exact equality with the verified bytes is sufficient for a refresh.
    // Even a legitimately amended document requires a new registry lookup.
    pub fn matches_document(&self, body: &[u8], now: u64) -> bool {
        matches!(FindValueResponse::decode(body), Ok(FindValueResponse::Value(v))
            if self.document.as_ref().is_some_and(|doc| doc.encode() == v)
                && self.devices(now).is_some())
    }

    pub fn accept(
        &mut self,
        node: [u8; 32],
        body: &[u8],
        now: u64,
    ) -> Result<Progress, &'static str> {
        let bytes = match FindValueResponse::decode(body) {
            Ok(FindValueResponse::Nodes(_)) => {
                return Err(if self.document.is_none() {
                    "missing"
                } else {
                    "incomplete"
                });
            }
            Ok(FindValueResponse::Value(v)) => v,
            Err(_) => return Err("invalid"),
        };
        let Some(doc) = &self.document else {
            let doc = IdentityDocument::decode(&bytes).map_err(|_| "invalid")?;
            if doc.node_id != node {
                return Err("invalid");
            }
            if !supported(doc.master_algo) || doc.identity_keys.iter().any(|k| !supported(k.algo)) {
                return Err("unsupported");
            }
            verify_identity_document(&doc, now).map_err(|_| "invalid")?;
            self.document = Some(doc);
            return Ok(Progress::Query(InstanceRegistry::dht_key(&node)));
        };
        if let Some(reg) = &self.registry {
            let entry = reg.instances.get(self.keys.len()).ok_or("certificate")?;
            let cert = MlKemKeyCert::decode(&bytes).map_err(|_| "certificate")?;
            if cert.instance_id != entry.instance_id
                || cert.signing_identity_key_idx != entry.bound_identity_key_idx
            {
                return Err("certificate");
            }
            // A newly published key may start a few seconds ahead. This is
            // only a hint to repeat the lookup, never authority to move time.
            let key = verify_mlkem_cert(&cert, doc, now).map_err(|error| match error {
                MlkemFanoutError::CertNotValidNow { from, until, .. }
                    if from > now && from - now <= 4 && from < until => "activating",
                _ => "certificate",
            })?;
            PreparedEncapsulator::from_bytes(&key.mlkem_pubkey).map_err(|_| "certificate")?;
            compute_shared_secret(generate_ephemeral(), &key.ratchet_x25519_pubkey)
                .map_err(|_| "certificate")?;
            self.keys.push(key);
        } else {
            let reg = InstanceRegistry::decode(&bytes).map_err(|_| "registry")?;
            if reg.node_id != node
                || reg.instances.is_empty()
                || reg.instances.len() > MAX_FANOUT_CERTS
            {
                return Err("registry");
            }
            let signer = authorize_device_key_at(doc, reg.signing_identity_key_idx as usize, now)
                .map_err(|_| "registry")?;
            let mut msg = INSTANCE_REGISTRY_SIG_CONTEXT.to_vec();
            msg.extend(reg.canonical_signing_bytes());
            veil_identity::verify::verify_sig_raw(signer.algo, &signer.pubkey, &msg, &reg.sig)
                .map_err(|_| "registry")?;
            for (i, entry) in reg.instances.iter().enumerate() {
                let key = doc
                    .identity_keys
                    .get(entry.bound_identity_key_idx as usize)
                    .ok_or("registry")?;
                if doc
                    .revoked_devices
                    .iter()
                    .any(|r| r.device_id == key.device_id)
                    || key.device_id[..16] != entry.instance_id
                    || reg.instances[..i]
                        .iter()
                        .any(|other| other.instance_id == entry.instance_id)
                {
                    return Err("registry");
                }
            }
            self.registry = Some(reg);
        }
        let reg = self.registry.as_ref().ok_or("registry")?;
        if let Some(next) = reg.instances.get(self.keys.len()) {
            return Ok(Progress::Query(MlKemKeyCert::dht_key(
                &node,
                &next.instance_id,
            )));
        }
        let identity = verify_identity_document(doc, now).map_err(|_| "invalid")?;
        if !self
            .keys
            .iter()
            .any(|k| k.device_id == Some(identity.active_device_id))
            || self
                .keys
                .iter()
                .any(|k| now < k.valid_from_unix || now > k.valid_until_unix)
        {
            return Err("incomplete");
        }
        Ok(Progress::Ready(
            blake3::Hash::from(identity.active_device_id)
                .to_hex()
                .to_string(),
        ))
    }
}

/// Only for the standalone single-device profile created by this browser.
/// Publish the exact key pair used by the receiving mailbox.
pub fn records(
    doc: &IdentityDocument,
    signer: &ed25519_dalek::SigningKey,
    direct: &crate::delivery::Direct,
) -> Option<Vec<([u8; 32], Vec<u8>)>> {
    use ed25519_dalek::Signer;
    use veil_proto::instance_registry::InstanceEntry;
    let node_id = doc.node_id;
    let instance_id = doc.identity_keys.first()?.device_id[..16].try_into().ok()?;
    let mut registry = InstanceRegistry {
        node_id,
        reg_version: doc.issued_at_unix,
        signing_identity_key_idx: 0,
        instances: vec![InstanceEntry {
            instance_id,
            bound_identity_key_idx: 0,
            label: String::new(),
            last_seen_unix_ms: 0,
        }],
        sig: vec![],
    };
    let mut message = INSTANCE_REGISTRY_SIG_CONTEXT.to_vec();
    message.extend(registry.canonical_signing_bytes());
    registry.sig = signer.sign(&message).to_bytes().to_vec();
    Some(vec![
        (IdentityDocument::dht_key(&node_id), doc.encode()),
        (InstanceRegistry::dht_key(&node_id), registry.encode()),
        certificate(doc, signer, direct, 0)?,
    ])
}

impl Contact {
    // A Contact is immutable after all signatures have been verified in accept.
    // Recheck the time bounds on every use, including inactive sibling keys.
    pub fn devices(&self, now: u64) -> Option<([u8; 32], &[VerifiedMlkemCert])> {
        let doc = self.document.as_ref()?;
        let registry = self.registry.as_ref()?;
        if self.keys.is_empty()
            || registry.instances.len() != self.keys.len()
            || !(doc.issued_at_unix..doc.valid_until_unix).contains(&now)
        {
            return None;
        }
        for (entry, cert) in registry.instances.iter().zip(&self.keys) {
            let device = doc
                .identity_keys
                .get(entry.bound_identity_key_idx as usize)?;
            if !(device.valid_from_unix..device.valid_until_unix).contains(&now)
                || !(cert.valid_from_unix..cert.valid_until_unix).contains(&now)
                || cert.device_id != Some(device.device_id)
                || cert.instance_id != entry.instance_id
            {
                return None;
            }
        }
        Some((doc.node_id, &self.keys))
    }

    pub fn active_signer(&self, key: &[u8], now: u64) -> bool {
        let Some((_, certs)) = self.devices(now) else {
            return false;
        };
        self.document.as_ref().is_some_and(|doc| {
            doc.identity_keys.iter().any(|entry| {
                entry.pubkey == key
                    && entry.algo == ALGO_ED25519
                    && certs.iter().any(|c| c.device_id == Some(entry.device_id))
            })
        })
    }

    pub fn legacy_devices(&self) -> impl Iterator<Item = [u8; 32]> + '_ {
        self.document.iter().flat_map(|doc| {
            doc.identity_keys
                .iter()
                .map(|k| k.device_id)
                .chain(doc.revoked_devices.iter().map(|k| k.device_id))
        })
    }
}

fn supported(algo: u8) -> bool {
    use veil_proto::identity_document::{
        ALGO_ED25519_FALCON512_HYBRID, ALGO_ED25519_FALCON1024_HYBRID,
    };
    matches!(
        algo,
        ALGO_ED25519 | ALGO_ED25519_FALCON512_HYBRID | ALGO_ED25519_FALCON1024_HYBRID
    )
}

pub fn certificate(
    doc: &IdentityDocument,
    signer: &ed25519_dalek::SigningKey,
    direct: &crate::delivery::Direct,
    idx: usize,
) -> Option<([u8; 32], Vec<u8>)> {
    use ed25519_dalek::Signer;
    use veil_proto::prekey_bundle::ALGO_ML_KEM_768;
    let key = doc.identity_keys.get(idx)?;
    if signer.verifying_key().as_bytes().as_slice() != key.pubkey {
        return None;
    }
    let node_id = doc.node_id;
    let instance_id = key.device_id[..16].try_into().ok()?;
    let (ek, ratchet) = direct.ring().publishable_public_keys()?;
    let mut cert = MlKemKeyCert {
        node_id,
        instance_id,
        mlkem_algo: ALGO_ML_KEM_768,
        mlkem_pubkey: ek.to_vec(),
        ratchet_x25519_pubkey: ratchet,
        valid_from_unix: doc.issued_at_unix.max(key.valid_from_unix),
        valid_until_unix: doc.valid_until_unix.min(key.valid_until_unix),
        cert_version: direct.mailbox_epoch().checked_add(1)?,
        signing_identity_key_idx: idx.try_into().ok()?,
        sig: vec![],
    };
    cert.sig = signer.sign(&cert.signing_message()).to_bytes().to_vec();
    Some((MlKemKeyCert::dht_key(&node_id, &instance_id), cert.encode()))
}
