use veil_proto::{
    FrameHeader, HEADER_SIZE, VERSION, decode_header, encode_header, session::HelloPayload,
};
use wasm_bindgen::prelude::*;

#[wasm_bindgen]
pub fn hello() -> Result<Vec<u8>, JsError> {
    let mut node_id = [0; 32];
    getrandom::getrandom(&mut node_id).map_err(|_| JsError::new("random"))?;
    greeting(node_id)
}
fn greeting(node_id: [u8; 32]) -> Result<Vec<u8>, JsError> {
    let payload = HelloPayload {
        ovl1_major: VERSION.into(),
        node_id,
        resume_ticket: None,
        membership_cert_blob: None,
        resume_nonce: None,
    }
    .encode();
    frame(0, &payload)
}
fn frame(kind: u16, payload: &[u8]) -> Result<Vec<u8>, JsError> {
    let mut hdr = FrameHeader::new(0, kind);
    let mut random = [0; 4];
    getrandom::getrandom(&mut random).map_err(|_| JsError::new("random"))?;
    hdr.body_len = 2048.max(payload.len() as u32) + u32::from_le_bytes(random) % 1025;
    let mut wire = encode_header(&hdr).to_vec();
    wire.extend_from_slice(payload);
    let offset = wire.len();
    wire.resize(HEADER_SIZE + hdr.body_len as usize, 0);
    getrandom::getrandom(&mut wire[offset..]).map_err(|_| JsError::new("random"))?;
    Ok(wire)
}

// The WS stream can split a frame or coalesce it with the next flight.
#[wasm_bindgen]
pub fn check_hello_reply(bytes: &[u8], request: &[u8]) -> i32 {
    if bytes.len() < HEADER_SIZE {
        return 0;
    }
    let Ok(h) = decode_header(&bytes[..HEADER_SIZE]) else {
        return -1;
    };
    if h.family != 0 || h.msg_type != 0 || h.body_len > 65536 {
        return -1;
    }
    let Some(body) = bytes.get(HEADER_SIZE..HEADER_SIZE + h.body_len as usize) else {
        return 0;
    };
    // The local HELLO uses a fresh random ID. An echo server or proxy
    // reflecting the request has not demonstrated a working Veil listener.
    let Some(sent) = request.get(HEADER_SIZE..).and_then(|b| HelloPayload::decode(b).ok()) else {
        return -1;
    };
    if HelloPayload::decode(body).is_ok_and(|msg| {
        msg.ovl1_major == u16::from(VERSION) && msg.node_id != sent.node_id
    }) {
        1
    } else {
        -1
    }
}
#[test]
fn hello_needs_a_full_response_from_another_peer() {
    let request = greeting([1; 32]).unwrap();
    let response = greeting([2; 32]).unwrap();
    assert_eq!(check_hello_reply(&response[..response.len()-1], &request), 0);
    assert_eq!(check_hello_reply(&response, &request), 1);
    assert_eq!(check_hello_reply(&request, &request), -1);
    assert_eq!(check_hello_reply(&greeting([1; 32]).unwrap(), &request), -1);
    assert_eq!(check_hello_reply(&response, &[]), -1);
}

mod admission;
mod contacts;
mod content_request;
mod hybrid;
mod delivery;
mod epoch_clock;
mod pow;
mod probe;
mod vault;
