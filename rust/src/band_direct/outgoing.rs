//! Core -> transport write path.
//!
//! The core's `sender` hands us a batch of frames and expects a future that
//! resolves once they are written. We cannot write to Bluetooth from here, so a
//! batch is emitted to Dart, which writes each chunk through the native GATT/SPP
//! layer and then reports back with [`WriteBridge::complete`]. Waiting for that
//! report is deliberate: it gives the core real back-pressure and, more
//! importantly, makes a failed write visible to the SAR layer as a failed send
//! instead of a silent loss.

use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use tokio::sync::oneshot;

/// One batch for the transport to write, in order.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OutgoingBatch {
    pub id: u32,
    pub chunks: Vec<Vec<u8>>,
}

/// Delivers a batch to the transport side. Returns `false` if nobody is
/// listening any more (the Dart stream was cancelled).
pub type Emitter = Arc<dyn Fn(OutgoingBatch) -> bool + Send + Sync>;

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum BridgeSendError {
    /// The bridge was closed (disconnect, stream cancelled).
    Closed,
    /// The transport reported a failure, or did not answer in time.
    Io(String),
}

type Waiter = oneshot::Sender<Result<(), String>>;

pub struct WriteBridge {
    emitter: Emitter,
    pending: Mutex<HashMap<u32, Waiter>>,
    next_id: AtomicU32,
    write_timeout: Duration,
    closed: AtomicBool,
    last_error: Mutex<Option<String>>,
}

impl WriteBridge {
    pub fn new(emitter: Emitter, write_timeout: Duration) -> Arc<Self> {
        Arc::new(WriteBridge {
            emitter,
            pending: Mutex::new(HashMap::new()),
            next_id: AtomicU32::new(1),
            write_timeout,
            closed: AtomicBool::new(false),
            last_error: Mutex::new(None),
        })
    }

    /// Emits `chunks` and waits for the transport to confirm them.
    pub async fn send(&self, chunks: Vec<Vec<u8>>) -> Result<(), BridgeSendError> {
        if chunks.is_empty() {
            return Ok(());
        }
        if self.closed.load(Ordering::SeqCst) {
            return Err(BridgeSendError::Closed);
        }

        let id = self.next_id.fetch_add(1, Ordering::SeqCst);
        let (tx, rx) = oneshot::channel();
        self.pending
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .insert(id, tx);

        // Re-check after registering so a close() racing with us cannot strand the waiter.
        if self.closed.load(Ordering::SeqCst) {
            self.pending
                .lock()
                .unwrap_or_else(|p| p.into_inner())
                .remove(&id);
            return Err(BridgeSendError::Closed);
        }
        if !(self.emitter)(OutgoingBatch { id, chunks }) {
            self.pending
                .lock()
                .unwrap_or_else(|p| p.into_inner())
                .remove(&id);
            return Err(BridgeSendError::Closed);
        }

        match tokio::time::timeout(self.write_timeout, rx).await {
            Ok(Ok(Ok(()))) => Ok(()),
            Ok(Ok(Err(reason))) => {
                self.record_error(&reason);
                Err(BridgeSendError::Io(reason))
            }
            // The sender side was dropped: close() failed this waiter.
            Ok(Err(_)) => Err(BridgeSendError::Closed),
            Err(_) => {
                self.pending
                    .lock()
                    .unwrap_or_else(|p| p.into_inner())
                    .remove(&id);
                let reason = format!(
                    "transport did not confirm write {id} in {:?}",
                    self.write_timeout
                );
                self.record_error(&reason);
                Err(BridgeSendError::Io(reason))
            }
        }
    }

    /// Reports the outcome of batch `id`. Returns `false` for an unknown id
    /// (already timed out, or the bridge is closed).
    pub fn complete(&self, id: u32, error: Option<String>) -> bool {
        let waiter = self
            .pending
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .remove(&id);
        match waiter {
            Some(tx) => {
                let _ = tx.send(match error {
                    None => Ok(()),
                    Some(e) => Err(if e.is_empty() {
                        "transport write failed".to_string()
                    } else {
                        e
                    }),
                });
                true
            }
            None => false,
        }
    }

    /// Fails every waiting send and refuses new ones.
    pub fn close(&self) {
        self.closed.store(true, Ordering::SeqCst);
        // Dropping the senders resolves each waiter with `Closed`.
        self.pending
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .clear();
    }

    /// The most recent write failure, if any. Used to explain a failed connect.
    pub fn last_error(&self) -> Option<String> {
        self.last_error
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .clone()
    }

