//! One direct Xiaomi session: transport bytes in, protocol frames out, auth in between.
//!
//! The transport itself (BLE GATT / SPP) lives in Kotlin. This module owns the
//! protocol side through the vendored AstroBox core:
//!
//! * inbound bytes are handed to the core's dispatcher, in arrival order;
//! * the core's `sender` is wired to a [`WriteBridge`], so frames go out through
//!   whatever transport the host attached;
//! * [`connect`] runs the core's authentication with a user-supplied AuthKey and
//!   reports the outcome as a [`Failure`] the UI can act on.
//!
//! Only one session exists at a time. Packet bytes and the AuthKey are never
//! logged here.

use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, Once};
use std::time::Duration;

use corelib::device::xiaomi::components::bind::XiaomiConnectOptions;
use corelib::device::xiaomi::r#type::ConnectType;
use corelib::device::xiaomi::SendError;
use corelib::device::DeviceKind;
use once_cell::sync::Lazy;
use tokio::runtime::Handle;

use super::authkey::AuthKey;
use super::failure::{self, Failure, FailureKind};
use super::outgoing::{BridgeSendError, Emitter, WriteBridge};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Transport {
    Ble,
    Spp,
}

impl Transport {
    pub fn parse(tag: &str) -> Option<Self> {
        match tag.trim().to_ascii_lowercase().as_str() {
            "ble" => Some(Transport::Ble),
            "spp" => Some(Transport::Spp),
            _ => None,
        }
    }

    fn connect_type(self) -> ConnectType {
        match self {
            Transport::Ble => ConnectType::BLE,
            Transport::Spp => ConnectType::SPP,
        }
    }
}

pub struct ConnectParams {
    pub address: String,
    pub name: String,
    pub auth_key: AuthKey,
    pub transport: Transport,
    /// 2 selects the v2 L2 cipher; the right value depends on the watch.
    pub sar_version: u32,
    /// Largest single write the transport accepts (BLE: MTU - 3). `None` keeps the core default.
    pub ble_chunk_size: Option<usize>,
    /// Report as an Android companion even over BLE (the core's default over BLE is iOS).
    pub force_android: bool,
    pub connect_timeout: Duration,
    pub write_timeout: Duration,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SessionState {
    Idle,
    /// Transport attached, handshake running.
    Authenticating,
    /// Authenticated: the session is usable.
    Ready,
}

impl SessionState {
    pub fn tag(&self) -> &'static str {
        match self {
            SessionState::Idle => "idle",
            SessionState::Authenticating => "authenticating",
            SessionState::Ready => "ready",
        }
    }
}

struct Active {
    generation: u64,
    address: String,
    handle: Handle,
    bridge: Arc<WriteBridge>,
    /// Set when [`disconnect`] ended this session, as opposed to the handshake failing by itself.
    torn_down: AtomicBool,
}

static ACTIVE: Lazy<Mutex<Option<Arc<Active>>>> = Lazy::new(|| Mutex::new(None));
static STATE: Lazy<Mutex<SessionState>> = Lazy::new(|| Mutex::new(SessionState::Idle));
static EMITTER: Lazy<Mutex<Option<Emitter>>> = Lazy::new(|| Mutex::new(None));
static GENERATION: AtomicU64 = AtomicU64::new(0);
static CORE_INIT: Once = Once::new();

fn lock<T>(m: &Mutex<T>) -> std::sync::MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|p| p.into_inner())
}

fn set_state(state: SessionState) {
    *lock(&STATE) = state;
}

pub fn state() -> SessionState {
    *lock(&STATE)
}

/// Registers where outgoing frames go. Must be called before [`connect`].
pub fn set_emitter(emitter: Emitter) {
    *lock(&EMITTER) = Some(emitter);
}

pub fn clear_emitter() {
    *lock(&EMITTER) = None;
}

