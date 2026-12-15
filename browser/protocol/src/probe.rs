//! Outbound OVL1 session. Never expose the user's master key
//! or reuse a transport identity across candidate endpoints.
use super::{frame, greeting};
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

fn invalid() -> JsError {
    JsError::new("Invalid OVL1 handshake")
}
#[wasm_bindgen]
pub struct Probe {
    pin: [u8; 32],
    local: [u8; 32],
    signer: SigningKey,
    verifier: Option<VerifyingKey>,
    kx: Option<EphemeralKeypair>,
    expected: Option<SessionConfirmPayload>,
    tx: blake3::Hasher,
    rx: blake3::Hasher,
    pending: Vec<u8>,
    step: u16,
    awaiting: bool,
    ciphers: Option<(SessionCipher, SessionCipher)>,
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
            verifier: None,
            kx: None,
            expected: None,
            rx: tx.clone(),
            tx,
            pending: vec![],
            step: 0,
            awaiting: false,
            ciphers: None,
        })
    }
    pub fn start(&self) -> Result<Vec<u8>, JsError> {
        greeting(self.local)
    }
    pub fn confirmed(&self) -> bool {
        self.step == 7
    }
    pub fn awaiting_ack(&self) -> bool {
        self.awaiting
    }
    pub fn ping(&mut self) -> Result<Vec<u8>, JsError> {
        if self.step != 7 || self.awaiting {
            return Err(invalid());
        }
        self.awaiting = true;
        self.control(ControlMsg::Keepalive)
    }
    pub fn receive(&mut self, chunk: &[u8]) -> Result<Vec<u8>, JsError> {
        if self.step > 7 || chunk.len() + self.pending.len() > 131072 {
            return Err(invalid());
        }
        self.pending.extend_from_slice(chunk);
        let mut out = vec![];
        let mut offset = 0;
        while self.pending.len() - offset >= HEADER_SIZE {
            let h = decode_header(&self.pending[offset..offset + HEADER_SIZE])
                .map_err(|_| invalid())?;
            if h.body_len > 65536 || (self.step < 6 && (h.family != 0 || h.msg_type != self.step)) {
                return Err(invalid());
            }
            let end = offset + HEADER_SIZE + h.body_len as usize;
            if self.pending.len() < end {
                break;
            }
            let body = self.pending[offset + HEADER_SIZE..end].to_vec();
            offset = end;
            if self.step >= 6 {
                // Invalidate the connection on any AEAD or framing failure.
                let step = std::mem::replace(&mut self.step, u16::MAX);
                let (_, rx) = self.ciphers.as_mut().ok_or_else(invalid)?;
                rx.open(&body, &frame_aad(&h)).map_err(|_| invalid())?;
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
                    // Start a fresh handshake until in-band rekey is supported.
                    return Err(invalid());
                }
                self.step = step;
                continue;
            }
            if (1..=3).contains(&self.step) {
                self.rx.update(&body);
            }
            let step = self.step;
            self.step = u16::MAX;
            let response =
                self.advance(SessionMsg::try_from(step).map_err(|_| invalid())?, &body)?;
            self.step = step + 1;
            if self.step < 6 {
                let wire = frame(self.step, &response)?;
                if self.step <= 3 {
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
    fn control(&mut self, msg: ControlMsg) -> Result<Vec<u8>, JsError> {
        let (tx, _) = self.ciphers.as_mut().ok_or_else(invalid)?;
        let mut h = FrameHeader::new(FrameFamily::Control as u8, msg as u16);
        let mut pad = [0; 97];
        getrandom::getrandom(&mut pad).map_err(|_| invalid())?;
        let data = &pad[1..=1 + (pad[0] as usize % 96)];
        h.body_len = (data.len() + AEAD_OVERHEAD) as u32;
        let mut out = encode_header(&h).to_vec();
        out.extend(tx.seal(data, &frame_aad(&h)).map_err(|_| invalid())?);
        Ok(out)
    }
    fn advance(&mut self, msg: SessionMsg, b: &[u8]) -> Result<Vec<u8>, JsError> {
        let algo = SignatureAlgorithm::Ed25519.wire_byte();
        match msg {
            SessionMsg::Hello => {
                let h = HelloPayload::decode(b).map_err(|_| invalid())?;
                if h.node_id != self.pin
                    || h.ovl1_major != VERSION as u16
                    || h.membership_cert_blob.is_some()
                {
                    return Err(invalid());
                }
                Ok(IdentityPayload {
                    algo,
                    public_key: self.signer.verifying_key().to_bytes().to_vec(),
                    node_id: self.local,
                    // This probe does not claim a mined identity.
                    nonce: b"AAAAAA==".to_vec(),
                    mlkem_pubkey: None,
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
                let mut caps = CapabilitiesPayload::from_node_role(NodeRole::Leaf);
                caps.flags |= cap_flags::NO_DHT_SERVICE;
                Ok(caps.encode().to_vec())
            }
            SessionMsg::Capabilities => {
                CapabilitiesPayload::decode(b).map_err(|_| invalid())?;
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
                let secret = compute_shared_secret(self.kx.take().ok_or_else(invalid)?, pk)
                    .map_err(|_| invalid())?;
                let keys = derive_session_keys(&secret, &self.local, &self.pin);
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
                    &secret,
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
}
