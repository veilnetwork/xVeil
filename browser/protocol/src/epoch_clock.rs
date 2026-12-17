//! Device-local epoch advance for the browser, ported from the native scheme.
//!
//! The native rule (`veil-node-runtime/src/identity_local/mlkem_epoch_clock.rs`):
//! the first checkpoint PRESERVES the current epoch; from then on only observed
//! elapsed time advances it; advancement is monotonic; a bad MAC is never replaced
//! by a wall calendar. Wall time enters exactly once, when the first record is
//! created, and never again. So a missing publication-time quorum does not block
//! rotation — that was my earlier mistaken claim.
//!
//! What differs here, stated rather than hidden: a browser has no OS boot marker
//! and no suspend-inclusive clock. `performance.now()` is monotonic within a
//! document and does not run while the tab is closed or the device sleeps. Elapsed
//! therefore accrues only while the page runs, so rotation is SLOWER than the wall
//! period, never faster and never less safe: the native rule already advances only
//! on observed elapsed time.
use wasm_bindgen::prelude::*;

/// The native default period (`default_mlkem_rotation_secs`, 8 days) and its floor.
/// A shorter period is refused rather than clamped: it would mean the caller is
/// modelling this as a session key.
pub const PERIOD_SECS: u64 = 8 * 24 * 3600;
pub const MIN_PERIOD_SECS: u64 = 7 * 24 * 3600 + 7 * 3600;

/// A persisted checkpoint. `elapsed_secs` is time observed inside the current
/// period; `epoch` only ever moves forward.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub struct Checkpoint {
    pub epoch: u64,
    pub elapsed_secs: u64,
    pub period_secs: u64,
}

impl Checkpoint {
    /// The first record preserves [epoch] and carries the caller's starting offset.
    /// This is the one place a wall-clock reading may enter.
    pub fn first(epoch: u64, elapsed_secs: u64, period_secs: u64) -> Option<Self> {
        if period_secs < MIN_PERIOD_SECS || elapsed_secs >= period_secs {
            return None;
        }
        Some(Self {
            epoch,
            elapsed_secs,
            period_secs,
        })
    }

    /// Advance by observed monotonic elapsed seconds. Never goes backwards, and a
    /// period change is refused rather than silently reinterpreting old elapsed.
    pub fn advance(self, observed_secs: u64, period_secs: u64) -> Option<Self> {
        if period_secs != self.period_secs || period_secs < MIN_PERIOD_SECS {
            return None;
        }
        let mut total = self.elapsed_secs.saturating_add(observed_secs);
        let mut epoch = self.epoch;
        while total >= self.period_secs {
            total -= self.period_secs;
            epoch = epoch.checked_add(1)?;
        }
        Some(Self {
            epoch,
            elapsed_secs: total,
            period_secs,
        })
    }

    /// The epoch to use, and how much of the period remains.
    pub fn remaining_secs(self) -> u64 {
        self.period_secs.saturating_sub(self.elapsed_secs)
    }

    /// Encode with an authentication tag, so a tampered checkpoint is refused
    /// rather than believed. The native record does the same and explicitly refuses
    /// to fall back to the wall calendar when the MAC is bad.
    pub fn seal(self, key: &[u8; 32]) -> Vec<u8> {
        let mut body = Vec::with_capacity(24);
        body.extend_from_slice(&self.epoch.to_le_bytes());
        body.extend_from_slice(&self.elapsed_secs.to_le_bytes());
        body.extend_from_slice(&self.period_secs.to_le_bytes());
        let mac = blake3::keyed_hash(key, &body);
        let mut out = body;
        out.extend_from_slice(mac.as_bytes());
        out
    }

    pub fn open(bytes: &[u8], key: &[u8; 32]) -> Option<Self> {
        if bytes.len() != 24 + 32 {
            return None;
        }
        let mac = blake3::keyed_hash(key, &bytes[..24]);
        // Constant-time comparison: a forged tag must not be accepted, and the
        // caller must not "repair" it from a calendar.
        let mut diff = 0u8;
        for (a, b) in mac.as_bytes().iter().zip(&bytes[24..]) {
            diff |= a ^ b;
        }
        if diff != 0 {
            return None;
        }
        let epoch = u64::from_le_bytes(bytes[0..8].try_into().ok()?);
        let elapsed_secs = u64::from_le_bytes(bytes[8..16].try_into().ok()?);
        let period_secs = u64::from_le_bytes(bytes[16..24].try_into().ok()?);
        if period_secs < MIN_PERIOD_SECS || elapsed_secs >= period_secs {
            return None;
        }
        Some(Self {
            epoch,
            elapsed_secs,
            period_secs,
        })
    }
}

/// Monotonic seconds since an arbitrary fixed point inside this document. Not
/// wall time: the caller keeps its own load-time reading and subtracts, exactly as
/// the native clock keeps `loaded_at` and takes `elapsed()`.
#[wasm_bindgen]
pub struct MonotonicClock {
    start: web_time::Instant,
}

#[wasm_bindgen]
impl MonotonicClock {
    #[wasm_bindgen(constructor)]
    pub fn new() -> MonotonicClock {
        MonotonicClock {
            start: web_time::Instant::now(),
        }
    }

