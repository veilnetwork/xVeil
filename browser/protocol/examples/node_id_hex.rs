//! Print the node id (BLAKE3 of the public key) for a fixed test key.
//!
//! The content-request comparison needs a requester that really is BLAKE3(pk), because
//! `content_request` refuses a requester that does not match its key. Neither the JS
//! side nor Dart has a BLAKE3 helper here, so the value comes from the same
//! implementation the browser uses.
//!
//! Run: cargo run --release --example node_id_hex
fn main() {
    let pk = [7u8; 32];
    println!("{}", blake3::hash(&pk).to_hex());
}