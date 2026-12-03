//! Direct Xiaomi session over a host-provided transport.
//!
//! Layering: `authkey` (input validation) and `failure` (error classification)
//! are pure; `outgoing` is the write path to the transport; `session` ties them
//! to the vendored AstroBox core. `crate::api::band_direct` is the thin
//! flutter_rust_bridge surface over this module.

pub mod authkey;
pub mod failure;
pub mod outgoing;
pub mod session;
