//! Integrity and trust-tier helpers for extension packages.
//!
//! Trust tiers are intentionally simple:
//!
//! * `unverified` - no checksum was supplied (bundled/local development packages).
//! * `checksum`   - the package SHA-256 matched an out-of-band expected value.
//! * `signed`     - the checksum was signed by a configured Ed25519 key.
//!
//! A signature is over the canonical string `<name>|<version>|<sha256>|<url>`.

use std::fmt;

use base64::{Engine as _, engine::general_purpose::STANDARD as B64};
use ed25519_dalek::{Signature, Verifier, VerifyingKey};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::error::{Ns3Error, Result};

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash, Default)]
pub enum TrustTier {
    #[default]
    Unverified,
    Checksum,
    Signed,
}

impl TrustTier {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Unverified => "unverified",
            Self::Checksum => "checksum",
            Self::Signed => "signed",
        }
    }

    pub fn parse(value: &str) -> Result<Self> {
        match value.trim().to_ascii_lowercase().as_str() {
            "unverified" | "none" => Ok(Self::Unverified),
            "checksum" | "checksum-only" | "checksum_only" => Ok(Self::Checksum),
            "signed" => Ok(Self::Signed),
            other => Err(Ns3Error::new(format!(
                "unknown trust tier `{other}` (expected unverified, checksum or signed)"
            ))),
        }
    }
}

impl fmt::Display for TrustTier {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(self.as_str())
    }
}

impl Serialize for TrustTier {
    fn serialize<S: serde::Serializer>(
        &self,
        serializer: S,
    ) -> std::result::Result<S::Ok, S::Error> {
        serializer.serialize_str(self.as_str())
    }
}

impl<'de> Deserialize<'de> for TrustTier {
    fn deserialize<D: serde::Deserializer<'de>>(
        deserializer: D,
    ) -> std::result::Result<Self, D::Error> {
        let text = String::deserialize(deserializer)?;
        Self::parse(&text).map_err(serde::de::Error::custom)
    }
}

/// Canonical bytes signed by registry publishers.
pub fn signing_payload(name: &str, version: &str, sha256: &str, url: &str) -> String {
    format!("{name}|{version}|{sha256}|{url}")
}

pub fn sha256_hex(bytes: &[u8]) -> String {
    let mut hasher = Sha256::new();
    hasher.update(bytes);
    hex(&hasher.finalize())
}

fn hex(bytes: &[u8]) -> String {
    const CHARS: &[u8] = b"0123456789abcdef";
    let mut out = String::with_capacity(bytes.len() * 2);
    for byte in bytes {
        out.push(CHARS[(byte >> 4) as usize] as char);
        out.push(CHARS[(byte & 15) as usize] as char);
    }
    out
}

/// Normalise and validate a SHA-256 hex digest.
pub fn normalize_sha256(value: &str) -> Result<String> {
    let normalized = value.trim().to_ascii_lowercase();
    if normalized.len() != 64 || !normalized.chars().all(|c| c.is_ascii_hexdigit()) {
        return Err(Ns3Error::new(format!(
            "invalid sha256 digest `{value}` (expected 64 hex characters)"
        )));
    }
    Ok(normalized)
}

/// Parse an Ed25519 public key encoded as base64 (32 raw bytes), with an
/// optional `ed25519:` prefix.
pub fn parse_public_key(encoded: &str) -> Result<VerifyingKey> {
    let trimmed = encoded.trim();
    let trimmed = trimmed.strip_prefix("ed25519:").unwrap_or(trimmed);
    let bytes = B64
        .decode(trimmed)
        .map_err(|_| Ns3Error::new("invalid public key: not valid base64"))?;
    let array: [u8; 32] = bytes
        .try_into()
        .map_err(|_| Ns3Error::new("invalid public key: expected 32 bytes"))?;
    VerifyingKey::from_bytes(&array)
        .map_err(|_| Ns3Error::new("invalid public key: not a valid Ed25519 key"))
}

/// Verify `signature` (base64, 64 bytes) over `payload` against any key.
pub fn verify_signature(payload: &str, signature: &str, public_keys: &[String]) -> Result<()> {
    if public_keys.is_empty() {
        return Err(Ns3Error::new(
            "package is signed but no trusted public keys are configured",
        ));
    }
    let signature_bytes = B64
        .decode(signature.trim())
        .map_err(|_| Ns3Error::new("invalid signature: not valid base64"))?;
    let signature_array: [u8; 64] = signature_bytes
        .try_into()
        .map_err(|_| Ns3Error::new("invalid signature: expected 64 bytes"))?;
    let signature = Signature::from_bytes(&signature_array);

    let mut had_valid_key = false;
    for encoded in public_keys {
        let Ok(key) = parse_public_key(encoded) else {
            continue;
        };
        had_valid_key = true;
        if key.verify(payload.as_bytes(), &signature).is_ok() {
            return Ok(());
        }
    }
    if !had_valid_key {
        return Err(Ns3Error::new(
            "package is signed but no usable trusted public keys are configured",
        ));
    }
    Err(Ns3Error::new(
        "package signature verification failed (no trusted key matched)",
    ))
}

/// Verify checksum/signature constraints and compute the resulting trust tier.
///
/// `expected_sha256` is optional; when present it must match `actual_sha256`.
/// A mismatching signature is always an error, even when `min_trust` is lower.
pub fn verify_trust(
    payload: &str,
    actual_sha256: &str,
    expected_sha256: Option<&str>,
    signature: Option<&str>,
    public_keys: &[String],
    min_trust: TrustTier,
) -> Result<TrustTier> {
    let actual = normalize_sha256(actual_sha256)?;
    let expected = match expected_sha256 {
        Some(value) if !value.trim().is_empty() => Some(normalize_sha256(value)?),
        _ => None,
    };

    if let Some(expected) = &expected {
        if expected != &actual {
            return Err(Ns3Error::new(format!(
                "package checksum mismatch (expected {expected}, got {actual})"
            )));
        }
    }

    let signature = signature.map(str::trim).filter(|value| !value.is_empty());

    let tier = match (expected.is_some(), signature) {
        (_, Some(signature)) => {
            verify_signature(payload, signature, public_keys)?;
            TrustTier::Signed
        }
        (true, None) => TrustTier::Checksum,
        (false, None) => TrustTier::Unverified,
    };

    if tier < min_trust {
        return Err(Ns3Error::new(format!(
            "package trust tier `{tier}` is below required minimum `{min_trust}`"
        )));
    }
    Ok(tier)
}
