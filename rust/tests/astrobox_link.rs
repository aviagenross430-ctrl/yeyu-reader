//! Smoke test: AstroBox Core links into the Yeyu crate graph with default
//! features off (no Xiaomi network stack), and the bridge entry points we plan
//! to call from Android are reachable with the signatures we expect.
//!
//! This does not talk to a device. It only fails to compile (or run) if the
//! vendored Core drifts from what the Android bridge depends on.

#[test]
fn core_bridge_entry_points_are_reachable() {
    // Upstream RPC entry: rpc::call("thirdparty.launch" | "thirdparty.send_message" | ...)
    let _rpc_call = corelib::rpc::call;

    // Inbound bytes from Android (SPP/GATT notify) go through the dispatcher.
    let _on_packet: fn(tokio::runtime::Handle, String, Vec<u8>) =
        corelib::device::xiaomi::packet::dispatcher::on_packet;
}