/// Reports the transport's answer for outgoing batch `id`.
pub fn complete_write(id: u32, error: Option<String>) -> bool {
    let active = lock(&ACTIVE).clone();
    active
        .map(|a| a.bridge.complete(id, error))
        .unwrap_or(false)
}

/// Feeds bytes received from the watch into the core.
///
/// Must be called in the order the transport delivered them: the core frames
/// packets synchronously here, and reordering fragments corrupts the frame.
pub fn on_packet(data: Vec<u8>) {
    let active = lock(&ACTIVE).clone();
    if let Some(active) = active {
        corelib::device::xiaomi::packet::dispatcher::on_packet(
            active.handle.clone(),
            active.address.clone(),
            data,
        );
    }
}

fn ensure_core() {
    CORE_INIT.call_once(corelib::init);
}

/// Ends the current session, if any. Safe to call repeatedly.
pub async fn disconnect() {
    let active = lock(&ACTIVE).clone();
    if let Some(active) = active {
        active.torn_down.store(true, Ordering::SeqCst);
        teardown(&active).await;
    }
}

async fn teardown(active: &Arc<Active>) {
    active.bridge.close();
    let addr = active.address.clone();
    corelib::ecs::with_rt_mut({
        let addr = addr.clone();
        move |rt| {
            rt.remove_device(&addr);
        }
    })
    .await;
    corelib::device::cleanup_device_state(DeviceKind::Xiaomi, &addr);

    let mut slot = lock(&ACTIVE);
    if slot.as_ref().map(|a| a.generation) == Some(active.generation) {
        *slot = None;
        drop(slot);
        set_state(SessionState::Idle);
    }
}

/// Runs the Xiaomi handshake over an already-connected transport.
pub async fn connect(params: ConnectParams) -> Result<(), Failure> {
    let emitter = lock(&EMITTER)
        .clone()
        .ok_or_else(|| Failure::new(FailureKind::Other, "outgoing stream is not open"))?;

    ensure_core();
    disconnect().await;

    let bridge = WriteBridge::new(emitter, params.write_timeout);
    let active = Arc::new(Active {
        generation: GENERATION.fetch_add(1, Ordering::SeqCst) + 1,
        address: params.address.clone(),
        handle: Handle::current(),
        bridge: bridge.clone(),
        torn_down: AtomicBool::new(false),
    });
    // Registered before the handshake starts so inbound packets already have somewhere to go.
    *lock(&ACTIVE) = Some(active.clone());
    set_state(SessionState::Authenticating);

    let sender = {
        let bridge = bridge.clone();
        move |chunks: Vec<Vec<u8>>| {
            let bridge = bridge.clone();
            async move {
                bridge.send(chunks).await.map_err(|e| match e {
                    BridgeSendError::Closed => SendError::Disconnected,
                    BridgeSendError::Io(reason) => SendError::Io(reason),
                })
            }
        }
    };

    log::info!(
        "[BandDirect] connecting transport={:?} sar={} chunk={:?}",
        params.transport,
        params.sar_version,
        params.ble_chunk_size
    );
    let attempt = tokio::time::timeout(
        params.connect_timeout,
        corelib::device::create_device_with_options(
            active.handle.clone(),
            DeviceKind::Xiaomi,
            params.name.clone(),
            params.address.clone(),
            params.auth_key.expose().to_string(),
            params.sar_version,
            params.transport.connect_type(),
            None,
            None,
            params.ble_chunk_size,
            params.force_android,
            XiaomiConnectOptions::default(),
            sender,
        ),
    )
    .await;

    let outcome = match attempt {
        Ok(Ok(_info)) => Ok(()),
        Ok(Err(err)) => Err(explain(&active, failure::classify(&format!("{err:#}")))),
        Err(_) => Err(explain(
            &active,
            Failure::new(
                FailureKind::Timeout,
                format!(
                    "handshake did not finish within {:?}",
                    params.connect_timeout
                ),
            ),
        )),
    };

    match outcome {
        Ok(()) => {
            if active.torn_down.load(Ordering::SeqCst) {
                return Err(Failure::new(
                    FailureKind::TransportClosed,
                    "disconnected while authenticating",
                ));
            }
            set_state(SessionState::Ready);
            log::info!("[BandDirect] authenticated");
            Ok(())
        }
        Err(failure) => {
            teardown(&active).await;
            log::warn!("[BandDirect] connect failed: {}", failure.kind.tag());
            Err(failure)
        }
    }
}

