# Local patches to vendored AstroBox sources

## core: gate `network.speed` RPC behind `xiaomi-network-stack`

File: `core/src/rpc/device.rs`

Building with `--no-default-features` failed because `network_speed` imported
`NetworkSystem` unconditionally. The import and the Xiaomi match arm are now
behind `#[cfg(feature = "xiaomi-network-stack")]`; without the feature the
RPC returns "Xiaomi network stack is disabled in this build".

Source patch: `0001-core-gate-network-speed-rpc.patch` (applied).

Yeyu depends on Core with `default-features = false`, which removes
ipstack, udp-stream, pcap-file, packet_crafter, dhcproto and etherparse from
the build. E-book transfer does not need them.

## Not modified

`pb/` and `vivo_msgpack/` are verbatim. `pb/build.rs` generates `src/xiaomi/`
at build time; that output is git-ignored.
