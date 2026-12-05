//! flutter_rust_bridge surface for the direct Xiaomi session.
//!
//! Thin on purpose: validation, framing and error classification live in
//! `crate::band_direct`. Only plain types cross the boundary (strings, bytes,
//! integers, simple structs) so code generation stays predictable.
//!
//! Call order from Dart:
//! 1. [`band_direct_outgoing_stream`] once, and listen to it.
//! 2. Attach the native transport, then forward every received chunk to
//!    [`band_direct_on_packet`] in arrival order.
//! 3. [`band_direct_connect`] with the AuthKey. For every [`BandDirectOutgoing`]
//!    on the stream, write its chunks in order, then call
//!    [`band_direct_complete_write`] with the same id (and an error message if
//!    a write failed).
//! 4. [`band_direct_disconnect`] when the transport drops or the user leaves.

use std::sync::Arc;
use std::time::Duration;

use crate::band_direct::authkey::AuthKey;
use crate::band_direct::failure::{Failure, FailureKind};
use crate::band_direct::outgoing::OutgoingBatch;
use crate::band_direct::session::{self, ConnectParams, Transport};
use crate::frb_generated::StreamSink;

/// Frames the core wants written, in order. Reply with
/// [`band_direct_complete_write`] using the same `id`.
pub struct BandDirectOutgoing {
    pub id: u32,
    pub chunks: Vec<Vec<u8>>,
}

/// Outcome of [`band_direct_connect`].
///
/// `kind` is one of: `ok`, `invalid_authkey`, `auth_key_mismatch`,
/// `watch_rejected`, `link_reset`, `write_failed`, `transport_closed`,
/// `timeout`, `other`. `code` is the watch's account error for
/// `watch_rejected`. `message` is diagnostic text for logs, never for display
/// as-is, and never contains the AuthKey.
pub struct BandDirectConnectResult {
    pub kind: String,
    pub message: String,
    pub code: Option<i32>,
}

impl BandDirectConnectResult {
    fn ok() -> Self {
        Self {
            kind: "ok".into(),
            message: String::new(),
            code: None,
        }
    }

    fn from_failure(f: Failure) -> Self {
        Self {
            kind: f.kind.tag().into(),
            message: f.message,
            code: f.code,
        }
    }

    fn invalid_authkey(tag: &str) -> Self {
        Self {
            kind: "invalid_authkey".into(),
            message: tag.into(),
            code: None,
        }
    }
}

/// Normalises a pasted AuthKey to 32 lowercase hex digits, or `None` if it is
/// not a valid 16-byte hex key. Use it to validate input before connecting.
#[flutter_rust_bridge::frb(sync)]
pub fn band_direct_normalize_authkey(input: String) -> Option<String> {
    AuthKey::parse(&input).ok().map(|k| k.expose().to_string())
}

/// Opens the stream of frames to write. Call once, before connecting.
pub fn band_direct_outgoing_stream(sink: StreamSink<BandDirectOutgoing>) -> Result<(), String> {
    session::set_emitter(Arc::new(move |batch: OutgoingBatch| {
        sink.add(BandDirectOutgoing {
            id: batch.id,
            chunks: batch.chunks,
        })
        .is_ok()
    }));
    Ok(())
}

/// Runs the Xiaomi handshake over the already-attached transport.
///
/// `transport` is `ble` or `spp`. `max_payload` is the largest single write the
/// transport takes (BLE: negotiated MTU - 3); pass it so frames are never
/// larger than one write. `sar_version` selects the protocol revision (2 for
/// the v2 cipher).
pub async fn band_direct_connect(
    address: String,
    name: String,
    auth_key: String,
    transport: String,
    sar_version: u32,
    max_payload: Option<u32>,
    force_android: bool,
) -> BandDirectConnectResult {
    let key = match AuthKey::parse(&auth_key) {
        Ok(key) => key,
        Err(err) => return BandDirectConnectResult::invalid_authkey(err.tag()),
    };
    let Some(transport) = Transport::parse(&transport) else {
        return BandDirectConnectResult::from_failure(Failure::new(
            FailureKind::Other,
            "transport must be 'ble' or 'spp'",
        ));
    };
    let params = ConnectParams {
        address,
        name,
        auth_key: key,
        transport,
        sar_version,
        // SPP keeps the core default; BLE is capped by what the link can carry.
        ble_chunk_size: match transport {
            Transport::Ble => max_payload.map(|n| (n as usize).clamp(1, 244)),
            Transport::Spp => None,
        },
        force_android,
        connect_timeout: Duration::from_secs(60),
        write_timeout: Duration::from_secs(20),
    };
    match session::connect(params).await {
        Ok(()) => BandDirectConnectResult::ok(),
        Err(failure) => BandDirectConnectResult::from_failure(failure),
    }
}

/// Feeds bytes received from the watch into the session.
///
/// Synchronous on purpose: the core frames packets right here, so calls must
/// execute in the order Dart makes them. A pool of async tasks would not
/// guarantee that.
#[flutter_rust_bridge::frb(sync)]
pub fn band_direct_on_packet(data: Vec<u8>) {
    session::on_packet(data);
}

/// Reports the transport's answer for an outgoing batch. `error` is `None` when
/// every chunk was written.
#[flutter_rust_bridge::frb(sync)]
pub fn band_direct_complete_write(id: u32, error: Option<String>) -> bool {
    session::complete_write(id, error)
}

/// Ends the session and stops the outgoing stream's use. Safe to call repeatedly.
pub async fn band_direct_disconnect() {
    session::disconnect().await;
}

/// `idle`, `authenticating` or `ready`.
#[flutter_rust_bridge::frb(sync)]
pub fn band_direct_state() -> String {
    session::state().tag().to_string()
}