/// Replaces a generic failure with the real cause when we know it: a write the
/// transport refused, or a disconnect that happened underneath the handshake.
fn explain(active: &Active, failure: Failure) -> Failure {
    if active.torn_down.load(Ordering::SeqCst) {
        return Failure::new(
            FailureKind::TransportClosed,
            "transport closed while authenticating",
        );
    }
    match failure.kind {
        FailureKind::AuthKeyMismatch | FailureKind::WatchRejected => failure,
        _ => match active.bridge.last_error() {
            Some(reason) => Failure::new(FailureKind::WriteFailed, reason),
            None => failure,
        },
    }
}

#[cfg(test)]
mod tests {
    //! These run the real core against a transport that does what the test says
    //! (stays silent, refuses writes, disappears). They prove the wiring - frames
    //! really leave through the bridge, failures are classified, state is cleaned
    //! up. They do not simulate a watch's side of the handshake.

    use super::*;
    use std::sync::atomic::AtomicUsize;
    use std::sync::mpsc;

    /// The session is a process-wide singleton, so these tests take turns.
    static SERIAL: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());

    const KEY: &str = "00112233445566778899aabbccddeeff";
    const ADDR: &str = "AA:BB:CC:DD:EE:01";

    fn params(connect_timeout_ms: u64) -> ConnectParams {
        ConnectParams {
            address: ADDR.into(),
            name: "test watch".into(),
            auth_key: AuthKey::parse(KEY).unwrap(),
            transport: Transport::Ble,
            sar_version: 2,
            ble_chunk_size: Some(244),
            force_android: false,
            connect_timeout: Duration::from_millis(connect_timeout_ms),
            write_timeout: Duration::from_secs(5),
        }
    }

    /// The emitter, the receiver of everything it was asked to write, and the
    /// session state observed when the first batch went out.
    type TestTransport = (
        Emitter,
        mpsc::Receiver<Vec<Vec<u8>>>,
        Arc<Mutex<Option<SessionState>>>,
    );

    /// Emitter that acknowledges every batch immediately with `ack_error` and
    /// forwards the batch to the returned receiver. The session state seen at
    /// the first write is captured too.
    fn transport(ack_error: Option<&'static str>) -> TestTransport {
        let (tx, rx) = mpsc::channel();
        let tx = Mutex::new(tx);
        let first_state = Arc::new(Mutex::new(None));
        let seen = first_state.clone();
        let emitter: Emitter = Arc::new(move |batch| {
            lock(&seen).get_or_insert_with(state);
            let _ = lock(&tx).send(batch.chunks.clone());
            complete_write(batch.id, ack_error.map(str::to_string));
            true
        });
        (emitter, rx, first_state)
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn silent_watch_ends_in_timeout_or_link_reset_after_real_frames_were_sent() {
        let _turn = SERIAL.lock().await;
        let (emitter, rx, first_state) = transport(None);
        set_emitter(emitter);

        let result = connect(params(4_000)).await;

        let failure = result.expect_err("a watch that never answers cannot authenticate");
        assert!(
            matches!(failure.kind, FailureKind::Timeout | FailureKind::LinkReset),
            "unexpected failure: {failure:?}"
        );
        let first = rx
            .try_recv()
            .expect("the core must have written its first auth frame");
        assert!(
            !first.is_empty() && first.iter().all(|c| !c.is_empty()),
            "empty frame"
        );
        assert!(
            first.iter().all(|c| c.len() <= 244),
            "chunk larger than the configured MTU payload"
        );
        assert_eq!(*lock(&first_state), Some(SessionState::Authenticating));
        assert_eq!(
            state(),
            SessionState::Idle,
            "a failed connect must leave nothing behind"
        );
        assert!(lock(&ACTIVE).is_none());
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn a_refused_write_is_reported_as_write_failed_with_the_transport_message() {
        let _turn = SERIAL.lock().await;
        let (emitter, _rx, _) = transport(Some("GATT write failed (status=133)"));
        set_emitter(emitter);

        let failure = connect(params(4_000)).await.expect_err("must fail");

        assert_eq!(failure.kind, FailureKind::WriteFailed, "{failure:?}");
        assert!(failure.message.contains("status=133"), "{failure:?}");
        assert_eq!(state(), SessionState::Idle);
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn disconnecting_underneath_the_handshake_reports_transport_closed() {
        let _turn = SERIAL.lock().await;
        let (emitter, rx, _) = transport(None);
        set_emitter(emitter);

        let task = tokio::spawn(connect(params(20_000)));
        tokio::task::spawn_blocking(move || {
            rx.recv_timeout(Duration::from_secs(5))
                .expect("first frame")
        })
        .await
        .unwrap();
        let bridge = lock(&ACTIVE)
            .clone()
            .expect("session is active mid-handshake")
            .bridge
            .clone();
        disconnect().await;
        assert_eq!(
            bridge.send(vec![vec![1]]).await,
            Err(BridgeSendError::Closed),
            "teardown must close the write bridge so nothing waits on a dead transport"
        );

        let failure = tokio::time::timeout(Duration::from_secs(5), task)
            .await
            .expect("connect must return promptly after disconnect")
            .unwrap()
            .expect_err("must fail");
        assert_eq!(failure.kind, FailureKind::TransportClosed, "{failure:?}");
        assert_eq!(state(), SessionState::Idle);
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn connecting_without_an_open_outgoing_stream_fails_cleanly() {
        let _turn = SERIAL.lock().await;
        clear_emitter();
        let failure = connect(params(1_000))
            .await
            .expect_err("no stream, no session");
        assert_eq!(failure.kind, FailureKind::Other);
        assert!(failure.message.contains("outgoing stream"), "{failure:?}");
        assert_eq!(state(), SessionState::Idle);
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn inbound_garbage_never_panics_idle_or_mid_handshake() {
        let _turn = SERIAL.lock().await;
        on_packet(vec![0xde, 0xad, 0xbe, 0xef]); // no session: ignored
        on_packet(Vec::new());

        let (emitter, rx, _) = transport(None);
        set_emitter(emitter);
        let task = tokio::spawn(connect(params(3_000)));
        tokio::task::spawn_blocking(move || {
            rx.recv_timeout(Duration::from_secs(5))
                .expect("first frame")
        })
        .await
        .unwrap();
        let calls = Arc::new(AtomicUsize::new(0));
        for chunk in [vec![0u8; 3], vec![0xa5; 40], vec![0xff; 600], Vec::new()] {
            on_packet(chunk);
            calls.fetch_add(1, Ordering::SeqCst);
        }
        let result = task.await.unwrap();
        assert!(result.is_err());
        assert_eq!(calls.load(Ordering::SeqCst), 4);
        assert_eq!(state(), SessionState::Idle);
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn a_new_connect_replaces_a_previous_session_and_ids_do_not_leak_across_them() {
        let _turn = SERIAL.lock().await;
        let (emitter, rx, _) = transport(None);
        set_emitter(emitter);
        let first = tokio::spawn(connect(params(20_000)));
        let rx = tokio::task::spawn_blocking(move || {
            rx.recv_timeout(Duration::from_secs(5))
                .expect("first session frame");
            rx
        })
        .await
        .unwrap();

        let second = tokio::spawn(connect(params(2_500)));
        let first_result = tokio::time::timeout(Duration::from_secs(5), first)
            .await
            .unwrap()
            .unwrap();
        assert_eq!(
            first_result.expect_err("replaced").kind,
            FailureKind::TransportClosed
        );
        tokio::task::spawn_blocking(move || {
            rx.recv_timeout(Duration::from_secs(5))
                .expect("second session frame")
        })
        .await
        .unwrap();
        assert!(second.await.unwrap().is_err());
        assert_eq!(state(), SessionState::Idle);
    }

    /// The positive path for inbound bytes: a frame the watch would send is fed to
    /// `on_packet` (split in two, like a BLE fragment), the real core reacts, and
    /// its reply leaves through the write bridge.
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn inbound_bytes_reach_the_core_and_its_reply_leaves_through_the_bridge() {
        use corelib::device::xiaomi::packet::v2::layer1::{L1DataType, L1Packet};
        use corelib::device::xiaomi::packet::v2::layer1cmd::{CmdCode, L1CmdBuilder, L1CmdPacket};

        fn start_responses(batches: &[Vec<Vec<u8>>]) -> usize {
            batches
                .iter()
                .flatten()
                .filter_map(|chunk| L1Packet::from_bytes(chunk).ok())
                .filter(|l1| l1.pkt_type == L1DataType::Cmd)
                .filter_map(|l1| L1CmdPacket::from_payload_bytes(&l1.payload))
                .filter(|cmd| cmd.cmd == CmdCode::CmdL1startRsp)
                .count()
        }

        let _turn = SERIAL.lock().await;
        let (tx, rx) = mpsc::channel::<Vec<Vec<u8>>>();
        let tx = Mutex::new(tx);
        set_emitter(Arc::new(move |batch| {
            let _ = lock(&tx).send(batch.chunks.clone());
            complete_write(batch.id, None);
            true
        }));
        let task = tokio::spawn(connect(params(8_000)));

        let mut seen: Vec<Vec<Vec<u8>>> = Vec::new();
        let first = tokio::task::spawn_blocking(move || {
            let first = rx
                .recv_timeout(Duration::from_secs(5))
                .expect("the core's own first frame");
            (first, rx)
        })
        .await
        .unwrap();
        seen.push(first.0);
        let rx = first.1;
        assert_eq!(
            start_responses(&seen),
            0,
            "premise: no start response before the watch asks"
        );

        let request = L1CmdBuilder::new()
            .cmd(CmdCode::CmdL1startReq)
            .tx_win(8)
            .build()
            .expect("start request");
        let frame = L1Packet::new(L1DataType::Cmd, false, 0, request.to_payload_bytes()).to_bytes();
        let (head, tail) = frame.split_at(5);
        on_packet(head.to_vec());
        on_packet(tail.to_vec());

        let answered = tokio::task::spawn_blocking(move || {
            let deadline = std::time::Instant::now() + Duration::from_secs(4);
            while std::time::Instant::now() < deadline {
                if let Ok(batch) = rx.recv_timeout(Duration::from_millis(100)) {
                    seen.push(batch);
                    if start_responses(&seen) > 0 {
                        return true;
                    }
                }
            }
            false
        })
        .await
        .unwrap();
        assert!(
            answered,
            "the core never answered the watch's start request through the bridge"
        );

        disconnect().await;
        let _ = task.await;
        assert_eq!(state(), SessionState::Idle);
    }

    #[test]
    fn transport_tags_parse_loosely_and_reject_unknown() {
        assert_eq!(Transport::parse("ble"), Some(Transport::Ble));
        assert_eq!(Transport::parse(" SPP "), Some(Transport::Spp));
        assert_eq!(Transport::parse("usb"), None);
    }

    #[test]
    fn completing_a_write_with_no_session_is_a_harmless_no() {
        assert!(!complete_write(12345, None));
    }
}
