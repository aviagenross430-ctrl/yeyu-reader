//! Manual AuthKey entry.
//!
//! The Xiaomi auth handshake derives its session keys from a 16-byte AuthKey.
//! Users paste it as hex, often with separators or a `0x` prefix. We normalise
//! to exactly 32 lowercase hex digits before the core sees it. This matters
//! beyond tidiness: the core's own parser feeds each byte pair to
//! `u8::from_str_radix`, which accepts a leading `+`, so `"+a"` would pass as a
//! byte there. Nothing but plain hex digits gets through here.

use std::fmt;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AuthKeyError {
    Empty,
    /// Number of hex digits found (after dropping separators).
    BadLength(usize),
    NotHex,
}

impl fmt::Display for AuthKeyError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            AuthKeyError::Empty => write!(f, "AuthKey is empty"),
            AuthKeyError::BadLength(n) => {
                write!(f, "AuthKey must be 32 hex digits (16 bytes), got {n}")
            }
            AuthKeyError::NotHex => write!(f, "AuthKey may only contain 0-9 and a-f"),
        }
    }
}

impl AuthKeyError {
    /// Stable machine-readable tag for the UI layer.
    pub fn tag(&self) -> &'static str {
        match self {
            AuthKeyError::Empty => "empty",
            AuthKeyError::BadLength(_) => "bad_length",
            AuthKeyError::NotHex => "not_hex",
        }
    }
}

/// A validated AuthKey. `Debug` is redacted so the key cannot leak through a
/// stray `{:?}` or a log line; use [`AuthKey::expose`] where the core needs it.
#[derive(Clone, PartialEq, Eq)]
pub struct AuthKey(String);

impl AuthKey {
    pub const HEX_LEN: usize = 32;

    pub fn parse(input: &str) -> Result<Self, AuthKeyError> {
        let trimmed = input.trim();
        if trimmed.is_empty() {
            return Err(AuthKeyError::Empty);
        }
        let body = trimmed
            .strip_prefix("0x")
            .or_else(|| trimmed.strip_prefix("0X"))
            .unwrap_or(trimmed);

        let mut digits = String::with_capacity(Self::HEX_LEN);
        for ch in body.chars() {
            if ch.is_whitespace() || ch == ':' || ch == '-' || ch == '_' {
                continue;
            }
            if !ch.is_ascii_hexdigit() {
                return Err(AuthKeyError::NotHex);
            }
            digits.push(ch.to_ascii_lowercase());
        }
        if digits.len() != Self::HEX_LEN {
            return Err(AuthKeyError::BadLength(digits.len()));
        }
        Ok(AuthKey(digits))
    }

    /// The normalised 32-digit hex string. Do not log it.
    pub fn expose(&self) -> &str {
        &self.0
    }
}

impl fmt::Debug for AuthKey {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "AuthKey(<redacted>)")
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const KEY: &str = "00112233445566778899aabbccddeeff";

    #[test]
    fn accepts_plain_hex_and_lowercases() {
        assert_eq!(
            AuthKey::parse("00112233445566778899AABBCCDDEEFF")
                .unwrap()
                .expose(),
            KEY
        );
    }

    #[test]
    fn accepts_common_separators_prefix_and_surrounding_space() {
        for input in [
            " 0x00112233445566778899aabbccddeeff ",
            "00:11:22:33:44:55:66:77:88:99:aa:bb:cc:dd:ee:ff",
            "0011 2233 4455 6677 8899 aabb ccdd eeff",
            "00112233-44556677-8899aabb-ccddeeff",
            "00112233445566778899aabb\nccddeeff",
        ] {
            assert_eq!(
                AuthKey::parse(input).unwrap().expose(),
                KEY,
                "input: {input:?}"
            );
        }
    }

    #[test]
    fn rejects_empty_and_blank() {
        assert_eq!(AuthKey::parse("").unwrap_err(), AuthKeyError::Empty);
        assert_eq!(AuthKey::parse("   \n").unwrap_err(), AuthKeyError::Empty);
    }

    #[test]
    fn rejects_wrong_length_and_reports_how_many_digits_it_saw() {
        assert_eq!(
            AuthKey::parse(&KEY[..30]).unwrap_err(),
            AuthKeyError::BadLength(30)
        );
        assert_eq!(
            AuthKey::parse(&format!("{KEY}00")).unwrap_err(),
            AuthKeyError::BadLength(34)
        );
        assert_eq!(
            AuthKey::parse("0x").unwrap_err(),
            AuthKeyError::BadLength(0)
        );
    }

    #[test]
    fn rejects_non_hex_including_the_plus_sign_the_core_parser_would_accept() {
        assert_eq!(
            AuthKey::parse("zz112233445566778899aabbccddeeff").unwrap_err(),
            AuthKeyError::NotHex
        );
        // 32 characters, each pair parseable by from_str_radix because of '+'.
        let sneaky = "+1+1+1+1+1+1+1+1+1+1+1+1+1+1+1+1";
        assert_eq!(sneaky.len(), 32);
        assert!(
            u8::from_str_radix("+1", 16).is_ok(),
            "premise: the core parser accepts '+'"
        );
        assert_eq!(AuthKey::parse(sneaky).unwrap_err(), AuthKeyError::NotHex);
    }

    #[test]
    fn rejects_non_ascii_digits() {
        // Full-width digits are "numeric" to Unicode but are not hex for the core.
        assert_eq!(
            AuthKey::parse("００１１２２３３４４５５６６７７８８９９ａａｂｂｃｃｄｄｅｅｆｆ")
                .unwrap_err(),
            AuthKeyError::NotHex
        );
    }

    #[test]
    fn debug_never_prints_the_key() {
        let key = AuthKey::parse(KEY).unwrap();
        let shown = format!("{key:?}");
        assert!(!shown.contains("0011"), "{shown}");
        assert!(shown.contains("redacted"));
    }

    #[test]
    fn error_tags_are_stable() {
        assert_eq!(AuthKeyError::Empty.tag(), "empty");
        assert_eq!(AuthKeyError::BadLength(3).tag(), "bad_length");
        assert_eq!(AuthKeyError::NotHex.tag(), "not_hex");
    }
}