    fn record_error(&self, reason: &str) {
        *self.last_error.lock().unwrap_or_else(|p| p.into_inner()) = Some(reason.to_string());
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::mpsc;

    fn bridge_with_channel(timeout_ms: u64) -> (Arc<WriteBridge>, mpsc::Receiver<OutgoingBatch>) {
        let (tx, rx) = mpsc::channel();
        let tx = Mutex::new(tx);
        let emitter: Emitter = Arc::new(move |b| tx.lock().unwrap().send(b).is_ok());
        (
            WriteBridge::new(emitter, Duration::from_millis(timeout_ms)),
            rx,
        )
    }

    #[tokio::test]
    async fn send_resolves_when_the_transport_confirms() {
        let (bridge, rx) = bridge_with_channel(2_000);
        let b = bridge.clone();
        let task = tokio::spawn(async move { b.send(vec![vec![1, 2, 3], vec![4]]).await });
        let batch = tokio::task::spawn_blocking(move || rx.recv().unwrap())
            .await
            .unwrap();
        assert_eq!(batch.chunks, vec![vec![1, 2, 3], vec![4]]);
        assert!(bridge.complete(batch.id, None));
        assert_eq!(task.await.unwrap(), Ok(()));
    }

    #[tokio::test]
    async fn transport_failure_reaches_the_caller_and_is_remembered() {
        let (bridge, rx) = bridge_with_channel(2_000);
        let b = bridge.clone();
        let task = tokio::spawn(async move { b.send(vec![vec![9]]).await });
        let batch = tokio::task::spawn_blocking(move || rx.recv().unwrap())
            .await
            .unwrap();
        bridge.complete(batch.id, Some("GATT write failed (status=133)".into()));
        assert_eq!(
            task.await.unwrap(),
            Err(BridgeSendError::Io("GATT write failed (status=133)".into()))
        );
        assert_eq!(
            bridge.last_error().as_deref(),
            Some("GATT write failed (status=133)")
        );
    }

    #[tokio::test]
    async fn an_empty_failure_message_gets_a_default() {
        let (bridge, rx) = bridge_with_channel(2_000);
        let b = bridge.clone();
        let task = tokio::spawn(async move { b.send(vec![vec![9]]).await });
        let batch = tokio::task::spawn_blocking(move || rx.recv().unwrap())
            .await
            .unwrap();
        bridge.complete(batch.id, Some(String::new()));
        assert_eq!(
            task.await.unwrap(),
            Err(BridgeSendError::Io("transport write failed".into()))
        );
    }

    #[tokio::test]
    async fn unconfirmed_write_times_out_and_a_late_confirmation_is_ignored() {
        let (bridge, rx) = bridge_with_channel(60);
        let result = bridge.send(vec![vec![1]]).await;
        assert!(
            matches!(result, Err(BridgeSendError::Io(ref m)) if m.contains("did not confirm")),
            "{result:?}"
        );
        let batch = rx.recv().unwrap();
        assert!(
            !bridge.complete(batch.id, None),
            "late confirmation must not be accepted"
        );
    }

    #[tokio::test]
    async fn close_fails_waiting_sends_and_refuses_new_ones() {
        let (bridge, rx) = bridge_with_channel(5_000);
        let b = bridge.clone();
        let task = tokio::spawn(async move { b.send(vec![vec![1]]).await });
        let _ = tokio::task::spawn_blocking(move || rx.recv().unwrap())
            .await
            .unwrap();
        bridge.close();
        assert_eq!(task.await.unwrap(), Err(BridgeSendError::Closed));
        assert_eq!(
            bridge.send(vec![vec![2]]).await,
            Err(BridgeSendError::Closed)
        );
    }

    #[tokio::test]
    async fn a_cancelled_stream_means_closed() {
        let emitter: Emitter = Arc::new(|_| false);
        let bridge = WriteBridge::new(emitter, Duration::from_secs(1));
        assert_eq!(
            bridge.send(vec![vec![1]]).await,
            Err(BridgeSendError::Closed)
        );
    }

    #[tokio::test]
    async fn empty_batches_succeed_without_emitting() {
        let (bridge, rx) = bridge_with_channel(100);
        assert_eq!(bridge.send(vec![]).await, Ok(()));
        assert!(rx.try_recv().is_err());
    }

    #[tokio::test]
    async fn ids_are_unique_and_completion_is_matched_per_batch() {
        let (bridge, rx) = bridge_with_channel(2_000);
        let (b1, b2) = (bridge.clone(), bridge.clone());
        let t1 = tokio::spawn(async move { b1.send(vec![vec![1]]).await });
        let first = tokio::task::spawn_blocking({
            let rx = rx;
            move || {
                let a = rx.recv().unwrap();
                (a, rx)
            }
        })
        .await
        .unwrap();
        let (batch_a, rx) = first;
        let t2 = tokio::spawn(async move { b2.send(vec![vec![2]]).await });
        let batch_b = tokio::task::spawn_blocking(move || rx.recv().unwrap())
            .await
            .unwrap();
        assert_ne!(batch_a.id, batch_b.id);
        // Complete out of order: only the matching send resolves each time.
        bridge.complete(batch_b.id, Some("boom".into()));
        assert_eq!(t2.await.unwrap(), Err(BridgeSendError::Io("boom".into())));
        assert!(!t1.is_finished());
        bridge.complete(batch_a.id, None);
        assert_eq!(t1.await.unwrap(), Ok(()));
    }
}
