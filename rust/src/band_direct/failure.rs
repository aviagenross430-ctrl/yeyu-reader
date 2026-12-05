//! Turns what the core reports into something the UI can act on.
//!
//! The wording of three core messages is relied on (the AstroBox front end does
//! the same): a wrong AuthKey fails the HMAC check with a fixed string, a watch
//! that refuses the account says "account error N", and a dropped link during
//! the handshake is reported as an "L1 session reset". Matching is on substrings
//! of the full error chain so context added by callers does not hide them.

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FailureKind {
    /// The watch's proof did not match: the AuthKey is wrong.
    AuthKeyMismatch,
    /// The watch refused the handshake with an account error code.
    WatchRejected,
    /// The link was reset mid-handshake (watch reopened the session, retries ran out).
    LinkReset,
    /// A frame could not be written to the transport.
    WriteFailed,
    /// The transport went away while connecting (disconnect, BLE drop).
    TransportClosed,
    /// The watch never finished the handshake in time.
    Timeout,
    Other,
}

impl FailureKind {
    /// Stable tag shared with the Dart side.
    pub fn tag(&self) -> &'static str {
        match self {
            FailureKind::AuthKeyMismatch => "auth_key_mismatch",
            FailureKind::WatchRejected => "watch_rejected",
            FailureKind::LinkReset => "link_reset",
            FailureKind::WriteFailed => "write_failed",
            FailureKind::TransportClosed => "transport_closed",
            FailureKind::Timeout => "timeout",
            FailureKind::Other => "other",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Failure {
    pub kind: FailureKind,
    pub message: String,
    /// The watch's account error code for [`FailureKind::WatchRejected`].
    pub code: Option<i32>,
}

impl Failure {
    pub fn new(kind: FailureKind, message: impl Into<String>) -> Self {
        Failure {
            kind,
            message: truncate(message.into()),
            code: None,
        }
    }
}

const MAX_MESSAGE_CHARS: usize = 300;

fn truncate(mut s: String) -> String {
    if s.chars().count() > MAX_MESSAGE_CHARS {
        s = s.chars().take(MAX_MESSAGE_CHARS).collect::<String>() + "…";
    }
    s
}

/// Classifies the formatted error chain (`format!("{err:#}")`) of a failed connect.
pub fn classify(chain: &str) -> Failure {
    if chain.contains("Auth HMAC mismatch") {
        return Failure::new(FailureKind::AuthKeyMismatch, chain);
    }
    if let Some(code) = account_error_code(chain) {
        let mut f = Failure::new(FailureKind::WatchRejected, chain);
        f.code = Some(code);
        return f;
    }
    if chain.contains("L1 session reset") {
        return Failure::new(FailureKind::LinkReset, chain);
    }
    Failure::new(FailureKind::Other, chain)
}

/// Reads N from "...account error N...".
fn account_error_code(chain: &str) -> Option<i32> {
    const MARK: &str = "account error ";
    let rest = &chain[chain.find(MARK)? + MARK.len()..];
    let digits: String = rest.chars().take_while(|c| c.is_ascii_digit()).collect();
    digits.parse().ok()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn wrong_authkey_is_recognised_even_with_core_suffix_and_wrapping() {
        let f = classify("Auth HMAC mismatch, This usually means your AuthKey is wrong.");
        assert_eq!(f.kind, FailureKind::AuthKeyMismatch);
        let wrapped = classify("Auth await response not received: Auth HMAC mismatch, This usually means your AuthKey is wrong.");
        assert_eq!(wrapped.kind, FailureKind::AuthKeyMismatch);
    }

    #[test]
    fn watch_rejection_carries_its_code() {
        let f = classify("Device rejected authentication: account error 17");
        assert_eq!(f.kind, FailureKind::WatchRejected);
        assert_eq!(f.code, Some(17));
        assert_eq!(
            classify("Device rejected local binding: account error 25 (x)").code,
            Some(25)
        );
    }

    #[test]
    fn link_reset_is_recognised() {
        let f = classify(
            "Authentication interrupted by an L1 session reset: retransmit limit exceeded",
        );
        assert_eq!(f.kind, FailureKind::LinkReset);
        assert_eq!(f.code, None);
    }

    #[test]
    fn hmac_mismatch_wins_over_reset_text_in_the_same_chain() {
        let f = classify("L1 session reset ... Auth HMAC mismatch");
        assert_eq!(f.kind, FailureKind::AuthKeyMismatch);
    }

    #[test]
    fn unknown_errors_pass_through_as_other() {
        let f = classify("something else broke");
        assert_eq!(f.kind, FailureKind::Other);
        assert_eq!(f.message, "something else broke");
    }

    #[test]
    fn account_error_without_a_number_is_not_a_rejection() {
        assert_eq!(classify("account error x").kind, FailureKind::Other);
    }

    #[test]
    fn long_messages_are_truncated() {
        let f = classify(&"y".repeat(1000));
        assert!(f.message.chars().count() <= MAX_MESSAGE_CHARS + 1);
    }

    #[test]
    fn tags_are_stable() {
        assert_eq!(FailureKind::AuthKeyMismatch.tag(), "auth_key_mismatch");
        assert_eq!(FailureKind::WatchRejected.tag(), "watch_rejected");
        assert_eq!(FailureKind::LinkReset.tag(), "link_reset");
        assert_eq!(FailureKind::WriteFailed.tag(), "write_failed");
        assert_eq!(FailureKind::TransportClosed.tag(), "transport_closed");
        assert_eq!(FailureKind::Timeout.tag(), "timeout");
        assert_eq!(FailureKind::Other.tag(), "other");
    }
}