    /// Whole seconds observed since this clock was created. Does not run while the
    /// tab is closed or the device sleeps, which makes rotation slower than the
    /// wall period, never faster.
    pub fn elapsed_secs(&self) -> u32 {
        let secs = self.start.elapsed().as_secs();
        if secs > u32::MAX as u64 {
            u32::MAX
        } else {
            secs as u32
        }
    }
}

/// Seal a checkpoint for storage in the profile. `key` is profile-derived.
#[wasm_bindgen]
pub fn seal_checkpoint(
    epoch: u64,
    elapsed_secs: u64,
    period_secs: u64,
    key: &[u8],
) -> Result<Vec<u8>, JsError> {
    let key: [u8; 32] = key
        .try_into()
        .map_err(|_| JsError::new("key must be 32 bytes"))?;
    Checkpoint::first(epoch, elapsed_secs, period_secs)
        .map(|c| c.seal(&key))
        .ok_or_else(|| JsError::new("invalid checkpoint"))
}

/// Advance a stored checkpoint by observed monotonic seconds. Returns the new
/// sealed record, or an error the caller must NOT repair from a calendar.
#[wasm_bindgen]
pub fn advance_checkpoint(
    sealed: &[u8],
    observed_secs: u64,
    period_secs: u64,
    key: &[u8],
) -> Result<Vec<u8>, JsError> {
    let key: [u8; 32] = key
        .try_into()
        .map_err(|_| JsError::new("key must be 32 bytes"))?;
    let current = Checkpoint::open(sealed, &key)
        .ok_or_else(|| JsError::new("checkpoint refused"))?;
    current
        .advance(observed_secs, period_secs)
        .map(|c| c.seal(&key))
        .ok_or_else(|| JsError::new("advance refused"))
}

/// The epoch a stored checkpoint selects. Errors rather than guessing.
#[wasm_bindgen]
pub fn checkpoint_epoch(sealed: &[u8], key: &[u8]) -> Result<u64, JsError> {
    let key: [u8; 32] = key
        .try_into()
        .map_err(|_| JsError::new("key must be 32 bytes"))?;
    Checkpoint::open(sealed, &key)
        .map(|c| c.epoch)
        .ok_or_else(|| JsError::new("checkpoint refused"))
}

#[cfg(test)]
mod tests {
    use super::*;

    const KEY: [u8; 32] = [7u8; 32];

    /// The first checkpoint preserves the epoch it was given: creating a record
    /// must not itself rotate the key.
    #[test]
    fn the_first_checkpoint_preserves_the_epoch() {
        let c = Checkpoint::first(3, 100, PERIOD_SECS).unwrap();
        assert_eq!(c.epoch, 3);
        assert_eq!(c.elapsed_secs, 100);
        assert_eq!(c.remaining_secs(), PERIOD_SECS - 100);
    }

    /// Only observed elapsed advances it, and several periods may pass at once.
    #[test]
    fn elapsed_advances_monotonically_and_can_cross_several_periods() {
        let c = Checkpoint::first(0, 0, PERIOD_SECS).unwrap();
        assert_eq!(c.advance(PERIOD_SECS - 1, PERIOD_SECS).unwrap().epoch, 0);
        let crossed = c.advance(PERIOD_SECS * 3 + 5, PERIOD_SECS).unwrap();
        assert_eq!(crossed.epoch, 3);
        assert_eq!(crossed.elapsed_secs, 5);
        // Zero observed time changes nothing.
        assert_eq!(crossed.advance(0, PERIOD_SECS).unwrap(), crossed);
    }

    /// A period below the native floor is refused, not clamped, and a changed
    /// period is refused rather than reinterpreting elapsed against a new one.
    #[test]
    fn a_short_or_changed_period_is_refused() {
        assert!(Checkpoint::first(0, 0, 3600).is_none());
        let c = Checkpoint::first(0, 0, PERIOD_SECS).unwrap();
        assert!(c.advance(10, PERIOD_SECS + 1).is_none());
        assert!(c.advance(10, 3600).is_none());
    }

    /// A sealed checkpoint round-trips; a tampered one is refused rather than
    /// believed, and there is no calendar fallback.
    #[test]
    fn a_tampered_checkpoint_is_refused() {
        let c = Checkpoint::first(2, 42, PERIOD_SECS).unwrap();
        let sealed = c.seal(&KEY);
        assert_eq!(Checkpoint::open(&sealed, &KEY), Some(c));
        let mut body_tampered = sealed.clone();
        body_tampered[0] ^= 1;
        assert!(Checkpoint::open(&body_tampered, &KEY).is_none());
        let mut mac_tampered = sealed.clone();
        let last = mac_tampered.len() - 1;
        mac_tampered[last] ^= 1;
        assert!(Checkpoint::open(&mac_tampered, &KEY).is_none());
        // A different key must not open it either.
        assert!(Checkpoint::open(&sealed, &[8u8; 32]).is_none());
        // Truncated and stretched records are refused.
        assert!(Checkpoint::open(&sealed[..30], &KEY).is_none());
        let mut stretched = sealed.clone();
        stretched.push(0);
        assert!(Checkpoint::open(&stretched, &KEY).is_none());
    }
}
